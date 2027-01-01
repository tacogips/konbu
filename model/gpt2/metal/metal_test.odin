#+test
package gpt2_metal

import "base:runtime"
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
import "konbu:model/gpt2"

@(private = "file")
tiny_gpt2_config :: proc() -> gpt2.Model_Config {
	// Use head_dim = 64 (2 registers per lane) to exercise the full genmai-90M Metal attention kernel.
	return gpt2.Model_Config{
		vocab_size        = 260,
		hidden_size       = 128,
		intermediate_size = 256,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 64,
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
write_synthetic_safetensors :: proc(path: string, cfg: gpt2.Model_Config, allocator := context.allocator, bias_eos_and_ascii := false) -> bool {
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)

	Spec :: struct {
		name:  string,
		numel: u64,
		fill:  int,
	}
	specs := make([dynamic]Spec, 0, 64, allocator)
	defer {
		for s in specs { delete(s.name, allocator) }
		delete(specs)
	}
	add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64, fill := 0) {
		append(specs, Spec{name = name, numel = numel, fill = fill})
	}

	add(&specs, strings.clone("transformer.wte.weight", allocator), V * C)
	add(&specs, strings.clone("transformer.wpe.weight", allocator), M * C)
	add(&specs, strings.clone("transformer.ln_f.weight", allocator), C, 1)
	add(&specs, strings.clone("transformer.ln_f.bias", allocator), C, 2)

	for l in 0 ..< int(cfg.num_layers) {
		add(&specs, fmt.aprintf("transformer.h.%d.ln_1.weight", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("transformer.h.%d.ln_1.bias", l, allocator = allocator), C, 2)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_attn.weight", l, allocator = allocator), C * 3 * C)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_attn.bias", l, allocator = allocator), 3 * C)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_proj.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_proj.bias", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("transformer.h.%d.ln_2.weight", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("transformer.h.%d.ln_2.bias", l, allocator = allocator), C, 2)
		add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_fc.weight", l, allocator = allocator), C * I)
		add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_fc.bias", l, allocator = allocator), I)
		add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_proj.weight", l, allocator = allocator), I * C)
		add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_proj.bias", l, allocator = allocator), C)
	}

	hb := strings.builder_make(0, 4096, allocator)
	defer strings.builder_destroy(&hb)
	strings.write_byte(&hb, '{')
	cursor := u64(0)
	for sp, idx in specs {
		if idx > 0 { strings.write_byte(&hb, ',') }
		bytes := sp.numel * 4
		fmt.sbprintf(&hb, "%q:{{\"dtype\":\"F32\",\"shape\":[%d],\"data_offsets\":[%d,%d]}}", sp.name, sp.numel, cursor, cursor + bytes)
		cursor += bytes
	}
	strings.write_byte(&hb, '}')
	hdr_str := strings.to_string(hb)
	hdr_len := u64(len(hdr_str))

	total := 8 + hdr_len + cursor
	buf, berr := make([]u8, int(total), allocator)
	if berr != nil { return false }
	defer delete(buf, allocator)

	mem.copy(raw_data(buf), &hdr_len, 8)
	copy(buf[8 : 8 + hdr_len], hdr_str)

	data := buf[8 + hdr_len:]
	off := u64(0)
	for sp, idx in specs {
		for i in 0 ..< sp.numel {
			v: f32
			switch sp.fill {
			case 1:
				v = 1.0
			case 2:
				v = 0.0
				if bias_eos_and_ascii && sp.name == "transformer.ln_f.bias" && i == 0 {
					v = 6.0
				}
			case:
				v = f32(int((i * 19 + u64(idx) * 29) % 23) - 11) * 0.025
				if bias_eos_and_ascii && sp.name == "transformer.wte.weight" {
					row := i / C
					col := i % C
					if col == 0 {
						if row == 3 || (row >= 4 + u64('a') && row <= 4 + u64('e')) {
							v = 3.0 - f32(row % 5) * 0.05
						} else {
							v = -1.0
						}
					}
				}
			}
			bits := transmute(u32)v
			data[off + i * 4 + 0] = u8(bits & 0xFF)
			data[off + i * 4 + 1] = u8((bits >> 8) & 0xFF)
			data[off + i * 4 + 2] = u8((bits >> 16) & 0xFF)
			data[off + i * 4 + 3] = u8((bits >> 24) & 0xFF)
		}
		off += sp.numel * 4
	}
	return os.write_entire_file(path, buf) == nil
}

@(test)
test_gpt2_metal_parity_conformance_and_fallback :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	missing_dir, _ := filepath.join({tmp_dir, "missing"})
	trunc_dir, _ := filepath.join({tmp_dir, "trunc"})
	wrong_dir, _ := filepath.join({tmp_dir, "wrong"})
	defer {
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}
	_ = os.make_directory(valid_dir)
	_ = os.make_directory(trunc_dir)
	_ = os.make_directory(wrong_dir)

	cfg := tiny_gpt2_config()
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(sf_path)
		delete(out_path)
	}
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic safetensors")

	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-metal", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors failed: %s", emsg)

	trunc_path, _ := filepath.join({trunc_dir, "konbu.weights"})
	wrong_path, _ := filepath.join({wrong_dir, "konbu.weights"})
	defer {
		delete(trunc_path)
		delete(wrong_path)
	}
	raw_w, rerr := os.read_entire_file_from_path(out_path, context.allocator)
	testing.expect(t, rerr == nil, "read converted weights")
	defer delete(raw_w)
	_ = os.write_entire_file(trunc_path, raw_w[:gpt2.PAGE_SIZE + 64])

	wrong_buf := make([]u8, len(raw_w))
	defer delete(wrong_buf)
	copy(wrong_buf, raw_w)
	hdr := (^gpt2.Weights_Header)(raw_data(wrong_buf))
	hdr.adapter_name = {}
	copy(hdr.adapter_name[:], "other-adapter")
	_ = os.write_entire_file(wrong_path, wrong_buf)

	ccfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}
	ok_c, msg_c := model.run_conformance(adapter(), ccfg)
	defer delete(msg_c)
	testing.expectf(t, ok_c, "metal conformance failed: %s", msg_c)

	// Metal vs CPU Accelerate parity across consecutive requests (testing prompt KV cache reuse too).
	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open metal and cpu")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)

	cands := []string{"京都で働く", "今日とで働く", "教徒で働く", "きょうとではたらく"}
	reqs := [2]model.Request{
		{
			left       = "来月から",
			right      = "",
			reading    = "きょうとではたら",
			candidates = cands,
			deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
		},
		{
			left       = "来月から",
			right      = "",
			reading    = "きょうとではたらく",
			candidates = cands,
			deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
		},
	}

	for r in reqs {
		sm: [4]model.Score
		sc: [4]model.Score
		testing.expect_value(t, adapter().score(hm, r, nil, sm[:]), model.Status.Done)
		testing.expect_value(t, gpt2.accelerate_adapter().score(hc, r, nil, sc[:]), model.Status.Done)
		for i in 0 ..< len(cands) {
			diff := math.abs(sm[i].log_prob - sc[i].log_prob)
			testing.expectf(t, diff < 1e-3, "cand %d metal=%f cpu=%f diff=%f", i, sm[i].log_prob, sc[i].log_prob, diff)
			testing.expect_value(t, sm[i].diverge_at, sc[i].diverge_at)
		}
	}

	// Raw-token logits parity (Metal vs CPU).
	raw_toks := [6]u32{2, 20, 35, 42, 77, 100}
	lm := make([]f32, int(cfg.vocab_size))
	lc := make([]f32, int(cfg.vocab_size))
	defer delete(lm)
	defer delete(lc)
	testing.expect(t, forward_raw_tokens(hm, raw_toks[:], false, lm), "metal forward_raw_tokens")
	testing.expect(t, gpt2.forward_raw_tokens((^gpt2.Engine)(hc), raw_toks[:], false, lc), "cpu forward_raw_tokens")
	max_diff := f32(0)
	for i in 0 ..< int(cfg.vocab_size) {
		d := math.abs(lm[i] - lc[i])
		if d > max_diff { max_diff = d }
	}
	testing.expectf(t, max_diff < 1e-3, "raw logits max diff %f >= 1e-3", max_diff)

	// Simulated fallback (both missing device and pipeline failure) opens cleanly and scores identically.
	hf, ef := open_with_options(valid_dir, Open_Options{simulate_missing_device = true}, context.allocator)
	testing.expect_value(t, ef, model.Error.None)
	defer adapter().close(hf)
	testing.expect_value(t, adapter().info(hf).backend, "accelerate")
	testing.expect_value(t, command_buffers_submitted(hf), u64(0))
	sf_out: [4]model.Score
	testing.expect_value(t, adapter().score(hf, reqs[1], nil, sf_out[:]), model.Status.Done)

	hf_pf, ef_pf := open_with_options(valid_dir, Open_Options{simulate_pipeline_fail = true}, context.allocator)
	testing.expect_value(t, ef_pf, model.Error.None)
	defer adapter().close(hf_pf)
	testing.expect_value(t, adapter().info(hf_pf).backend, "accelerate")
	testing.expect_value(t, command_buffers_submitted(hf_pf), u64(0))
	sf_pf_out: [4]model.Score
	testing.expect_value(t, adapter().score(hf_pf, reqs[1], nil, sf_pf_out[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expectf(t, math.abs(sf_pf_out[i].log_prob - sf_out[i].log_prob) < 1e-5, "pipeline-fail fallback cand %d diff", i)
	}
}

@(test)
test_gpt2_metal_prompt_cache_invalidation_after_cancel_or_truncation :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-cache-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg, context.allocator, true), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-metal-cache", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors failed: %s", emsg)

	hm_tested, e1 := adapter().open(valid_dir, context.allocator)
	hm_fresh, e2 := adapter().open(valid_dir, context.allocator)
	testing.expect(t, e1 == .None && e2 == .None, "open metal engines")
	defer adapter().close(hm_tested)
	defer adapter().close(hm_fresh)

	eng := (^Metal_Engine)(hm_tested)
	cands := []string{"cand-one", "cand-two", "cand-three"}
	far_deadline := time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)}

	// 1. Warm lm_cache with a non-empty left context ("alpha-left").
	req_left_a := model.Request{
		left       = "alpha-left",
		right      = "",
		reading    = "test-reading",
		candidates = cands,
		deadline   = far_deadline,
	}
	s_warm: [3]model.Score
	testing.expect_value(t, adapter().score(hm_tested, req_left_a, nil, s_warm[:]), model.Status.Done)

	// 2. Cancelled / expired-deadline request with diverging left context must not poison cache.
	req_left_b := model.Request{
		left       = "beta-left",
		right      = "",
		reading    = "test-reading",
		candidates = cands,
		deadline   = far_deadline,
	}
	cancel_flag := u32(1)
	s_abort: [3]model.Score
	testing.expect_value(t, adapter().score(hm_tested, req_left_b, &cancel_flag, s_abort[:]), model.Status.Cancelled)

	req_left_b_dl := req_left_b
	req_left_b_dl.deadline = time.Tick{_nsec = time.tick_now()._nsec - i64(time.Millisecond)}
	testing.expect_value(t, adapter().score(hm_tested, req_left_b_dl, nil, s_abort[:]), model.Status.Deadline)

	// 3. Verify Metal_Prompt_Cache truncated-prefix state (len == empty_lm_len, last_logits_valid == false,
	// while last_logits_buf still holds stale logits from "gamma-left") never hits exact_prompt.
	// Warm `lm_cache` directly with a distinct left context not cached in `kkc_cache`.
	if !eng.using_fallback {
		req_lm_warm := model.Request{
			left         = "gamma-left",
			right        = "",
			reading      = "test-reading",
			candidates   = cands,
			deadline     = far_deadline,
			self_lm_only = true,
		}
		s_lm_warm: [3]model.Score
		testing.expect_value(t, adapter().score(hm_tested, req_lm_warm, nil, s_lm_warm[:]), model.Status.Done)

		lm_prompt_empty: [gpt2.MAX_LM_PROMPT]u32
		empty_lm_len, empty_ok := gpt2.build_self_lm_prompt(
			&eng.w.tok, "", 10, 16, eng.lm_cache.cap, int(cfg.max_seq), lm_prompt_empty[:],
		)
		testing.expect(t, empty_ok && empty_lm_len > 0, "build empty lm prompt")
		testing.expect(t, eng.lm_cache.len > empty_lm_len && eng.lm_cache.last_logits_valid, "metal lm_cache warmed")
		eng.lm_cache.len = empty_lm_len
		eng.lm_cache.last_logits_valid = false
	}

	req_empty := model.Request{
		left       = "",
		right      = "",
		reading    = "test-reading",
		candidates = cands,
		deadline   = far_deadline,
	}
	s_after: [3]model.Score
	s_fresh: [3]model.Score
	testing.expect_value(t, adapter().score(hm_tested, req_empty, nil, s_after[:]), model.Status.Done)
	testing.expect_value(t, adapter().score(hm_fresh, req_empty, nil, s_fresh[:]), model.Status.Done)
	if !eng.using_fallback {
		testing.expect(t, eng.lm_cache.last_logits_valid, "metal lm_cache last_logits_valid restored")
	}

	max_diff_warm := f32(0)
	for i in 0 ..< len(cands) {
		diff := math.abs(s_after[i].log_prob - s_fresh[i].log_prob)
		testing.expectf(t, diff < 1e-4, "cand %d metal_after=%f metal_fresh=%f diff=%f", i, s_after[i].log_prob, s_fresh[i].log_prob, diff)
		testing.expect_value(t, s_after[i].diverge_at, s_fresh[i].diverge_at)
		dw := math.abs(s_warm[i].log_prob - s_fresh[i].log_prob)
		if dw > max_diff_warm { max_diff_warm = dw }
	}
	testing.expect(t, max_diff_warm > 1e-3, "warm and empty-left metal scores must differ")

	// 4. Verify forward_raw_tokens on Metal kkc_cache after truncation with last_logits_valid == false.
	raw_long := [6]u32{2, 20, 35, 42, 77, 100}
	V := int(cfg.vocab_size)
	l_long := make([]f32, V)
	l_after := make([]f32, V)
	l_fresh := make([]f32, V)
	defer {
		delete(l_long)
		delete(l_after)
		delete(l_fresh)
	}
	testing.expect(t, forward_raw_tokens(hm_tested, raw_long[:], true, l_long), "metal warm raw_long")
	if !eng.using_fallback {
		testing.expect_value(t, eng.kkc_cache.len, 6)
		testing.expect(t, eng.kkc_cache.last_logits_valid, "metal kkc_cache valid")
		eng.kkc_cache.len = 3
		eng.kkc_cache.last_logits_valid = false
	}

	testing.expect(t, forward_raw_tokens(hm_tested, raw_long[:3], true, l_after), "metal prefix raw after truncation")
	testing.expect(t, forward_raw_tokens(hm_fresh, raw_long[:3], false, l_fresh), "metal fresh prefix raw")
	if !eng.using_fallback {
		testing.expect(t, eng.kkc_cache.last_logits_valid, "metal kkc_cache valid restored")
	}

	max_raw_diff := f32(0)
	max_long_vs_pref := f32(0)
	for i in 0 ..< V {
		d := math.abs(l_after[i] - l_fresh[i])
		if d > max_raw_diff { max_raw_diff = d }
		dl := math.abs(l_long[i] - l_fresh[i])
		if dl > max_long_vs_pref { max_long_vs_pref = dl }
	}
	testing.expectf(t, max_raw_diff < 1e-4, "metal raw prefix logits diff %f >= 1e-4", max_raw_diff)
	testing.expect(t, max_long_vs_pref > 1e-2, "metal raw_long and raw_prefix logits must differ")
}

@(test)
test_gpt2_metal_beam_generation_parity_and_cache_safety :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-beam-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg, context.allocator, true), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-metal-beam", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors failed: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	hfb, efb := open_with_options(valid_dir, Open_Options{
		simulate_missing_device = true,
		use_custom_lm_weight    = true,
		self_lm_weight          = math.inf_f32(1), // non-finite clamps safely to 0
	}, context.allocator)
	testing.expect(t, em == .None && ec == .None && efb == .None, "open engines")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)
	defer adapter().close(hfb)
	testing.expect_value(t, (^Metal_Engine)(hfb).self_lm_weight, f32(0))

	set_self_lm_weight(hm, math.nan_f32())
	testing.expect_value(t, (^Metal_Engine)(hm).self_lm_weight, f32(0))
	set_self_lm_weight(hm, gpt2.DEFAULT_SELF_LM_WEIGHT)

	// 1. Warm kkc_cache via score, then run beam generation on Metal, CPU Accelerate, and CPU fallback.
	cands := []string{"ab", "cd", "ef"}
	req_sc := model.Request{left = "left-ctx", reading = "read", candidates = cands}
	sm1: [3]model.Score
	sc1: [3]model.Score
	testing.expect_value(t, adapter().score(hm, req_sc, nil, sm1[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req_sc, nil, sc1[:]), model.Status.Done)

	req_gen := model.Generate_Request{
		left           = "left-ctx",
		reading        = "read",
		num_beams      = 4,
		max_new_tokens = 8,
	}
	gm: [model.MAX_BEAMS]model.Generated_Candidate
	gc: [model.MAX_BEAMS]model.Generated_Candidate
	gfb: [model.MAX_BEAMS]model.Generated_Candidate
	nm, stm := adapter().generate(hm, req_gen, nil, gm[:], context.allocator)
	nc, stc := gpt2.accelerate_adapter().generate(hc, req_gen, nil, gc[:], context.allocator)
	nfb, stfb := adapter().generate(hfb, req_gen, nil, gfb[:], context.allocator)
	defer model.free_generated_candidates(gm[:nm], context.allocator)
	defer model.free_generated_candidates(gc[:nc], context.allocator)
	defer model.free_generated_candidates(gfb[:nfb], context.allocator)

	testing.expect_value(t, stm, model.Status.Done)
	testing.expect_value(t, stc, model.Status.Done)
	testing.expect_value(t, stfb, model.Status.Done)
	testing.expect(t, nm >= 2, "metal beam search must produce >= 2 finished beams (non-vacuous)")
	testing.expect_value(t, nm, nc)
	testing.expect_value(t, nfb, nc)
	for i in 0 ..< nm {
		testing.expect_value(t, gm[i].surface, gc[i].surface)
		testing.expect_value(t, gfb[i].surface, gc[i].surface)
		testing.expectf(t, math.abs(gm[i].log_prob - gc[i].log_prob) < 1e-4, "beam %d metal=%f cpu=%f", i, gm[i].log_prob, gc[i].log_prob)
	}

	// 2. Subsequent score after beam generation + aborted generate matches fresh CPU scores.
	cancel := u32(1)
	g_abort: [model.MAX_BEAMS]model.Generated_Candidate
	na, sta := adapter().generate(hm, model.Generate_Request{left = "diverged", reading = "other", num_beams = 3, max_new_tokens = 6}, &cancel, g_abort[:], context.allocator)
	defer model.free_generated_candidates(g_abort[:na], context.allocator)
	testing.expect_value(t, sta, model.Status.Cancelled)
	testing.expect_value(t, na, 0)

	sm2: [3]model.Score
	testing.expect_value(t, adapter().score(hm, req_sc, nil, sm2[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expectf(t, math.abs(sm2[i].log_prob - sc1[i].log_prob) < 1e-4, "post-beam score %d metal=%f cpu=%f", i, sm2[i].log_prob, sc1[i].log_prob)
	}
}

@(test)
test_gpt2_metal_right_context_parity :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-right-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-metal-right", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	hfb, efb := open_with_options(valid_dir, Open_Options{simulate_missing_device = true}, context.allocator)
	testing.expect(t, em == .None && ec == .None && efb == .None, "open metal, cpu, fallback")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)
	defer adapter().close(hfb)

	testing.expect(t, adapter().info(hm).supports_right_context, "metal info supports_right_context")
	testing.expect(t, adapter().info(hfb).supports_right_context, "fallback info supports_right_context")

	cands := []string{"a", "bc", "def", "ghij"}
	reqs := [4]model.Request{
		{left = "", right = "z", reading = "pq", candidates = cands},
		{left = "xy", right = "z1234", reading = "pq", candidates = cands},
		{left = "xy", right = "。次の文", reading = "pq", candidates = cands},
		{left = "", right = "", reading = "pq", candidates = cands},
	}

	for r, ri in reqs {
		sm: [4]model.Score
		sc: [4]model.Score
		sfb: [4]model.Score
		testing.expect_value(t, adapter().score(hm, r, nil, sm[:]), model.Status.Done)
		testing.expect_value(t, gpt2.accelerate_adapter().score(hc, r, nil, sc[:]), model.Status.Done)
		testing.expect_value(t, adapter().score(hfb, r, nil, sfb[:]), model.Status.Done)
		for i in 0 ..< len(cands) {
			testing.expectf(t, math.abs(sm[i].log_prob - sc[i].log_prob) < 1e-3, "req %d cand %d metal=%f cpu=%f", ri, i, sm[i].log_prob, sc[i].log_prob)
			testing.expectf(t, math.abs(sfb[i].log_prob - sc[i].log_prob) < 1e-4, "req %d cand %d fb=%f cpu=%f", ri, i, sfb[i].log_prob, sc[i].log_prob)
			testing.expect_value(t, sm[i].diverge_at, sc[i].diverge_at)
		}
	}

	// Verify set_self_lm_right_weight clamping and zeroing on both Metal and CPU fallback.
	set_self_lm_right_weight(hm, math.nan_f32())
	set_self_lm_right_weight(hfb, -2.0)
	testing.expect(t, !adapter().info(hm).supports_right_context, "metal supports_right_context false after NaN")
	testing.expect(t, !adapter().info(hfb).supports_right_context, "fallback supports_right_context false after negative")
	set_self_lm_right_weight(hm, gpt2.DEFAULT_SELF_LM_RIGHT_WEIGHT)
	set_self_lm_right_weight(hfb, gpt2.DEFAULT_SELF_LM_RIGHT_WEIGHT)
	testing.expect(t, adapter().info(hm).supports_right_context, "metal restored")
	testing.expect(t, adapter().info(hfb).supports_right_context, "fallback restored")
}

@(private = "file")
write_synthetic_q8_safetensors :: proc(path: string, cfg: gpt2.Model_Config, allocator := context.allocator) -> bool {
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)
	if C % gpt2.Q8_GROUP_SIZE != 0 || I % gpt2.Q8_GROUP_SIZE != 0 {
		return false
	}

	Entry :: struct {
		name:  string,
		dtype: string,
		bytes: u64,
		kind:  int,
	}
	entries := make([dynamic]Entry, 0, 128, allocator)
	defer {
		for e in entries { delete(e.name, allocator) }
		delete(entries)
	}
	add_bf16 :: proc(entries: ^[dynamic]Entry, name: string, numel: u64, kind := 0) {
		append(entries, Entry{name = name, dtype = "BF16", bytes = numel * 2, kind = kind})
	}
	add_q8 :: proc(entries: ^[dynamic]Entry, base_name: string, rows, cols: u64, allocator: runtime.Allocator) {
		n_groups := rows * (cols / gpt2.Q8_GROUP_SIZE)
		append(entries, Entry{name = base_name, dtype = "U32", bytes = rows * cols, kind = 3})
		append(entries, Entry{name = fmt.aprintf("%s.scales", base_name, allocator = allocator), dtype = "BF16", bytes = n_groups * 2, kind = 4})
		append(entries, Entry{name = fmt.aprintf("%s.biases", base_name, allocator = allocator), dtype = "BF16", bytes = n_groups * 2, kind = 5})
	}

	add_bf16(&entries, strings.clone("wte.weight", allocator), V * C, 0)
	add_bf16(&entries, strings.clone("wpe.weight", allocator), M * C, 0)
	add_bf16(&entries, strings.clone("ln_f.weight", allocator), C, 1)
	add_bf16(&entries, strings.clone("ln_f.bias", allocator), C, 2)

	for l in 0 ..< int(cfg.num_layers) {
		add_bf16(&entries, fmt.aprintf("h.%d.ln_1.weight", l, allocator = allocator), C, 1)
		add_bf16(&entries, fmt.aprintf("h.%d.ln_1.bias", l, allocator = allocator), C, 2)
		add_q8(&entries, fmt.aprintf("h.%d.attn.c_attn.weight", l, allocator = allocator), 3 * C, C, allocator)
		add_bf16(&entries, fmt.aprintf("h.%d.attn.c_attn.bias", l, allocator = allocator), 3 * C, 0)
		add_q8(&entries, fmt.aprintf("h.%d.attn.c_proj.weight", l, allocator = allocator), C, C, allocator)
		add_bf16(&entries, fmt.aprintf("h.%d.attn.c_proj.bias", l, allocator = allocator), C, 0)
		add_bf16(&entries, fmt.aprintf("h.%d.ln_2.weight", l, allocator = allocator), C, 1)
		add_bf16(&entries, fmt.aprintf("h.%d.ln_2.bias", l, allocator = allocator), C, 2)
		add_q8(&entries, fmt.aprintf("h.%d.mlp.c_fc.weight", l, allocator = allocator), I, C, allocator)
		add_bf16(&entries, fmt.aprintf("h.%d.mlp.c_fc.bias", l, allocator = allocator), I, 0)
		add_q8(&entries, fmt.aprintf("h.%d.mlp.c_proj.weight", l, allocator = allocator), C, I, allocator)
		add_bf16(&entries, fmt.aprintf("h.%d.mlp.c_proj.bias", l, allocator = allocator), C, 0)
	}

	hb := strings.builder_make(0, 8192, allocator)
	defer strings.builder_destroy(&hb)
	strings.write_string(&hb, "{\"__metadata__\":{\"format\":\"genmai-quantized-out-in\",\"bits\":\"8\",\"group_size\":\"64\"}")
	cursor := u64(0)
	for e in entries {
		elems := e.bytes / 4 if e.dtype == "U32" else e.bytes / 2
		fmt.sbprintf(&hb, ",%q:{{\"dtype\":%q,\"shape\":[%d],\"data_offsets\":[%d,%d]}}", e.name, e.dtype, elems, cursor, cursor + e.bytes)
		cursor += e.bytes
	}
	strings.write_byte(&hb, '}')
	hdr_str := strings.to_string(hb)
	hdr_len := u64(len(hdr_str))

	total := 8 + hdr_len + cursor
	buf, berr := make([]u8, int(total), allocator)
	if berr != nil { return false }
	defer delete(buf, allocator)

	mem.copy(raw_data(buf), &hdr_len, 8)
	copy(buf[8 : 8 + hdr_len], hdr_str)

	put_bf16 :: proc(dst: []u8, idx: int, v: f32) {
		bits := transmute(u32)v
		b16 := u16(bits >> 16)
		dst[idx * 2 + 0] = u8(b16 & 0xFF)
		dst[idx * 2 + 1] = u8((b16 >> 8) & 0xFF)
	}

	data := buf[8 + hdr_len:]
	off := u64(0)
	for e, idx in entries {
		slice := data[off : off + e.bytes]
		switch e.kind {
		case 1:
			for i in 0 ..< int(e.bytes / 2) { put_bf16(slice, i, 1.0) }
		case 2:
			for i in 0 ..< int(e.bytes / 2) {
				v := f32(6.0) if (e.name == "ln_f.bias" && i == 0) else f32(0.0)
				put_bf16(slice, i, v)
			}
		case 3:
			for i in 0 ..< int(e.bytes) {
				slice[i] = u8((i * 31 + idx * 13 + 5) & 0xFF)
			}
		case 4:
			for i in 0 ..< int(e.bytes / 2) {
				put_bf16(slice, i, 0.001 + f32((i + idx) % 7) * 0.0002)
			}
		case 5:
			for i in 0 ..< int(e.bytes / 2) {
				put_bf16(slice, i, -0.14 - f32((i + idx) % 5) * 0.02)
			}
		case:
			for i in 0 ..< int(e.bytes / 2) {
				v := f32(int((i * 19 + idx * 23) % 23) - 11) * 0.025
				if e.name == "wte.weight" {
					row := u64(i) / C
					col := u64(i) % C
					if col == 0 {
						if row == 3 || (row >= 4 + u64('a') && row <= 4 + u64('e')) {
							v = 3.0 - f32(row % 5) * 0.05
						} else {
							v = -1.0
						}
					}
				}
				put_bf16(slice, i, v)
			}
		}
		off += e.bytes
	}
	return os.write_entire_file(path, buf) == nil
}

@(test)
test_gpt2_metal_q8_g64_parity_and_beam :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-q8-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model-8bit.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_q8_safetensors(sf_path, cfg), "write synthetic q8 safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-metal-q8", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert q8: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open q8 metal and accel")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)

	if !(^Metal_Engine)(hm).using_fallback {
		testing.expect(t, weights_are_zero_copy(hm), "q8 weights zero-copy mapped")
	}

	// 1. Score parity across >9 nodes (exercising linear_simdgroup_q8) + right context + FP32 KV, with trace.
	cands := []string{"abcd", "abef", "bcde", "cdef", "defg", "efgh"}
	tr_m: model.Trace
	tr_m.current_stage = .Score_R1
	req := model.Request{left = "prefix012", right = "tail98", reading = "query", candidates = cands, trace = &tr_m}
	req_c := model.Request{left = "prefix012", right = "tail98", reading = "query", candidates = cands}
	sm: [6]model.Score
	sc: [6]model.Score
	testing.expect_value(t, adapter().score(hm, req, nil, sm[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req_c, nil, sc[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expectf(t, math.abs(sm[i].log_prob - sc[i].log_prob) < 2e-3, "q8 score cand %d metal=%f cpu=%f", i, sm[i].log_prob, sc[i].log_prob)
		testing.expect_value(t, sm[i].diverge_at, sc[i].diverge_at)
	}
	testing.expect_value(t, tr_m.pass_count, 2)
	testing.expect_value(t, tr_m.passes[0].kind, model.Trace_Pass_Kind.GPT2_KKC)
	testing.expect_value(t, tr_m.passes[1].kind, model.Trace_Pass_Kind.GPT2_Self_LM)
	if !(^Metal_Engine)(hm).using_fallback {
		testing.expect_value(t, tr_m.total_gpu_cbs, u32(1))
		testing.expect(t, tr_m.total_gpu_wait > 0, "metal trace records gpu_wait_ns")
	}

	// 2. Beam generation parity (exercising linear_simdgroup_m8_q8 with M <= 4 and FP32 trie KV), with trace.
	tr_m.current_stage = .Generate
	req_gen := model.Generate_Request{left = "prefix012", reading = "query", num_beams = 4, max_new_tokens = 8, trace = &tr_m}
	req_gen_c := model.Generate_Request{left = "prefix012", reading = "query", num_beams = 4, max_new_tokens = 8}
	gm: [model.MAX_BEAMS]model.Generated_Candidate
	gc: [model.MAX_BEAMS]model.Generated_Candidate
	nm, stm := adapter().generate(hm, req_gen, nil, gm[:], context.allocator)
	nc, stc := gpt2.accelerate_adapter().generate(hc, req_gen_c, nil, gc[:], context.allocator)
	defer model.free_generated_candidates(gm[:nm], context.allocator)
	defer model.free_generated_candidates(gc[:nc], context.allocator)
	testing.expect_value(t, stm, model.Status.Done)
	testing.expect_value(t, stc, model.Status.Done)
	testing.expect(t, nm >= 2, "q8 beam produces >= 2 beams")
	testing.expect_value(t, nm, nc)
	for i in 0 ..< nm {
		testing.expect_value(t, gm[i].surface, gc[i].surface)
		testing.expectf(t, math.abs(gm[i].log_prob - gc[i].log_prob) < 2e-3, "q8 beam %d metal=%f cpu=%f", i, gm[i].log_prob, gc[i].log_prob)
	}
	testing.expect_value(t, tr_m.pass_count, 4)
	testing.expect_value(t, tr_m.passes[2].kind, model.Trace_Pass_Kind.GPT2_Beam_Prompt)
	testing.expect_value(t, tr_m.passes[3].kind, model.Trace_Pass_Kind.GPT2_Beam_Decode)
	if !(^Metal_Engine)(hm).using_fallback {
		testing.expect(t, tr_m.passes[3].cbs > 0, "metal beam decode records command buffers")
	}
}

@(test)
test_gpt2_metal_all_batch_regimes_parity :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-regimes-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	f16_dir, _ := filepath.join({tmp_dir, "f16"})
	q8_dir, _ := filepath.join({tmp_dir, "q8"})
	sf_f16, _ := filepath.join({tmp_dir, "f16.safetensors"})
	sf_q8, _ := filepath.join({tmp_dir, "q8.safetensors"})
	w_f16, _ := filepath.join({f16_dir, "konbu.weights"})
	w_q8, _ := filepath.join({q8_dir, "konbu.weights"})
	defer {
		delete(f16_dir)
		delete(q8_dir)
		delete(sf_f16)
		delete(sf_q8)
		delete(w_f16)
		delete(w_q8)
	}
	_ = os.make_directory(f16_dir)
	_ = os.make_directory(q8_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_f16, cfg), "write f16 safetensors")
	testing.expect(t, write_synthetic_q8_safetensors(sf_q8, cfg), "write q8 safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, ef16, ok16 := gpt2.convert_safetensors(sf_f16, tok_blob, cfg, "tiny-regimes-f16", sha, w_f16)
	defer delete(ef16)
	testing.expectf(t, ok16, "convert f16: %s", ef16)
	_, eq8, okq8 := gpt2.convert_safetensors(sf_q8, tok_blob, cfg, "tiny-regimes-q8", sha, w_q8)
	defer delete(eq8)
	testing.expectf(t, okq8, "convert q8: %s", eq8)

	V := int(cfg.vocab_size)
	lm := make([]f32, V)
	lc := make([]f32, V)
	defer delete(lm)
	defer delete(lc)

	// Exercise M in {5, 8} (narrow m8), {13} (m16), {25} (m32), {45} (m64 edge), {72} (m64 interior+edge).
	lens := [?]int{5, 8, 13, 25, 45, 72}
	raw_toks: [72]u32
	for i in 0 ..< len(raw_toks) {
		raw_toks[i] = u32(4 + ((i * 17 + 3) % 90))
	}

	cands_wide := []string{
		"a10000", "b20000", "c30000", "d40000",
		"e50000", "f60000", "g70000", "h80000",
		"i90000", "j11000", "k22000", "l33000",
		"m44000", "n55000", "o66000", "p77000",
	}

	dirs := [2]string{f16_dir, q8_dir}
	tols := [2]f32{1e-3, 2e-3}
	for di in 0 ..< 2 {
		hm, em := adapter().open(dirs[di], context.allocator)
		hc, ec := gpt2.accelerate_adapter().open(dirs[di], context.allocator)
		testing.expect(t, em == .None && ec == .None, "open regime engines")
		defer adapter().close(hm)
		defer gpt2.accelerate_adapter().close(hc)

		for mlen in lens {
			testing.expect(t, forward_raw_tokens(hm, raw_toks[:mlen], false, lm), "metal raw forward")
			testing.expect(t, gpt2.forward_raw_tokens((^gpt2.Engine)(hc), raw_toks[:mlen], false, lc), "cpu raw forward")
			max_d := f32(0)
			for v in 0 ..< V {
				d := math.abs(lm[v] - lc[v])
				if d > max_d { max_d = d }
			}
			testing.expectf(t, max_d < tols[di], "dir %d M=%d max_diff=%f >= %f", di, mlen, max_d, tols[di])
		}

		// Score 16 distinct 6-token candidates (96 trie nodes -> M > 64 interior+edge tiles in both KKC and Self-LM).
		req := model.Request{left = "ctx012", right = "", reading = "rd01", candidates = cands_wide}
		sm: [16]model.Score
		sc: [16]model.Score
		testing.expect_value(t, adapter().score(hm, req, nil, sm[:]), model.Status.Done)
		testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req, nil, sc[:]), model.Status.Done)
		for ci in 0 ..< len(cands_wide) {
			testing.expect(t, sm[ci].has_kkc_log_prob && sc[ci].has_kkc_log_prob, "metal and cpu report kkc_log_prob")
			dk := math.abs(sm[ci].kkc_log_prob - sc[ci].kkc_log_prob)
			testing.expectf(t, dk < tols[di], "dir %d wide cand %d kkc metal=%f cpu=%f diff=%f", di, ci, sm[ci].kkc_log_prob, sc[ci].kkc_log_prob, dk)
			d := math.abs(sm[ci].log_prob - sc[ci].log_prob)
			testing.expectf(t, d < tols[di], "dir %d wide cand %d metal=%f cpu=%f diff=%f", di, ci, sm[ci].log_prob, sc[ci].log_prob, d)
			testing.expect_value(t, sm[ci].diverge_at, sc[ci].diverge_at)
		}
	}
}

@(test)
test_gpt2_metal_chunked_head_boundaries_and_scratch_shrink :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-chunked-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-chunked-head", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open metal and accel")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)

	eng := (^Metal_Engine)(hm)
	if !eng.using_fallback {
		testing.expect_value(t, eng.batch_cap, INITIAL_BATCH_CAP)
		testing.expect_value(t, eng.trie_kv_cap, INITIAL_TRIE_CAP)
		testing.expect_value(t, eng.trie_meta_cap, INITIAL_TRIE_CAP)
	}

	// Construct distinct-first-byte candidate sets hitting exact HEAD_CHUNK_ROWS (64) boundaries:
	//   n_nodes = 1 (single 1-token cand; Self-LM has n_nodes = 0),
	//   n_nodes = 63 (max fused prompt+trie single-chunk path),
	//   n_nodes = 64 (exact 1-chunk non-fused boundary),
	//   n_nodes = 65 (exact 2-chunk 64+1 boundary),
	//   n_nodes = 130 (3-chunk 64+64+2 multi-chunk query bucketing),
	//   n_nodes = 416 (> SHRINK_TRIE_TRIGGER=384 -> triggers post-request shrink back to 256).
	make_cands :: proc(target_nodes: int, allocator: runtime.Allocator) -> []string {
		// Use up to 16 distinct first bytes ('a'..'p') so trie nodes == sum of candidate lengths.
		n_cands := min(16, max(1, (target_nodes + 25) / 26))
		if target_nodes == 1 {
			n_cands = 1
		}
		out := make([]string, n_cands, allocator)
		base := target_nodes / n_cands
		rem := target_nodes % n_cands
		for i in 0 ..< n_cands {
			clen := base + (1 if i < rem else 0)
			buf := make([]u8, clen, allocator)
			buf[0] = u8('a' + i)
			for j in 1 ..< clen {
				buf[j] = u8('0' + ((i + j) % 10))
			}
			out[i] = string(buf)
		}
		return out
	}
	free_cands :: proc(cands: []string, allocator: runtime.Allocator) {
		for s in cands { delete(s, allocator) }
		delete(cands, allocator)
	}

	targets := [?]int{1, 63, 64, 65, 130, 416}
	for ti in 0 ..< len(targets) {
		cands := make_cands(targets[ti], context.allocator)
		defer free_cands(cands, context.allocator)

		// Run twice per target: first with cold/changed prompt (need_prompt=true), then cached (need_prompt=false).
		rd := fmt.aprintf("rd_%d", ti)
		defer delete(rd)
		for pass in 0 ..< 2 {
			req := model.Request{left = "ctx", right = "", reading = rd, candidates = cands}
			sm: [16]model.Score
			sc: [16]model.Score
			testing.expect_value(t, adapter().score(hm, req, nil, sm[:len(cands)]), model.Status.Done)
			testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req, nil, sc[:len(cands)]), model.Status.Done)
			for ci in 0 ..< len(cands) {
				dk := math.abs(sm[ci].kkc_log_prob - sc[ci].kkc_log_prob)
				dl := math.abs(sm[ci].log_prob - sc[ci].log_prob)
				testing.expectf(t, dk < 2e-3, "target=%d pass=%d cand=%d kkc metal=%f cpu=%f diff=%f", targets[ti], pass, ci, sm[ci].kkc_log_prob, sc[ci].kkc_log_prob, dk)
				testing.expectf(t, dl < 2e-3, "target=%d pass=%d cand=%d tot metal=%f cpu=%f diff=%f", targets[ti], pass, ci, sm[ci].log_prob, sc[ci].log_prob, dl)
				testing.expect_value(t, sm[ci].diverge_at, sc[ci].diverge_at)
			}
			if !eng.using_fallback && targets[ti] == 416 {
				// After > SHRINK_TRIE_TRIGGER / SHRINK_BATCH_TRIGGER request, scratch shrinks while prompt caches survive.
				testing.expect_value(t, eng.trie_kv_cap, SHRINK_TRIE_CAP)
				testing.expect_value(t, eng.batch_cap, SHRINK_BATCH_CAP)
				testing.expect(t, eng.kkc_cache.last_logits_valid && eng.kkc_cache.len > 0, "kkc_cache preserved after shrink")
			}
		}
	}
}

@(test)
test_gpt2_metal_beam_lazy_trie_growth_across_cap :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-beam-grow-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg, context.allocator, bias_eos_and_ascii = true), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-beam-grow", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open engines")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)

	eng := (^Metal_Engine)(hm)

	// 1. Beam search with large max_new_tokens=80 must NOT eagerly pre-allocate 5*80=400 nodes;
	// instead it grows lazily in 64-node steps only as far as needed (while preserving earlier steps' KV).
	gm1: [model.MAX_BEAMS]model.Generated_Candidate
	gc1: [model.MAX_BEAMS]model.Generated_Candidate
	req1 := model.Generate_Request{left = "ctx", reading = "ab", num_beams = 5, max_new_tokens = 80}
	nm1, stm1 := adapter().generate(hm, req1, nil, gm1[:], context.allocator)
	nc1, stc1 := gpt2.accelerate_adapter().generate(hc, req1, nil, gc1[:], context.allocator)
	defer model.free_generated_candidates(gm1[:nm1], context.allocator)
	defer model.free_generated_candidates(gc1[:nc1], context.allocator)
	testing.expect_value(t, stm1, model.Status.Done)
	testing.expect_value(t, stc1, model.Status.Done)
	testing.expect(t, nm1 >= 2, "beam produces >= 2 results")
	testing.expect_value(t, nm1, nc1)
	for i in 0 ..< nm1 {
		testing.expect_value(t, gm1[i].surface, gc1[i].surface)
		testing.expectf(t, math.abs(gm1[i].log_prob - gc1[i].log_prob) < 1e-3, "lazy beam %d metal=%f cpu=%f", i, gm1[i].log_prob, gc1[i].log_prob)
	}
	if !eng.using_fallback {
		expected_kv := ((max(len(eng.trie_nodes), INITIAL_TRIE_CAP) + 63) / 64) * 64
		if expected_kv > SHRINK_TRIE_TRIGGER {
			expected_kv = SHRINK_TRIE_CAP
		}
		testing.expectf(t, len(eng.trie_nodes) > INITIAL_TRIE_CAP, "expected beam to expand past initial cap %d (got %d)", INITIAL_TRIE_CAP, len(eng.trie_nodes))
		testing.expectf(t, eng.trie_kv_cap == expected_kv && eng.trie_kv_cap < 448,
			"expected lazy trie_kv_cap == %d (< eager 448), got %d (nodes=%d)", expected_kv, eng.trie_kv_cap, len(eng.trie_nodes))
		testing.expectf(t, eng.trie_meta_cap >= len(eng.trie_nodes), "trie_meta_cap=%d < nodes=%d", eng.trie_meta_cap, len(eng.trie_nodes))
	}

	// 2. Force mid-beam trie_cap growth past INITIAL_TRIE_CAP (64) using a model with no EOS bias (unbiased weights)
	// so beam runs all 20 steps (5 * 20 = 100 nodes > 64) and exercises ensure_trie_buffers_preserving.
	valid2, _ := filepath.join({tmp_dir, "valid2"})
	sf2, _ := filepath.join({tmp_dir, "model2.safetensors"})
	out2, _ := filepath.join({valid2, "konbu.weights"})
	defer { delete(valid2); delete(sf2); delete(out2) }
	_ = os.make_directory(valid2)
	testing.expect(t, write_synthetic_safetensors(sf2, cfg, context.allocator, bias_eos_and_ascii = false), "write unbiased safetensors")
	_, emsg2, cok2 := gpt2.convert_safetensors(sf2, tok_blob, cfg, "tiny-beam-grow2", sha, out2)
	defer delete(emsg2)
	testing.expectf(t, cok2, "convert2: %s", emsg2)

	hm2, em2 := adapter().open(valid2, context.allocator)
	hc2, ec2 := gpt2.accelerate_adapter().open(valid2, context.allocator)
	testing.expect(t, em2 == .None && ec2 == .None, "open unbiased engines")
	defer adapter().close(hm2)
	defer gpt2.accelerate_adapter().close(hc2)
	eng2 := (^Metal_Engine)(hm2)

	gm2: [model.MAX_BEAMS]model.Generated_Candidate
	gc2: [model.MAX_BEAMS]model.Generated_Candidate
	req2 := model.Generate_Request{left = "ctx", reading = "longread", num_beams = 5, max_new_tokens = 22}
	nm2, stm2 := adapter().generate(hm2, req2, nil, gm2[:], context.allocator)
	nc2, stc2 := gpt2.accelerate_adapter().generate(hc2, req2, nil, gc2[:], context.allocator)
	defer model.free_generated_candidates(gm2[:nm2], context.allocator)
	defer model.free_generated_candidates(gc2[:nc2], context.allocator)
	testing.expect_value(t, stm2, model.Status.Done)
	testing.expect_value(t, stc2, model.Status.Done)
	testing.expect_value(t, nm2, nc2)
	for i in 0 ..< nm2 {
		testing.expect_value(t, gm2[i].surface, gc2[i].surface)
		testing.expectf(t, math.abs(gm2[i].log_prob - gc2[i].log_prob) < 1e-3, "grown beam %d metal=%f cpu=%f", i, gm2[i].log_prob, gc2[i].log_prob)
	}
	if !eng2.using_fallback {
		testing.expectf(t, len(eng2.trie_nodes) > INITIAL_TRIE_CAP && eng2.trie_meta_cap >= len(eng2.trie_nodes),
			"expected beam to grow trie past %d nodes (got nodes=%d meta_cap=%d)", INITIAL_TRIE_CAP, len(eng2.trie_nodes), eng2.trie_meta_cap)
		testing.expect_value(t, eng2.trie_kv_cap, SHRINK_TRIE_CAP)
	}
}

@(test)
test_gpt2_metal_self_lm_pruning_parity_and_permutation_invariance :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-lm-prune-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-lm-prune", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open engines")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)

	// 6 candidates spanning 1..6 bytes -> on 260-vocab synthetic weights, KKC gap between 1-byte and 5..6-byte
	// candidates exceeds SELF_LM_PRUNE_MARGIN (7.0 nats), exercising both kept and pruned branches.
	cands := []string{"a", "b", "cd", "efgh", "ijklm", "nopqrs"}
	tr_m: model.Trace
	tr_c: model.Trace
	tr_m.current_stage = .Score_R1
	tr_c.current_stage = .Score_R1
	req_m := model.Request{left = "ctx", right = "", reading = "pq", candidates = cands, trace = &tr_m}
	req_c := model.Request{left = "ctx", right = "", reading = "pq", candidates = cands, trace = &tr_c}

	sm: [6]model.Score
	sc: [6]model.Score
	testing.expect_value(t, adapter().score(hm, req_m, nil, sm[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req_c, nil, sc[:]), model.Status.Done)
	testing.expect_value(t, tr_m.pass_count, 2)
	testing.expect_value(t, tr_c.pass_count, 2)
	testing.expect_value(t, tr_m.passes[1].kind, model.Trace_Pass_Kind.GPT2_Self_LM)
	testing.expectf(t, tr_m.passes[1].n_cands < 6 && tr_m.passes[1].n_cands == tr_c.passes[1].n_cands,
		"expected Self-LM pruning to reduce n_cands < 6 identically (metal=%d cpu=%d)", tr_m.passes[1].n_cands, tr_c.passes[1].n_cands)

	for i in 0 ..< len(cands) {
		testing.expectf(t, math.abs(sm[i].kkc_log_prob - sc[i].kkc_log_prob) < 2e-3, "kkc cand %d", i)
		testing.expectf(t, math.abs(sm[i].log_prob - sc[i].log_prob) < 2e-3, "total cand %d metal=%f cpu=%f", i, sm[i].log_prob, sc[i].log_prob)
		testing.expect(t, sm[i].log_prob <= sm[i].kkc_log_prob + 1e-5, "self-lm only adds <= 0")
	}

	// Permutation invariance under pruning.
	perm := [6]int{5, 2, 0, 4, 1, 3}
	cands_p := []string{cands[5], cands[2], cands[0], cands[4], cands[1], cands[3]}
	sm_p: [6]model.Score
	req_p := model.Request{left = "ctx", right = "", reading = "pq", candidates = cands_p}
	testing.expect_value(t, adapter().score(hm, req_p, nil, sm_p[:]), model.Status.Done)
	for i in 0 ..< len(cands_p) {
		orig := perm[i]
		testing.expectf(t, math.abs(sm_p[i].log_prob - sm[orig].log_prob) < 1e-4, "perm %d (orig %d): %f vs %f", i, orig, sm_p[i].log_prob, sm[orig].log_prob)
	}

	// Lexical right context disables Self-LM pruning so all 6 candidates are scored with right context.
	tr_r: model.Trace
	tr_rc: model.Trace
	tr_r.current_stage = .Score_R1
	tr_rc.current_stage = .Score_R1
	req_r := model.Request{left = "ctx", right = "z9", reading = "pq", candidates = cands, trace = &tr_r}
	req_rc := model.Request{left = "ctx", right = "z9", reading = "pq", candidates = cands, trace = &tr_rc}
	sm_r: [6]model.Score
	sc_r: [6]model.Score
	testing.expect_value(t, adapter().score(hm, req_r, nil, sm_r[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req_rc, nil, sc_r[:]), model.Status.Done)
	testing.expect_value(t, tr_r.pass_count, 2)
	testing.expect_value(t, tr_rc.pass_count, 2)
	testing.expect_value(t, tr_r.passes[1].n_cands, u32(6))
	testing.expect_value(t, tr_rc.passes[1].n_cands, u32(6))
	for i in 0 ..< len(cands) {
		testing.expectf(t, math.abs(sm_r[i].log_prob - sc_r[i].log_prob) < 2e-3, "right cand %d metal=%f cpu=%f", i, sm_r[i].log_prob, sc_r[i].log_prob)
	}
}

@(test)
test_gpt2_metal_self_lm_skip_opt_in_and_cross_call_scale :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-lm-skip-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)

	// Build a minimal zero-weight 2-layer GPT-2 where orthogonal wpe/wte dims give:
	// - KKC prompt ("pq" -> 9 tokens: BOS + EE00(3) + "pq"(2) + EE01(3)):
	//     pos 8 -> P_KKC('a') > 0.999, pos 9 -> P_KKC(eos | 'a') > 0.999 -> cand "a" has diverge_at=-1, kkc > -0.01
	//     other 1-byte cands "b".."e" have kkc < -20 (pruned out beyond 7.0-nat margin)
	// - Self-LM prompt (left="" -> 4 tokens: BOS + EE02(3)):
	//     pos 3 -> predicts 'z' strongly, so 0.5 * log P_LM('a') << -5.0 (large visible scale difference if skipped).
	cfg := tiny_gpt2_config()
	{
		C := u64(cfg.hidden_size)
		I := u64(cfg.intermediate_size)
		V := u64(cfg.vocab_size)
		M := u64(cfg.max_seq)
		Spec :: struct {
			name:  string,
			numel: u64,
			ones:  bool,
		}
		specs := make([dynamic]Spec, 0, 64)
		defer {
			for s in specs { delete(s.name) }
			delete(specs)
		}
		add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64, ones := false) {
			append(specs, Spec{name = name, numel = numel, ones = ones})
		}
		add(&specs, strings.clone("transformer.wte.weight"), V * C)
		add(&specs, strings.clone("transformer.wpe.weight"), M * C)
		add(&specs, strings.clone("transformer.ln_f.weight"), C, true)
		add(&specs, strings.clone("transformer.ln_f.bias"), C)
		for l in 0 ..< int(cfg.num_layers) {
			add(&specs, fmt.aprintf("transformer.h.%d.ln_1.weight", l), C, true)
			add(&specs, fmt.aprintf("transformer.h.%d.ln_1.bias", l), C)
			add(&specs, fmt.aprintf("transformer.h.%d.attn.c_attn.weight", l), C * 3 * C)
			add(&specs, fmt.aprintf("transformer.h.%d.attn.c_attn.bias", l), 3 * C)
			add(&specs, fmt.aprintf("transformer.h.%d.attn.c_proj.weight", l), C * C)
			add(&specs, fmt.aprintf("transformer.h.%d.attn.c_proj.bias", l), C)
			add(&specs, fmt.aprintf("transformer.h.%d.ln_2.weight", l), C, true)
			add(&specs, fmt.aprintf("transformer.h.%d.ln_2.bias", l), C)
			add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_fc.weight", l), C * I)
			add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_fc.bias", l), I)
			add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_proj.weight", l), I * C)
			add(&specs, fmt.aprintf("transformer.h.%d.mlp.c_proj.bias", l), C)
		}

		hb := strings.builder_make(0, 4096)
		defer strings.builder_destroy(&hb)
		strings.write_byte(&hb, '{')
		cursor := u64(0)
		for sp, idx in specs {
			if idx > 0 { strings.write_byte(&hb, ',') }
			bytes := sp.numel * 4
			fmt.sbprintf(&hb, "%q:{{\"dtype\":\"F32\",\"shape\":[%d],\"data_offsets\":[%d,%d]}}", sp.name, sp.numel, cursor, cursor + bytes)
			cursor += bytes
		}
		strings.write_byte(&hb, '}')
		hdr_str := strings.to_string(hb)
		hdr_len := u64(len(hdr_str))
		buf := make([]u8, int(8 + hdr_len + cursor))
		defer delete(buf)
		mem.copy(raw_data(buf), &hdr_len, 8)
		copy(buf[8 : 8 + hdr_len], hdr_str)

		put_f32 :: proc(slice: []u8, idx: u64, v: f32) {
			bits := transmute(u32)v
			slice[idx * 4 + 0] = u8(bits & 0xFF)
			slice[idx * 4 + 1] = u8((bits >> 8) & 0xFF)
			slice[idx * 4 + 2] = u8((bits >> 16) & 0xFF)
			slice[idx * 4 + 3] = u8((bits >> 24) & 0xFF)
		}

		data := buf[8 + hdr_len:]
		off := u64(0)
		for sp in specs {
			sl := data[off : off + sp.numel * 4]
			if sp.ones {
				for i in 0 ..< sp.numel { put_f32(sl, i, 1.0) }
			} else if sp.name == "transformer.wte.weight" {
				put_f32(sl, u64(4 + 'a') * C + 0, 4.0)
				put_f32(sl, u64(3) * C + 1, 4.0) // eos_id = 3
				put_f32(sl, u64(4 + 'z') * C + 2, 4.0)
			} else if sp.name == "transformer.wpe.weight" {
				put_f32(sl, 8 * C + 0, 8.0)  // KKC prompt end -> 'a'
				put_f32(sl, 9 * C + 1, 40.0) // KKC after 'a' -> eos
				put_f32(sl, 3 * C + 2, 8.0)  // Self-LM prompt end -> 'z' (so 'a' has strongly negative Self-LM)
			}
			off += sp.numel * 4
		}
		testing.expect(t, os.write_entire_file(sf_path, buf) == nil, "write sharp synthetic safetensors")
	}

	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-lm-skip", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open engines")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)

	cands4 := []string{"a", "b", "c", "d"}
	cands5 := []string{"a", "b", "c", "d", "e"}

	// 1. Default allow_self_lm_skip = false: n=4 and n=5 MUST stay on the exact same scale
	//    (both include Self-LM; no +10..+20 nat jump when crossing SELF_LM_PRUNE_MIN_CANDS = 4).
	tr4_m, tr5_m, tr4_c, tr5_c: model.Trace
	sm4, sc4: [4]model.Score
	sm5, sc5: [5]model.Score
	testing.expect_value(t, adapter().score(hm, model.Request{reading = "pq", candidates = cands4, trace = &tr4_m}, nil, sm4[:]), model.Status.Done)
	testing.expect_value(t, adapter().score(hm, model.Request{reading = "pq", candidates = cands5, trace = &tr5_m}, nil, sm5[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, model.Request{reading = "pq", candidates = cands4, trace = &tr4_c}, nil, sc4[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, model.Request{reading = "pq", candidates = cands5, trace = &tr5_c}, nil, sc5[:]), model.Status.Done)

	// Confirm the fixture actually triggers single-survivor exact high-prob KKC with substantial Self-LM mass.
	testing.expect_value(t, sm5[0].diverge_at, i32(-1))
	testing.expect(t, sm5[0].kkc_log_prob >= gpt2.SELF_LM_SKIP_MIN_KKC_LP, "cand 0 meets skip KKC threshold")
	testing.expect(t, sm5[0].log_prob < sm5[0].kkc_log_prob - 5.0, "cand 0 includes substantial Self-LM term")

	// Both n=4 and n=5 run Self-LM; n=5 prunes Self-LM to 1 survivor; cand 0 score is identical across n=4 and n=5.
	testing.expect_value(t, tr4_m.pass_count, 2)
	testing.expect_value(t, tr5_m.pass_count, 2)
	testing.expect_value(t, tr5_m.passes[1].n_cands, u32(1))
	testing.expect_value(t, tr5_c.pass_count, 2)
	testing.expect_value(t, tr5_c.passes[1].n_cands, u32(1))
	testing.expectf(t, math.abs(sm5[0].log_prob - sm4[0].log_prob) < 1e-4, "metal cross-call scale n=4 (%f) vs n=5 (%f)", sm4[0].log_prob, sm5[0].log_prob)
	testing.expectf(t, math.abs(sc5[0].log_prob - sc4[0].log_prob) < 1e-4, "cpu cross-call scale n=4 (%f) vs n=5 (%f)", sc4[0].log_prob, sc5[0].log_prob)
	for i in 0 ..< 5 {
		testing.expectf(t, math.abs(sm5[i].log_prob - sc5[i].log_prob) < 2e-3, "metal vs cpu cand %d", i)
	}

	// 2. Explicit opt-in allow_self_lm_skip = true: skips Self-LM (1 pass only), keeping exact pairwise gaps.
	tr_opt_m, tr_opt_c: model.Trace
	sm_opt, sc_opt: [5]model.Score
	req_opt_m := model.Request{reading = "pq", candidates = cands5, trace = &tr_opt_m, allow_self_lm_skip = true}
	req_opt_c := model.Request{reading = "pq", candidates = cands5, trace = &tr_opt_c, allow_self_lm_skip = true}
	testing.expect_value(t, adapter().score(hm, req_opt_m, nil, sm_opt[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req_opt_c, nil, sc_opt[:]), model.Status.Done)
	testing.expect_value(t, tr_opt_m.pass_count, 1)
	testing.expect_value(t, tr_opt_c.pass_count, 1)
	testing.expectf(t, math.abs(sm_opt[0].log_prob - sm_opt[0].kkc_log_prob) < 1e-6, "opt-in skip omits Self-LM on metal")
	testing.expectf(t, math.abs(sc_opt[0].log_prob - sc_opt[0].kkc_log_prob) < 1e-6, "opt-in skip omits Self-LM on cpu")
	for i in 1 ..< 5 {
		gap_full := sm5[0].log_prob - sm5[i].log_prob
		gap_skip := sm_opt[0].log_prob - sm_opt[i].log_prob
		testing.expectf(t, math.abs(gap_full - gap_skip) < 1e-4, "constant-offset pairwise gap preserved for cand %d (%f vs %f)", i, gap_full, gap_skip)
	}
}


@(test)
test_gpt2_metal_fault_injection_gpu_alloc_and_keep_awake :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-mtl-fault-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	cfg := tiny_gpt2_config()
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"}, context.allocator)
	w_dir, _ := filepath.join({tmp_dir, "model"}, context.allocator)
	w_path, _ := filepath.join({w_dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_dir); delete(w_path) }
	testing.expect(t, os.make_directory(w_dir) == nil, "mkdir model")
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg, bias_eos_and_ascii = true), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "tok blob")
	defer delete(tok_blob)
	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-mtl-fault", sha, w_path, quantize_q8 = true)
	defer delete(emsg)
	testing.expectf(t, cok, "convert q8: %s", emsg)

	adp := adapter()
	hm, em := open_with_options(w_dir, Open_Options{}, context.allocator)
	testing.expect_value(t, em, model.Error.None)
	defer adp.close(hm)

	// 1. Opening submits zero GPU work, and fits() submits zero GPU work.
	testing.expect_value(t, command_buffers_submitted(hm), u64(0))
	req := model.Request{left = "ab", right = "cd", reading = "ef", candidates = []string{"gh", "ij"}}
	huge := strings.repeat("a", 300)
	defer delete(huge)
	testing.expect(t, adp.fits(hm, req), "fits valid")
	testing.expect(t, !adp.fits(hm, model.Request{reading = huge, candidates = []string{"a"}}), "fits rejects huge")
	testing.expect_value(t, command_buffers_submitted(hm), u64(0))

	// Reference scores & beam on clean handle.
	ref_scores: [2]model.Score
	testing.expect_value(t, adp.score(hm, req, nil, ref_scores[:]), model.Status.Done)
	ref_gen: [3]model.Generated_Candidate
	n_ref_g, st_ref_g := adp.generate(hm, model.Generate_Request{left = "ab", reading = "ef", num_beams = 3, max_new_tokens = 8}, nil, ref_gen[:], context.allocator)
	defer model.free_generated_candidates(ref_gen[:n_ref_g], context.allocator)
	testing.expect_value(t, st_ref_g, model.Status.Done)

	eng := (^Metal_Engine)(hm)
	if !eng.using_fallback {
		// 2. Inject GPU error during score on a different prompt: must return .Failed and clear cache.
		eng.inject_gpu_error_once = true
		bad_scores: [2]model.Score
		req2 := model.Request{left = "zz", right = "yy", reading = "xx", candidates = []string{"ww", "vv"}}
		testing.expect_value(t, adp.score(hm, req2, nil, bad_scores[:]), model.Status.Failed)
		testing.expect_value(t, eng.kkc_cache.len, 0)
		testing.expect(t, !eng.kkc_cache.last_logits_valid, "gpu error clears kkc_cache")

		// Subsequent score recovers cleanly and matches reference.
		rec_scores: [2]model.Score
		testing.expect_value(t, adp.score(hm, req, nil, rec_scores[:]), model.Status.Done)
		for i in 0 ..< 2 {
			testing.expectf(t, math.abs(rec_scores[i].log_prob - ref_scores[i].log_prob) < 1e-4, "post-gpu-error score[%d] got=%f ref=%f diff=%e", i, rec_scores[i].log_prob, ref_scores[i].log_prob, math.abs(rec_scores[i].log_prob - ref_scores[i].log_prob))
		}

		// 3. Inject GPU error during forward_raw_tokens: must fail and clear cache.
		eng.inject_gpu_error_once = true
		logits := make([]f32, cfg.vocab_size)
		defer delete(logits)
		toks := []u32{2, 4 + 'x', 4 + 'y'}
		testing.expect(t, !forward_raw_tokens(hm, toks, false, logits), "forward_raw_tokens fails on gpu error")
		testing.expect_value(t, eng.kkc_cache.len, 0)
		testing.expect(t, !eng.kkc_cache.last_logits_valid, "forward gpu error clears cache")

		// 4. Inject GPU error during generate decode step: must fail, clear cache, and recover cleanly.
		eng.inject_gpu_error_once = true
		bad_gen: [3]model.Generated_Candidate
		nb, stb := adp.generate(hm, model.Generate_Request{left = "ab", reading = "ef", num_beams = 3, max_new_tokens = 8}, nil, bad_gen[:], context.allocator)
		model.free_generated_candidates(bad_gen[:nb], context.allocator)
		testing.expect_value(t, stb, model.Status.Failed)
		testing.expect_value(t, eng.kkc_cache.len, 0)
		testing.expect(t, !eng.kkc_cache.last_logits_valid, "gen gpu error clears cache")

		rec_gen: [3]model.Generated_Candidate
		n_rec_g, st_rec_g := adp.generate(hm, model.Generate_Request{left = "ab", reading = "ef", num_beams = 3, max_new_tokens = 8}, nil, rec_gen[:], context.allocator)
		defer model.free_generated_candidates(rec_gen[:n_rec_g], context.allocator)
		testing.expect_value(t, st_rec_g, model.Status.Done)
		testing.expect_value(t, n_rec_g, n_ref_g)
		for i in 0 ..< min(n_rec_g, n_ref_g) {
			testing.expect_value(t, rec_gen[i].surface, ref_gen[i].surface)
		}

		// 5. Inject allocation failure during score and generate: leaves no stale cache and recovers cleanly.
		eng.inject_alloc_fail_once = true
		testing.expect_value(t, adp.score(hm, req2, nil, bad_scores[:]), model.Status.Failed)
		rec_scores2: [2]model.Score
		testing.expect_value(t, adp.score(hm, req, nil, rec_scores2[:]), model.Status.Done)
		for i in 0 ..< 2 {
			testing.expectf(t, math.abs(rec_scores2[i].log_prob - ref_scores[i].log_prob) < 1e-5, "post-alloc-fail score[%d]", i)
		}

		eng.inject_alloc_fail_once = true
		nb2, stb2 := adp.generate(hm, model.Generate_Request{left = "zz", reading = "xx", num_beams = 3, max_new_tokens = 8}, nil, bad_gen[:], context.allocator)
		model.free_generated_candidates(bad_gen[:nb2], context.allocator)
		testing.expect_value(t, stb2, model.Status.Failed)
		rec_gen2: [3]model.Generated_Candidate
		n_rec_g2, st_rec_g2 := adp.generate(hm, model.Generate_Request{left = "ab", reading = "ef", num_beams = 3, max_new_tokens = 8}, nil, rec_gen2[:], context.allocator)
		defer model.free_generated_candidates(rec_gen2[:n_rec_g2], context.allocator)
		testing.expect_value(t, st_rec_g2, model.Status.Done)
		testing.expect_value(t, n_rec_g2, n_ref_g)
	}

	// 6. Keep-awake mode opens with 0 GPU CBs, scores cleanly, and shuts down cleanly.
	h_ka, err_ka := open_with_options(w_dir, Open_Options{enable_keep_awake = true}, context.allocator)
	testing.expect_value(t, err_ka, model.Error.None)
	testing.expect_value(t, command_buffers_submitted(h_ka), u64(0))
	ka_scores: [2]model.Score
	testing.expect_value(t, adp.score(h_ka, req, nil, ka_scores[:]), model.Status.Done)
	adp.close(h_ka)

	// 7. Inject host allocation failure at every step of Metal open_with_options until convergence,
	//    plus build_candidate_trie growth OOM during Metal scoring: zero leaks and no stale cache.
	{
		Mtl_Fail_Alloc_State :: struct {
			backing:     runtime.Allocator,
			fail_after:  int,
			alloc_count: int,
			force_fail:  bool,
		}
		mtl_fail_alloc_proc :: proc(
			allocator_data: rawptr,
			mode: runtime.Allocator_Mode,
			size, alignment: int,
			old_memory: rawptr,
			old_size: int,
			location := #caller_location,
		) -> ([]byte, runtime.Allocator_Error) {
			st := (^Mtl_Fail_Alloc_State)(allocator_data)
			if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
				if st.force_fail || (st.fail_after >= 0 && st.alloc_count >= st.fail_after) {
					return nil, .Out_Of_Memory
				}
				st.alloc_count += 1
			}
			return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
		}

		reached_ok := false
		ok_step := -1
		for k in 0 ..< 256 {
			st := Mtl_Fail_Alloc_State{backing = context.allocator, fail_after = k}
			fa := runtime.Allocator{procedure = mtl_fail_alloc_proc, data = &st}
			ho, eo := open_with_options(w_dir, Open_Options{}, fa)
			if eo == .None {
				reached_ok = true
				ok_step = k
				adp.close(ho)
				break
			}
			testing.expect(t, ho == nil, "failed metal open returns nil handle")
			testing.expect_value(t, eo, model.Error.Memory)
		}
		testing.expect(t, reached_ok, "Metal open_with_options must converge to .None")
		testing.expectf(t, ok_step >= 5, "Metal open_with_options expected >= 5 alloc steps, got %d", ok_step)

		// Trie growth OOM during Metal score leaves caches untouched and recovers cleanly.
		st := Mtl_Fail_Alloc_State{backing = context.allocator, fail_after = -1}
		fa := runtime.Allocator{procedure = mtl_fail_alloc_proc, data = &st}
		ho, eo := open_with_options(w_dir, Open_Options{}, fa)
		testing.expect_value(t, eo, model.Error.None)
		defer adp.close(ho)

		eng_o := (^Metal_Engine)(ho)
		prime_sc: [2]model.Score
		testing.expect_value(t, adp.score(ho, req, nil, prime_sc[:]), model.Status.Done)
		if !eng_o.using_fallback {
			saved_kkc_len := eng_o.kkc_cache.len
			saved_lm_len := eng_o.lm_cache.len

			big_cands: [16]string
			for i in 0 ..< len(big_cands) {
				buf: [20]u8
				buf[0] = u8('A' + i)
				for j in 1 ..< len(buf) {
					buf[j] = u8('a' + ((i + j) % 26))
				}
				big_cands[i] = strings.clone(string(buf[:]))
			}
			defer for s in big_cands { delete(s) }

			st.force_fail = true
			out_oom: [16]model.Score
			req_big_trie := model.Request{left = "zz", reading = "xx", candidates = big_cands[:]}
			testing.expect_value(t, adp.score(ho, req_big_trie, nil, out_oom[:]), model.Status.Failed)
			st.force_fail = false

			testing.expect_value(t, len(eng_o.trie_nodes), 0)
			testing.expect_value(t, eng_o.kkc_cache.len, saved_kkc_len)
			testing.expect(t, eng_o.kkc_cache.last_logits_valid, "Metal trie OOM leaves kkc_cache intact")
			testing.expect_value(t, eng_o.lm_cache.len, saved_lm_len)

			rec_sc: [2]model.Score
			testing.expect_value(t, adp.score(ho, req, nil, rec_sc[:]), model.Status.Done)
			for i in 0 ..< 2 {
				testing.expectf(t, math.abs(rec_sc[i].log_prob - ref_scores[i].log_prob) < 1e-4, "post-trie-oom metal score[%d]", i)
			}
		}
	}
}

// LM3: deadline or cancellation asserted during Metal GPU work
// must return .Deadline / .Cancelled (never .Done) and leave the handle usable and consistent.
@(test)
test_gpt2_metal_lm3_post_gpu_deadline_and_cancel :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin {
		return
	}
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-mtl-lm3-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	cfg := tiny_gpt2_config()
	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp_dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-mtl-lm3", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

	hm, em := adapter().open(tmp_dir, context.allocator)
	testing.expect_value(t, em, model.Error.None)
	defer adapter().close(hm)
	hf, ef := adapter().open(tmp_dir, context.allocator)
	testing.expect_value(t, ef, model.Error.None)
	defer adapter().close(hf)

	eng := (^Metal_Engine)(hm)
	if eng.using_fallback {
		return
	}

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
		testing.expect(t, math.abs(out_reused[i].log_prob - out_fresh[i].log_prob) < 1e-4, "gpt2 metal reused matches fresh")
	}
}

// LL8: out-of-range BPE token IDs inside konbu.weights are refused
// by inspect_weights and every backend (plain, accelerate, metal).
@(test)
test_gpt2_metal_ll8_oob_token_ids_refused_by_all_backends :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-gpt2-ll8-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	cfg := tiny_gpt2_config()
	sf_path, _ := filepath.join({tmp, "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")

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
	_, cmsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-ll8", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

	testing.expect_value(t, gpt2.inspect_weights(tmp), model.Error.None)
	for ad in ([3]model.Adapter{gpt2.plain_adapter(), gpt2.accelerate_adapter(), adapter()}) {
		h, err := ad.open(tmp, context.allocator)
		testing.expect_value(t, err, model.Error.None)
		if err == .None { ad.close(h) }
	}

	orig, rerr := os.read_entire_file_from_path(w_path, context.allocator)
	testing.expect(t, rerr == nil, "read weights")
	defer delete(orig)

	hdr := (^gpt2.Weights_Header)(raw_data(orig))
	tok_off := int(hdr.sections[gpt2.SECTION_TOKENIZER].offset)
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
		testing.expect_value(t, gpt2.inspect_weights(dir), model.Error.Bad_Format)
		for ad in ([3]model.Adapter{gpt2.plain_adapter(), gpt2.accelerate_adapter(), adapter()}) {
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
	check_refused(t, tmp, "gpt2 byte_to_token oob")

	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).left = cfg.vocab_size
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.left oob")
	check_refused(t, tmp, "gpt2 merge.left oob")

	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).right = cfg.vocab_size + 1
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.right oob")
	check_refused(t, tmp, "gpt2 merge.right oob")

	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).merged = 5_000_000
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.merged oob")
	check_refused(t, tmp, "gpt2 merge.merged oob")
}

// Metal submits 0 GPU work on open / while idle, runs keep-awake
// only during an active typing burst, and returns to 0 GPU work after the burst ends.
@(test)
test_gpt2_metal_no_gpu_on_open_and_quiet_after_burst :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin {
		return
	}
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-mtl-ka-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	cfg := tiny_gpt2_config()
	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp_dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-mtl-ka", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

	h, err := open_with_options(tmp_dir, Open_Options{enable_keep_awake = true}, context.allocator)
	testing.expect_value(t, err, model.Error.None)
	defer adapter().close(h)
	if (^Metal_Engine)(h).using_fallback {
		return
	}

	// Zero GPU work on open and while idle.
	testing.expect_value(t, command_buffers_submitted(h), u64(0))
	time.sleep(80 * time.Millisecond)
	testing.expect_value(t, command_buffers_submitted(h), u64(0))

	// Score one request (starts typing burst).
	req := model.Request{
		left       = "",
		right      = "",
		reading    = "あ",
		candidates = []string{"あ", "亜"},
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	cancel: u32 = 0
	out: [2]model.Score
	testing.expect_value(t, adapter().score(h, req, &cancel, out[:]), model.Status.Done)
	cbs_after_score := command_buffers_submitted(h)
	testing.expect(t, cbs_after_score >= 1, "at least 1 CB submitted for score")

	// Wait past the 300 ms burst tail so keep-awake stops.
	time.sleep(420 * time.Millisecond)
	cbs_after_burst := command_buffers_submitted(h)
	testing.expect(t, cbs_after_burst > cbs_after_score, "keep-awake submitted CBs during burst tail")

	// Confirm zero GPU work after the burst ends.
	time.sleep(150 * time.Millisecond)
	cbs_quiet := command_buffers_submitted(h)
	testing.expect_value(t, cbs_quiet, cbs_after_burst)
}

@(test)
test_s08c_metal_long_line_prompt_cache_reuse_and_parity :: proc(t: ^testing.T) {
	cfg := tiny_gpt2_config()
	cfg.max_seq = 512
	tmp, terr := os.make_directory_temp("", "konbu-metal-s08c-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	sf_path, _ := filepath.join({tmp, "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-metal-s08c", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

	hm, merr := adapter().open(tmp, context.allocator)
	testing.expect_value(t, merr, model.Error.None)
	defer adapter().close(hm)
	hc, cerr := gpt2.accelerate_adapter().open(tmp, context.allocator)
	testing.expect_value(t, cerr, model.Error.None)
	defer gpt2.accelerate_adapter().close(hc)

	testing.expect_value(t, adapter().info(hm).max_tokens, gpt2.MAX_TOTAL_TOKENS)

	long_left := strings.repeat("abcdefghij", 20)
	defer delete(long_left)
	long_right := strings.repeat("0123456789", 20)
	defer delete(long_right)
	full_reading := "abcdefgh"
	fut := time.tick_add(time.tick_now(), 30 * time.Second)
	cancel: u32 = 0
	out_m: [2]model.Score
	out_c: [2]model.Score

	for step in 1 ..= len(full_reading) {
		rd := full_reading[:step]
		cands := [2]string{rd, "Z"}
		tr_m: model.Trace
		req_m := model.Request{
			left                   = long_left,
			right                  = long_right,
			reading                = rd,
			candidates             = cands[:],
			deadline               = fut,
			trace                  = &tr_m,
			context_range          = model.context_range_line(),
			context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
		}
		req_c := req_m
		req_c.trace = nil

		testing.expect_value(t, adapter().score(hm, req_m, &cancel, out_m[:]), model.Status.Done)
		testing.expect_value(t, gpt2.accelerate_adapter().score(hc, req_c, &cancel, out_c[:]), model.Status.Done)
		for ci in 0 ..< 2 {
			testing.expectf(t, math.abs(out_m[ci].log_prob - out_c[ci].log_prob) < 5e-3,
				"step %d cand %d metal=%f cpu=%f", step, ci, out_m[ci].log_prob, out_c[ci].log_prob)
		}

		kkc_bp := u32(0)
		lm_bp := u32(0)
		for pi in 0 ..< tr_m.pass_count {
			pt := tr_m.passes[pi]
			if pt.kind == .GPT2_KKC { kkc_bp = pt.b_prompt }
			if pt.kind == .GPT2_Self_LM { lm_bp = pt.b_prompt }
		}
		if step == 1 {
			testing.expect(t, kkc_bp >= 60, "Metal key 1 computes initial long-line KKC prompt")
			testing.expectf(t, lm_bp == 0, "Metal key 1 reuses KKC left-context KV without recomputing Self-LM prompt (got %d)", lm_bp)
		} else {
			testing.expectf(t, kkc_bp <= 4, "Metal step %d recomputed %d KKC prompt tokens", step, kkc_bp)
			testing.expectf(t, lm_bp == 0, "Metal step %d recomputed %d Self-LM prompt tokens", step, lm_bp)
		}
	}
}

@(test)
test_gpt2_metal_speculative_beam_parity_and_known_kkc_reuse :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-spec-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer { delete(valid_dir); delete(sf_path); delete(out_path) }
	_ = os.make_directory(valid_dir)

	cfg := tiny_gpt2_config()
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg, context.allocator, bias_eos_and_ascii = true), "write synthetic safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-metal-spec", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	hm, em := adapter().open(valid_dir, context.allocator)
	hc, ec := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ec == .None, "open engines")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(hc)
	eng := (^Metal_Engine)(hm)

	// 1. Exact parity between undrafted Metal, drafted Metal (exact/partial/mismatched), and CPU Accelerate
	//    across both greedy (K=1) and 5-beam (K=5), plus CB reduction on exact draft.
	for nb in ([2]int{1, 5}) {
		tr_undraft: model.Trace
		gm_base: [model.MAX_BEAMS]model.Generated_Candidate
		gc_base: [model.MAX_BEAMS]model.Generated_Candidate
		nm_b, stm_b := adapter().generate(hm, model.Generate_Request{
			left = "ctx", reading = "ab", num_beams = nb, max_new_tokens = 20, trace = &tr_undraft,
		}, nil, gm_base[:], context.allocator)
		nc_b, stc_b := gpt2.accelerate_adapter().generate(hc, model.Generate_Request{
			left = "ctx", reading = "ab", num_beams = nb, max_new_tokens = 20,
		}, nil, gc_base[:], context.allocator)
		defer model.free_generated_candidates(gm_base[:nm_b], context.allocator)
		defer model.free_generated_candidates(gc_base[:nc_b], context.allocator)
		testing.expect_value(t, stm_b, model.Status.Done)
		testing.expect_value(t, stc_b, model.Status.Done)
		testing.expect(t, nm_b >= 1, "beam produces >= 1 candidate")
		testing.expect_value(t, nm_b, nc_b)
		for i in 0 ..< nm_b {
			testing.expect_value(t, gm_base[i].surface, gc_base[i].surface)
			testing.expect(t, gm_base[i].exact_canonical_kkc, "canonical KKC flag set")
			testing.expectf(t, math.abs(gm_base[i].log_prob - gc_base[i].log_prob) < 1e-3, "undrafted nb=%d i=%d", nb, i)
		}

		// Exact draft must match undrafted output identically and use fewer CBs when length >= 3.
		tr_draft: model.Trace
		gm_exact: [model.MAX_BEAMS]model.Generated_Candidate
		nm_e, stm_e := adapter().generate(hm, model.Generate_Request{
			left = "ctx", reading = "ab", num_beams = nb, max_new_tokens = 20,
			draft_surface = gm_base[0].surface, trace = &tr_draft,
		}, nil, gm_exact[:], context.allocator)
		defer model.free_generated_candidates(gm_exact[:nm_e], context.allocator)
		testing.expect_value(t, stm_e, model.Status.Done)
		testing.expect_value(t, nm_e, nm_b)
		for i in 0 ..< nm_b {
			testing.expect_value(t, gm_exact[i].surface, gm_base[i].surface)
			testing.expectf(t, math.abs(gm_exact[i].log_prob - gm_base[i].log_prob) < 1e-4, "exact-draft nb=%d i=%d", nb, i)
		}
		if !eng.using_fallback && nb == 1 && len(gm_base[0].surface) >= 3 {
			testing.expectf(t, tr_draft.total_gpu_cbs < tr_undraft.total_gpu_cbs,
				"speculative greedy exact draft should cut CBs (%d < %d)", tr_draft.total_gpu_cbs, tr_undraft.total_gpu_cbs)
		}

		// Mismatched draft must also produce exact undrafted output.
		gm_mis: [model.MAX_BEAMS]model.Generated_Candidate
		nm_m, stm_m := adapter().generate(hm, model.Generate_Request{
			left = "ctx", reading = "ab", num_beams = nb, max_new_tokens = 20, draft_surface = "zzzzzz",
		}, nil, gm_mis[:], context.allocator)
		defer model.free_generated_candidates(gm_mis[:nm_m], context.allocator)
		testing.expect_value(t, stm_m, model.Status.Done)
		testing.expect_value(t, nm_m, nm_b)
		for i in 0 ..< nm_b {
			testing.expect_value(t, gm_mis[i].surface, gm_base[i].surface)
			testing.expectf(t, math.abs(gm_mis[i].log_prob - gm_base[i].log_prob) < 1e-4, "mismatch-draft nb=%d i=%d", nb, i)
		}
	}

	// 2. Metal known_kkc_log_probs reuse skips KKC pass (1 CB Self-LM only), sets diverge_at = 0
	//    (never claiming exact greedy argmax), and matches full scoring, while allow_self_lm_skip safely
	//    preserves full Self-LM scale.
	cands := []string{"a", "b", "cd", "ef", "gh"}
	tr_full, tr_known: model.Trace
	sm_full, sm_known: [5]model.Score
	testing.expect_value(t, adapter().score(hm, model.Request{left = "ctx", reading = "ab", candidates = cands, trace = &tr_full}, nil, sm_full[:]), model.Status.Done)
	known := [5]f32{sm_full[0].kkc_log_prob, sm_full[1].kkc_log_prob, sm_full[2].kkc_log_prob, sm_full[3].kkc_log_prob, sm_full[4].kkc_log_prob}
	testing.expect_value(t, adapter().score(hm, model.Request{
		left = "ctx", reading = "ab", candidates = cands, trace = &tr_known,
		known_kkc_log_probs = known[:], allow_self_lm_skip = true,
	}, nil, sm_known[:]), model.Status.Done)
	testing.expect_value(t, tr_full.pass_count, 2)
	testing.expect_value(t, tr_known.pass_count, 1)
	testing.expect_value(t, tr_known.passes[0].kind, model.Trace_Pass_Kind.GPT2_Self_LM)
	for i in 0 ..< 5 {
		testing.expect_value(t, sm_known[i].diverge_at, i32(0))
		testing.expectf(t, math.abs(sm_known[i].log_prob - sm_full[i].log_prob) < 1e-4, "metal known_kkc cand %d", i)
	}
}

@(test)
test_gpt2_metal_q6_and_wte_q8_parity :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-q6-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "make vocab")
	defer delete(tok_blob)

	// Exercise both C=64 (K%128==64 tail unpack_q6_2) and C=128 (unpack_q6_4 main loop)
	// across all 4 Metal linear GEMM batch sizes (m8, m16, m32, m64), scoring, and beam generation.
	for C_val in ([2]u32{64, 128}) {
		sub_dir := fmt.aprintf("%s/c%d", tmp_dir, C_val)
		defer delete(sub_dir)
		_ = os.make_directory(sub_dir)
		sf_path, _ := filepath.join({sub_dir, "model.safetensors"})
		w_path, _ := filepath.join({sub_dir, "konbu.weights"})
		defer { delete(sf_path); delete(w_path) }

		cfg := gpt2.Model_Config{
			vocab_size        = 260,
			hidden_size       = C_val,
			intermediate_size = C_val * 2,
			num_layers        = 2,
			num_heads         = C_val / 64,
			head_dim          = 64,
			max_seq           = 128,
			norm_eps          = 1e-5,
		}
		testing.expect(t, write_synthetic_safetensors(sf_path, cfg, bias_eos_and_ascii = true), "write sf")
		sha: [32]u8
		_, emsg, cok := gpt2.convert_safetensors(
			sf_path, tok_blob, cfg, "synth-metal-q6", sha, w_path, context.allocator,
			quant_mode = .Q6_G64, quantize_wte_q8 = true,
		)
		defer delete(emsg)
		testing.expectf(t, cok, "convert Q6_G64 failed: %s", emsg)

		hm, em := adapter().open(sub_dir, context.allocator)
		ha, ea := gpt2.accelerate_adapter().open(sub_dir, context.allocator)
		testing.expect_value(t, em, model.Error.None)
		testing.expect_value(t, ea, model.Error.None)
		defer adapter().close(hm)
		defer gpt2.accelerate_adapter().close(ha)

		// Verify dtype-gated PSO compilation: Q6 layers + Q8 wte must NOT compile F16 or Q6-embed PSOs.
		eng_m := (^Metal_Engine)(hm)
		if !eng_m.using_fallback {
			testing.expect(t, eng_m.pso_embed_pos == nil, "unused F16 embed PSO must be nil")
			testing.expect(t, eng_m.pso_embed_pos_q6 == nil, "unused Q6 embed PSO must be nil")
			testing.expect(t, eng_m.pso_embed_pos_q8 != nil, "Q8 embed PSO must be compiled")
			testing.expect(t, eng_m.pso_linear_narrow == nil, "unused F16 linear PSO must be nil")
			testing.expect(t, eng_m.pso_linear_narrow_q8 != nil, "Q8 linear PSO must be compiled for wte head")
			testing.expect(t, eng_m.pso_linear_narrow_q6 != nil, "Q6 linear PSO must be compiled for layers")
		}

		// Exercise M=4 (m8), M=12 (m16), M=24 (m32), and M=40 (m64) via forward_raw_tokens.
		lm := make([]f32, int(cfg.vocab_size))
		la := make([]f32, int(cfg.vocab_size))
		defer { delete(lm); delete(la) }
		for seq_len in ([4]int{4, 12, 24, 40}) {
			toks := make([]u32, seq_len)
			defer delete(toks)
			toks[0] = 2
			for i in 1 ..< seq_len {
				toks[i] = u32(4 + 'a' + (i % 20))
			}
			testing.expect(t, forward_raw_tokens(hm, toks, false, lm), "metal raw")
			testing.expect(t, gpt2.forward_raw_tokens((^gpt2.Engine)(ha), toks, false, la), "accel raw")
			max_d := f32(0)
			for i in 0 ..< int(cfg.vocab_size) {
				d := math.abs(lm[i] - la[i])
				if d > max_d { max_d = d }
			}
			testing.expectf(t, max_d < 1e-4, "Metal vs Accel Q6+wteQ8 diff=%v (C=%d, M=%d)", max_d, C_val, seq_len)
		}

		// Score parity (KKC + Self-LM + Right-LM) and speculative beam generation parity.
		cands := []string{"ab", "cd", "efg", "abcd", "bcde"}
		req := model.Request{left = "xy", right = "zz", reading = "ab", candidates = cands}
		sm, sa: [5]model.Score
		testing.expect_value(t, adapter().score(hm, req, nil, sm[:]), model.Status.Done)
		testing.expect_value(t, gpt2.accelerate_adapter().score(ha, req, nil, sa[:]), model.Status.Done)
		for i in 0 ..< 5 {
			testing.expectf(t, math.abs(sm[i].log_prob - sa[i].log_prob) < 1e-3, "Q6 score cand %d diff=%v (metal=%v accel=%v, C=%d)", i, math.abs(sm[i].log_prob - sa[i].log_prob), sm[i].log_prob, sa[i].log_prob, C_val)
		}

		gm, ga: [5]model.Generated_Candidate
		greq := model.Generate_Request{left = "xy", reading = "ab", num_beams = 3, max_new_tokens = 8, draft_surface = "abcd"}
		nm, stm := adapter().generate(hm, greq, nil, gm[:], context.allocator)
		na, sta := gpt2.accelerate_adapter().generate(ha, greq, nil, ga[:], context.allocator)
		defer model.free_generated_candidates(gm[:nm], context.allocator)
		defer model.free_generated_candidates(ga[:na], context.allocator)
		testing.expect_value(t, stm, model.Status.Done)
		testing.expect_value(t, sta, model.Status.Done)
		testing.expect_value(t, nm, na)
		for i in 0 ..< min(nm, na) {
			testing.expect_value(t, gm[i].surface, ga[i].surface)
			testing.expectf(t, math.abs(gm[i].log_prob - ga[i].log_prob) < 1e-4, "Q6 beam %d (C=%d)", i, C_val)
		}
	}
}

@(test)
test_gpt2_metal_fused_kkc_self_lm_single_cb_and_parity :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-metal-fused-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer { delete(valid_dir); delete(sf_path); delete(out_path) }
	_ = os.make_directory(valid_dir)

	cfg := gpt2.Model_Config{
		vocab_size        = 260,
		hidden_size       = 64,
		intermediate_size = 128,
		num_layers        = 2,
		num_heads         = 1,
		head_dim          = 64,
		max_seq           = 128,
		norm_eps          = 1e-5,
	}
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "make vocab")
	defer delete(tok_blob)
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg, bias_eos_and_ascii = true), "write synthetic safetensors")
	sha: [32]u8
	_, cerr, ok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-fused", sha, out_path, context.allocator, quant_mode = .Q6_G64, quantize_wte_q8 = true)
	defer delete(cerr)
	testing.expectf(t, ok, "convert q6: %s", cerr)

	hm, em := adapter().open(valid_dir, context.allocator)
	ha, ea := gpt2.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ea == .None, "open handles")
	defer adapter().close(hm)
	defer gpt2.accelerate_adapter().close(ha)

	// 1. Small batch (B_k + B_l <= 64, fused_head == true) with left + right context:
	//    must execute in 1 GPU command buffer and match CPU Accelerate.
	cands1 := []string{"ab", "cd", "ef", "gh"}
	tr1: model.Trace
	req1 := model.Request{left = "xy", right = "zz", reading = "ab", candidates = cands1, trace = &tr1}
	sm1, sa1: [4]model.Score
	testing.expect_value(t, adapter().score(hm, req1, nil, sm1[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(ha, model.Request{left = "xy", right = "zz", reading = "ab", candidates = cands1}, nil, sa1[:]), model.Status.Done)
	for i in 0 ..< 4 {
		testing.expectf(t, math.abs(sm1[i].kkc_log_prob - sa1[i].kkc_log_prob) < 2e-3, "fused1 kkc[%d]", i)
		testing.expectf(t, math.abs(sm1[i].log_prob - sa1[i].log_prob) < 2e-3, "fused1 total[%d] metal=%f accel=%f", i, sm1[i].log_prob, sa1[i].log_prob)
		testing.expect_value(t, sm1[i].diverge_at, sa1[i].diverge_at)
	}
	if !(^Metal_Engine)(hm).using_fallback {
		testing.expect_value(t, tr1.total_gpu_cbs, u32(1))
	}

	// 2. Larger batch (64 < B_k + B_l <= 128, exercising fused_kkc_tail / non-fused head) with empty left:
	//    still 1 GPU command buffer and exact parity with CPU Accelerate.
	cands2 := []string{
		"abcdefghij", "abcdefghik", "abcdefghil", "abcdefghim",
		"abcdexxxxx", "abcdeyyyyy", "abcdezzzzz", "abcdewwwww",
	}
	tr2: model.Trace
	req2 := model.Request{left = "", right = "", reading = "abcdefghij", candidates = cands2, trace = &tr2}
	sm2, sa2: [8]model.Score
	testing.expect_value(t, adapter().score(hm, req2, nil, sm2[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(ha, model.Request{left = "", right = "", reading = "abcdefghij", candidates = cands2}, nil, sa2[:]), model.Status.Done)
	for i in 0 ..< 8 {
		testing.expectf(t, math.abs(sm2[i].kkc_log_prob - sa2[i].kkc_log_prob) < 3e-3, "fused2 kkc[%d]", i)
		testing.expectf(t, math.abs(sm2[i].log_prob - sa2[i].log_prob) < 3e-3, "fused2 total[%d] metal=%f accel=%f", i, sm2[i].log_prob, sa2[i].log_prob)
		testing.expect_value(t, sm2[i].diverge_at, sa2[i].diverge_at)
	}
	if !(^Metal_Engine)(hm).using_fallback {
		testing.expect_value(t, tr2.total_gpu_cbs, u32(1))
	}

	// 3. Interleaved score (left=A), self_lm_only (left=B), score (left=A), self_lm_only (left=A),
	//    and wide right-context fused scoring (n_slm_nodes > 48) must stay exact vs CPU with 1 CB.
	left_a := "alpha-context-0123456789"
	left_b := "beta-different-987654321"
	right_w := "right-context-tail-abcdefghij"
	cands_w := []string{"ab", "cd", "ef", "gh", "ij", "kl"}
	tr_w: model.Trace
	sm_w, sa_w: [6]model.Score
	req_w := model.Request{left = left_a, right = right_w, reading = "ab", candidates = cands_w, trace = &tr_w}
	testing.expect_value(t, adapter().score(hm, req_w, nil, sm_w[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(ha, model.Request{left = left_a, right = right_w, reading = "ab", candidates = cands_w}, nil, sa_w[:]), model.Status.Done)
	for i in 0 ..< len(cands_w) {
		testing.expectf(t, math.abs(sm_w[i].log_prob - sa_w[i].log_prob) < 3e-3, "wide right cand %d metal=%f accel=%f", i, sm_w[i].log_prob, sa_w[i].log_prob)
	}
	if !(^Metal_Engine)(hm).using_fallback {
		testing.expect_value(t, tr_w.total_gpu_cbs, u32(1))
		testing.expect_value(t, tr_w.passes[1].b_prompt, u32(0))
	}

	// Interleave self_lm_only with left=B (overwrites lm_cache.last_logits_buf), then repeat score with left=A
	// (kkc_cache still has left=A, lm_logits now has left=B -> must recompute 1 prompt token, zero stale logits).
	lm_out_m, lm_out_a: [2]model.Score
	lm_req_b := model.Request{left = left_b, reading = "ab", candidates = []string{"ab", "cd"}, self_lm_only = true}
	testing.expect_value(t, adapter().score(hm, lm_req_b, nil, lm_out_m[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(ha, lm_req_b, nil, lm_out_a[:]), model.Status.Done)
	for i in 0 ..< 2 {
		testing.expectf(t, math.abs(lm_out_m[i].log_prob - lm_out_a[i].log_prob) < 3e-3, "self_lm_only B[%d]", i)
	}

	sm_w2: [6]model.Score
	testing.expect_value(t, adapter().score(hm, model.Request{left = left_a, right = right_w, reading = "ab", candidates = cands_w}, nil, sm_w2[:]), model.Status.Done)
	for i in 0 ..< len(cands_w) {
		testing.expectf(t, math.abs(sm_w2[i].log_prob - sa_w[i].log_prob) < 3e-3, "interleaved score A[%d] metal=%f accel=%f", i, sm_w2[i].log_prob, sa_w[i].log_prob)
	}

	// self_lm_only with left=A reuses kkc_cache KV + lm_logits cleanly.
	sm_only, sa_only: [6]model.Score
	testing.expect_value(t, adapter().score(hm, model.Request{left = left_a, right = right_w, reading = "ab", candidates = cands_w, self_lm_only = true}, nil, sm_only[:]), model.Status.Done)
	testing.expect_value(t, gpt2.accelerate_adapter().score(ha, model.Request{left = left_a, right = right_w, reading = "ab", candidates = cands_w, self_lm_only = true}, nil, sa_only[:]), model.Status.Done)
	for i in 0 ..< len(cands_w) {
		testing.expectf(t, math.abs(sm_only[i].log_prob - sa_only[i].log_prob) < 3e-3, "self_lm_only A[%d] metal=%f accel=%f", i, sm_only[i].log_prob, sa_only[i].log_prob)
	}
}

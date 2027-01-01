#+test
package gpt2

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

@(private = "file")
tiny_gpt2_config :: proc() -> Model_Config {
	return Model_Config{
		vocab_size        = 260,
		hidden_size       = 32,
		intermediate_size = 64,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 16,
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
write_synthetic_safetensors :: proc(path: string, cfg: Model_Config, allocator := context.allocator) -> bool {
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)

	Spec :: struct {
		name:  string,
		numel: u64,
		fill:  int, // 0: deterministic small pattern, 1: ones, 2: zeros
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
			case:
				v = f32(int((i * 17 + u64(idx) * 31) % 23) - 11) * 0.03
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
test_gpt2_convert_conformance_and_backends :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-test-*", context.allocator)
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
	stats, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors failed: %s", emsg)
	testing.expect_value(t, stats.total_tensors, 4 + 12 * int(cfg.num_layers))

	// Create truncated and wrong-model fixtures.
	trunc_path, _ := filepath.join({trunc_dir, "konbu.weights"})
	wrong_path, _ := filepath.join({wrong_dir, "konbu.weights"})
	defer {
		delete(trunc_path)
		delete(wrong_path)
	}
	raw_w, rerr := os.read_entire_file_from_path(out_path, context.allocator)
	testing.expect(t, rerr == nil, "read converted weights")
	defer delete(raw_w)
	_ = os.write_entire_file(trunc_path, raw_w[:PAGE_SIZE + 64])

	wrong_buf := make([]u8, len(raw_w))
	defer delete(wrong_buf)
	copy(wrong_buf, raw_w)
	hdr := (^Weights_Header)(raw_data(wrong_buf))
	hdr.adapter_name = {}
	copy(hdr.adapter_name[:], "other-adapter")
	_ = os.write_entire_file(wrong_path, wrong_buf)

	ccfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}

	ok_p, msg_p := model.run_conformance(plain_adapter(), ccfg)
	defer delete(msg_p)
	testing.expectf(t, ok_p, "plain conformance failed: %s", msg_p)

	ok_a, msg_a := model.run_conformance(accelerate_adapter(), ccfg)
	defer delete(msg_a)
	testing.expectf(t, ok_a, "accelerate conformance failed: %s", msg_a)

	// Plain vs Accelerate parity on identical requests (including Self-LM).
	hp, ep := plain_adapter().open(valid_dir, context.allocator)
	ha, ea := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ep == .None && ea == .None, "open both backends")
	defer plain_adapter().close(hp)
	defer accelerate_adapter().close(ha)

	cands := []string{"京都で働く", "今日とで働く", "きょうとではたらく"}
	req := model.Request{
		left       = "来月から",
		right      = "",
		reading    = "きょうとではたらく",
		candidates = cands,
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	sp: [3]model.Score
	sa: [3]model.Score
	testing.expect_value(t, plain_adapter().score(hp, req, nil, sp[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(ha, req, nil, sa[:]), model.Status.Done)

	for i in 0 ..< len(cands) {
		diff := math.abs(sp[i].log_prob - sa[i].log_prob)
		testing.expectf(t, diff < 1e-4, "cand %d plain=%f accel=%f diff=%f", i, sp[i].log_prob, sa[i].log_prob, diff)
		testing.expect_value(t, sp[i].diverge_at, sa[i].diverge_at)
	}

	// Self-LM weight = 0 vs 0.5 produces strictly lower (more negative) log_probs with self-LM.
	set_self_lm_weight(hp, 0.0)
	sp_nolm: [3]model.Score
	testing.expect_value(t, plain_adapter().score(hp, req, nil, sp_nolm[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expect(t, sp[i].log_prob <= sp_nolm[i].log_prob, "self-lm adds non-positive log-prob")
		testing.expect(t, sp[i].log_prob < sp_nolm[i].log_prob, "self-lm strictly changes non-empty candidate score")
	}
}

@(test)
test_gpt2_prompt_cache_invalidation_after_cancel_or_deadline :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-cache-*", context.allocator)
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
	_, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-cache", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors failed: %s", emsg)

	h_tested, e1 := accelerate_adapter().open(valid_dir, context.allocator)
	h_fresh, e2 := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, e1 == .None && e2 == .None, "open engines")
	defer accelerate_adapter().close(h_tested)
	defer accelerate_adapter().close(h_fresh)

	eng := (^Engine)(h_tested)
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
	testing.expect_value(t, accelerate_adapter().score(h_tested, req_left_a, nil, s_warm[:]), model.Status.Done)
	testing.expect(t, eng.lm_cache.len > 2 && eng.lm_cache.last_logits_valid, "lm_cache warmed with long prompt")

	// 2. Abort score_trie_pass on lm_cache with a diverging left context ("beta-left"),
	// sharing only the 2-token prefix [<s>, U+EE02] so lm_cache.len truncates to 2.
	cand_toks: [3]Candidate_Tokens
	max_cand_toks := 0
	for i in 0 ..< len(cands) {
		n, ok := encode_candidate(&eng.w.tok, cands[i], cand_toks[i].ids[:], cand_toks[i].byte_offs[:])
		testing.expect(t, ok, "encode cand")
		cand_toks[i].count = n
		if n > max_cand_toks { max_cand_toks = n }
	}
	_, trie_ok := build_candidate_trie(cand_toks[:], &eng.trie_nodes)
	testing.expect(t, trie_ok, "build candidate trie")

	lm_prompt_empty: [MAX_LM_PROMPT]u32
	empty_lm_len, empty_ok := build_self_lm_prompt(&eng.w.tok, "", 10, max_cand_toks, eng.lm_cache.cap, int(cfg.max_seq), lm_prompt_empty[:])
	testing.expect(t, empty_ok && empty_lm_len > 0, "build empty lm prompt")

	lm_prompt_b: [MAX_LM_PROMPT]u32
	n_lm_b, lm_ok := build_self_lm_prompt(&eng.w.tok, "beta-left", 10, max_cand_toks, eng.lm_cache.cap, int(cfg.max_seq), lm_prompt_b[:])
	testing.expect(t, lm_ok && n_lm_b > empty_lm_len, "build diverging lm prompt")

	cancel_flag := u32(1)
	s_abort: [3]model.Score
	st_cancel := score_trie_pass(
		eng, &eng.lm_cache, lm_prompt_b[:n_lm_b],
		cand_toks[:], cands, false, false,
		&cancel_flag, far_deadline, s_abort[:],
	)
	testing.expect_value(t, st_cancel, model.Status.Cancelled)
	testing.expect_value(t, eng.lm_cache.len, empty_lm_len)
	testing.expect(t, !eng.lm_cache.last_logits_valid, "cancelled truncation invalidates last_logits")

	// Also verify expired deadline leaves last_logits_valid false.
	past_deadline := time.Tick{_nsec = time.tick_now()._nsec - i64(time.Millisecond)}
	st_dl := score_trie_pass(
		eng, &eng.lm_cache, lm_prompt_b[:n_lm_b],
		cand_toks[:], cands, false, false,
		nil, past_deadline, s_abort[:],
	)
	testing.expect_value(t, st_dl, model.Status.Deadline)
	testing.expect_value(t, eng.lm_cache.len, empty_lm_len)
	testing.expect(t, !eng.lm_cache.last_logits_valid, "deadline truncation invalidates last_logits")

	// 3. Subsequent empty-left request (lm prompt length == 2 == truncated lm_cache.len)
	// must NOT reuse stale last_logits from "alpha-left"; it must match a fresh engine.
	req_empty := model.Request{
		left       = "",
		right      = "",
		reading    = "test-reading",
		candidates = cands,
		deadline   = far_deadline,
	}
	s_after: [3]model.Score
	s_fresh: [3]model.Score
	testing.expect_value(t, accelerate_adapter().score(h_tested, req_empty, nil, s_after[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(h_fresh, req_empty, nil, s_fresh[:]), model.Status.Done)
	testing.expect(t, eng.lm_cache.last_logits_valid, "lm_cache last_logits_valid restored")

	max_diff_warm := f32(0)
	for i in 0 ..< len(cands) {
		diff := math.abs(s_after[i].log_prob - s_fresh[i].log_prob)
		testing.expectf(t, diff < 1e-5, "cand %d after_cancel=%f fresh=%f diff=%f", i, s_after[i].log_prob, s_fresh[i].log_prob, diff)
		testing.expect_value(t, s_after[i].diverge_at, s_fresh[i].diverge_at)
		dw := math.abs(s_warm[i].log_prob - s_fresh[i].log_prob)
		if dw > max_diff_warm { max_diff_warm = dw }
	}
	testing.expect(t, max_diff_warm > 1e-3, "warm and empty-left scores must differ to rule out vacuous pass")

	// 4. forward_raw_tokens on kkc_cache after cancelled truncation must not reuse stale logits.
	raw_long := [6]u32{2, 20, 35, 42, 77, 100}
	raw_diverge := [5]u32{2, 20, 35, 99, 101}
	V := int(cfg.vocab_size)
	l_long := make([]f32, V)
	l_after := make([]f32, V)
	l_fresh := make([]f32, V)
	defer {
		delete(l_long)
		delete(l_after)
		delete(l_fresh)
	}
	testing.expect(t, forward_raw_tokens(eng, raw_long[:], true, l_long), "warm raw_long")
	testing.expect_value(t, eng.kkc_cache.len, 6)
	testing.expect(t, eng.kkc_cache.last_logits_valid, "kkc_cache valid after raw_long")

	st_kkc := score_trie_pass(
		eng, &eng.kkc_cache, raw_diverge[:],
		cand_toks[:], cands, true, true,
		&cancel_flag, far_deadline, s_abort[:],
	)
	testing.expect_value(t, st_kkc, model.Status.Cancelled)
	testing.expect_value(t, eng.kkc_cache.len, 3)
	testing.expect(t, !eng.kkc_cache.last_logits_valid, "kkc_cache last_logits invalidated")

	testing.expect(t, forward_raw_tokens(eng, raw_long[:3], true, l_after), "prefix raw after cancel")
	testing.expect(t, forward_raw_tokens((^Engine)(h_fresh), raw_long[:3], false, l_fresh), "fresh prefix raw")
	testing.expect(t, eng.kkc_cache.last_logits_valid, "kkc_cache valid restored")

	max_raw_diff := f32(0)
	max_long_vs_pref := f32(0)
	for i in 0 ..< V {
		d := math.abs(l_after[i] - l_fresh[i])
		if d > max_raw_diff { max_raw_diff = d }
		dl := math.abs(l_long[i] - l_fresh[i])
		if dl > max_long_vs_pref { max_long_vs_pref = dl }
	}
	testing.expectf(t, max_raw_diff < 1e-5, "raw prefix logits diff %f >= 1e-5", max_raw_diff)
	testing.expect(t, max_long_vs_pref > 1e-2, "raw_long and raw_prefix logits must differ")
}

@(test)
test_gpt2_beam_generation_decode_and_cache_safety :: proc(t: ^testing.T) {
	// 1. Unit test decode_beam_surface filtering and ideographic space normalization.
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)
	tok, open_ok := bpe.open_from_bytes(tok_blob)
	testing.expect(t, open_ok, "open bpe")

	{
		buf: [128]u8
		// Valid ASCII tokens: "ab"
		toks_ab := [?]u32{4 + u32('a'), 4 + u32('b')}
		s, ok := decode_beam_surface(&tok, toks_ab[:], "test", buf[:])
		testing.expect(t, ok)
		testing.expect_value(t, s, "ab")

		// Reject newline / tab / NUL control characters.
		toks_nl := [?]u32{4 + u32('a'), 4 + u32('\n'), 4 + u32('b')}
		_, ok_nl := decode_beam_surface(&tok, toks_nl[:], "test", buf[:])
		testing.expect(t, !ok_nl)

		// Reject PUA codepoint U+EE00 (UTF-8: EE B8 80).
		toks_pua := [?]u32{4 + 0xEE, 4 + 0xB8, 4 + 0x80}
		_, ok_pua := decode_beam_surface(&tok, toks_pua[:], "test", buf[:])
		testing.expect(t, !ok_pua)

		// Reject invalid UTF-8 byte sequence.
		toks_bad := [?]u32{4 + 0xFF, 4 + 0xFE}
		_, ok_bad := decode_beam_surface(&tok, toks_bad[:], "test", buf[:])
		testing.expect(t, !ok_bad)

		// Ideographic space U+3000 (UTF-8: E3 80 80) maps to ASCII space unless reading has U+3000.
		toks_sp := [?]u32{4 + u32('a'), 4 + 0xE3, 4 + 0x80, 4 + 0x80, 4 + u32('b')}
		s_ascii, ok_sp1 := decode_beam_surface(&tok, toks_sp[:], "a b", buf[:])
		testing.expect(t, ok_sp1)
		testing.expect_value(t, s_ascii, "a b")

		s_ideo, ok_sp2 := decode_beam_surface(&tok, toks_sp[:], "a\u3000b", buf[:])
		testing.expect(t, ok_sp2)
		testing.expect_value(t, s_ideo, "a\u3000b")
	}

	// 2. End-to-end CPU beam search: Plain vs Accelerate parity, cache reuse, and cancel/deadline safety.
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-beam-*", context.allocator)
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
	sha: [32]u8
	_, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-beam", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors failed: %s", emsg)

	hp, ep := plain_adapter().open(valid_dir, context.allocator)
	ha, ea := accelerate_adapter().open(valid_dir, context.allocator)
	hf, ef := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ep == .None && ea == .None && ef == .None, "open engines")
	defer plain_adapter().close(hp)
	defer accelerate_adapter().close(ha)
	defer accelerate_adapter().close(hf)

	// Bias eos_id (3) and ASCII 'a'..'d' rows in wte? Note weights are read-only mmap;
	// verify non-vacuous beam completion directly via beam_expand_step and end-to-end parity.
	{
		V := int(cfg.vocab_size)
		rows := make([]f32, 3 * V)
		defer delete(rows)
		for i in 0 ..< len(rows) { rows[i] = -10.0 }
		// Step 0: 'a' (-0.5) and 'b' (-1.0)
		rows[4 + int('a')] = 3.0
		rows[4 + int('b')] = 2.0
		st_b := Beam_Search_State{num_beams = 3, max_new_tokens = 6}
		nodes := make([dynamic]Trie_Node, 0, 16)
		defer delete(nodes)
		b0, n0, ok0 := beam_expand_step(&st_b, &tok, rows[:V], 1, V, &nodes)
		testing.expect(t, ok0 && b0 == 0 && n0 == 3, "step 0 expands 3 beams")

		// Step 1: beams emit EOS (3) or 'c'
		for i in 0 ..< 3 * V { rows[i] = -10.0 }
		rows[0 * V + 3] = 4.0 // "a" finishes
		rows[0 * V + 4 + int('c')] = 3.0 // "ac" continues
		rows[1 * V + 3] = 3.5 // "b" finishes
		rows[2 * V + 3] = 3.0
		b1, n1, ok1 := beam_expand_step(&st_b, &tok, rows[:3 * V], 3, V, &nodes)
		testing.expect(t, ok1 && b1 == 3 && n1 >= 0, "step 1 finishes beams")
		testing.expect(t, st_b.finished_count >= 2, "at least 2 beams finished")

		fin_out: [model.MAX_BEAMS]model.Generated_Candidate
		fc, fok := finalize_beam_results(&st_b, &tok, "test", fin_out[:], context.allocator)
		defer model.free_generated_candidates(fin_out[:fc], context.allocator)
		testing.expect(t, fok && fc >= 2, "finalize produced >= 2 distinct surfaces")
		testing.expect_value(t, fin_out[0].surface, "a")

		// decode_beam_surface rejects all ASCII control characters (< 0x20, 0x7F) and C1 controls.
		dec_buf: [64]u8
		s_ok, ok_norm := decode_beam_surface(&tok, []u32{4 + u32('a'), 4 + u32(' ')}, "a ", dec_buf[:])
		testing.expect(t, ok_norm && s_ok == "a ", "normal ASCII decodes")
		for ctrl in ([?]u32{0x00, 0x01, 0x07, 0x09, 0x0A, 0x0D, 0x1B, 0x1F, 0x7F}) {
			_, ok_c := decode_beam_surface(&tok, []u32{4 + u32('a'), 4 + ctrl}, "a", dec_buf[:])
			testing.expect(t, !ok_c, "ASCII control char rejected by decode_beam_surface")
		}
		// UTF-8 C1 control U+0085 (0xC2 0x85) rejected.
		_, ok_c1 := decode_beam_surface(&tok, []u32{4 + u32('a'), 4 + 0xC2, 4 + 0x85}, "a", dec_buf[:])
		testing.expect(t, !ok_c1, "C1 control char rejected by decode_beam_surface")
	}

	// Non-finite self_lm_weight clamps safely to 0.
	set_self_lm_weight(ha, math.nan_f32())
	testing.expect_value(t, (^Engine)(ha).self_lm_weight, f32(0))
	set_self_lm_weight(ha, math.inf_f32(1))
	testing.expect_value(t, (^Engine)(ha).self_lm_weight, f32(0))
	set_self_lm_weight(ha, DEFAULT_SELF_LM_WEIGHT)

	req_gen := model.Generate_Request{
		left           = "ctx",
		reading        = "abc",
		num_beams      = 3,
		max_new_tokens = 6,
	}
	out_p: [model.MAX_BEAMS]model.Generated_Candidate
	out_a: [model.MAX_BEAMS]model.Generated_Candidate
	np, stp := plain_adapter().generate(hp, req_gen, nil, out_p[:], context.allocator)
	na, sta := accelerate_adapter().generate(ha, req_gen, nil, out_a[:], context.allocator)
	defer model.free_generated_candidates(out_p[:np], context.allocator)
	defer model.free_generated_candidates(out_a[:na], context.allocator)
	testing.expect_value(t, stp, model.Status.Done)
	testing.expect_value(t, sta, model.Status.Done)
	testing.expect_value(t, np, na)
	for i in 0 ..< np {
		testing.expect_value(t, out_p[i].surface, out_a[i].surface)
		testing.expect(t, math.abs(out_p[i].log_prob - out_a[i].log_prob) < 1e-4, "plain vs accelerate beam parity")
	}

	// Cancel and expired deadline during generate leave kkc_cache uncorrupted for subsequent score.
	cancel := u32(1)
	out_c: [model.MAX_BEAMS]model.Generated_Candidate
	nc, stc := accelerate_adapter().generate(ha, model.Generate_Request{left = "other", reading = "xyz", num_beams = 3, max_new_tokens = 6}, &cancel, out_c[:], context.allocator)
	defer model.free_generated_candidates(out_c[:nc], context.allocator)
	testing.expect_value(t, stc, model.Status.Cancelled)
	testing.expect_value(t, nc, 0)

	past := time.Tick{_nsec = time.tick_now()._nsec - i64(time.Millisecond)}
	nd, std := accelerate_adapter().generate(ha, model.Generate_Request{left = "other", reading = "xyz", num_beams = 3, max_new_tokens = 6, deadline = past}, nil, out_c[:], context.allocator)
	defer model.free_generated_candidates(out_c[:nd], context.allocator)
	testing.expect_value(t, std, model.Status.Deadline)
	testing.expect_value(t, nd, 0)

	cands := []string{"ab", "bc"}
	s_after: [2]model.Score
	s_fresh: [2]model.Score
	req_sc := model.Request{left = "ctx", reading = "abc", candidates = cands}
	testing.expect_value(t, accelerate_adapter().score(ha, req_sc, nil, s_after[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(hf, req_sc, nil, s_fresh[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expect(t, math.abs(s_after[i].log_prob - s_fresh[i].log_prob) < 1e-5, "score after beam+cancel matches fresh")
	}
}

@(test)
test_gpt2_right_context_self_lm_and_helpers :: proc(t: ^testing.T) {
	// 1. Pure helper tests: choose_right_token_count respects rune alignment, max_seq, ids_cap, and trie budget.
	rune_ends := [4]int{3, 6, 7, 10}
	testing.expect_value(t, choose_right_token_count(rune_ends[:], 10, 20, 128, 256, 4, 20), 10)
	// Tight max_seq (128 - 115 - 8 = 5) drops back to rune boundary 3, never splitting the 2nd 3-byte rune.
	testing.expect_value(t, choose_right_token_count(rune_ends[:], 8, 115, 128, 256, 4, 20), 3)
	// Tight ids_cap (256 - 254 = 2) cannot fit 3-token first rune -> returns 0 cleanly.
	testing.expect_value(t, choose_right_token_count(rune_ends[:], 254, 10, 1024, 256, 4, 20), 0)
	// When cand_trie_nodes >= MAX_SELF_LM_TRIE_NODES, cap is 1 token (0 extra trie nodes).
	single_ends := [3]int{1, 2, 3}
	testing.expect_value(t, choose_right_token_count(single_ends[:], 10, 10, 1024, 256, 16, MAX_SELF_LM_TRIE_NODES), 1)
	testing.expect_value(t, choose_right_token_count(rune_ends[:], 10, 10, 1024, 256, 16, MAX_SELF_LM_TRIE_NODES), 0)
	// Mid trie budget: cand_trie_nodes=480, n_cands=16 -> 1 + 32/16 = 3 tokens.
	testing.expect_value(t, choose_right_token_count(rune_ends[:], 10, 10, 1024, 256, 16, 480), 3)

	// 2. build_candidate_trie with include_leaf = false skips unused leaf nodes (0 nodes for 1-token cands).
	one_tok_cands := [2]Candidate_Tokens{
		{count = 1, ids = {0 = 10}},
		{count = 1, ids = {0 = 20}},
	}
	nodes := make([dynamic]Trie_Node)
	defer delete(nodes)
	d0, ok0 := build_candidate_trie(one_tok_cands[:], &nodes, false)
	testing.expect(t, ok0, "build_candidate_trie include_leaf=false ok")
	testing.expect_value(t, d0, 0)
	testing.expect_value(t, len(nodes), 0)
	d1, ok1 := build_candidate_trie(one_tok_cands[:], &nodes, true)
	testing.expect(t, ok1, "build_candidate_trie include_leaf=true ok")
	testing.expect_value(t, d1, 1)
	testing.expect_value(t, len(nodes), 2)

	// 3. Full synthetic GPT-2 verification of right-context causal Self-LM math and invariants.
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-right-*", context.allocator)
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
	_, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-right", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert_safetensors: %s", emsg)

	hp, ep := plain_adapter().open(valid_dir, context.allocator)
	ha, ea := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ep == .None && ea == .None, "open plain and accelerate")
	defer plain_adapter().close(hp)
	defer accelerate_adapter().close(ha)

	testing.expect(t, plain_adapter().info(hp).supports_right_context, "default supports_right_context == true")
	set_self_lm_right_weight(hp, math.nan_f32())
	testing.expect_value(t, (^Engine)(hp).self_lm_right_weight, f32(0))
	testing.expect(t, !plain_adapter().info(hp).supports_right_context, "supports_right_context false when weight == 0")
	set_self_lm_right_weight(hp, -1.0)
	testing.expect_value(t, (^Engine)(hp).self_lm_right_weight, f32(0))
	set_self_lm_right_weight(hp, DEFAULT_SELF_LM_RIGHT_WEIGHT)
	testing.expect(t, plain_adapter().info(hp).supports_right_context, "restored supports_right_context == true")

	cands := []string{"a", "bc", "def"}
	req_no_r := model.Request{left = "xy", right = "", reading = "pq", candidates = cands}
	req_punct := model.Request{left = "xy", right = "。次の文", reading = "pq", candidates = cands}
	req_nl := model.Request{left = "xy", right = "\nnext", reading = "pq", candidates = cands}
	req_1r := model.Request{left = "xy", right = "z", reading = "pq", candidates = cands}
	req_mr := model.Request{left = "xy", right = "z123", reading = "pq", candidates = cands}

	s_no_r: [3]model.Score
	s_punct: [3]model.Score
	s_nl: [3]model.Score
	s_1r_p: [3]model.Score
	s_1r_a: [3]model.Score
	s_mr_p: [3]model.Score
	s_mr_a: [3]model.Score

	testing.expect_value(t, plain_adapter().score(hp, req_no_r, nil, s_no_r[:]), model.Status.Done)
	testing.expect_value(t, plain_adapter().score(hp, req_punct, nil, s_punct[:]), model.Status.Done)
	testing.expect_value(t, plain_adapter().score(hp, req_nl, nil, s_nl[:]), model.Status.Done)
	testing.expect_value(t, plain_adapter().score(hp, req_1r, nil, s_1r_p[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(ha, req_1r, nil, s_1r_a[:]), model.Status.Done)
	testing.expect_value(t, plain_adapter().score(hp, req_mr, nil, s_mr_p[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(ha, req_mr, nil, s_mr_a[:]), model.Status.Done)

	for i in 0 ..< len(cands) {
		testing.expect(t, math.abs(s_no_r[i].log_prob - s_punct[i].log_prob) < 1e-6, "punctuation-only right matches empty right")
		testing.expect(t, math.abs(s_no_r[i].log_prob - s_nl[i].log_prob) < 1e-6, "newline right matches empty right")
		testing.expect(t, math.abs(s_1r_p[i].log_prob - s_1r_a[i].log_prob) < 1e-4, "1-token right plain vs accel parity")
		testing.expect(t, math.abs(s_mr_p[i].log_prob - s_mr_a[i].log_prob) < 1e-4, "multi-token right plain vs accel parity")
		testing.expect(t, s_mr_p[i].log_prob < s_1r_p[i].log_prob && s_1r_p[i].log_prob < s_no_r[i].log_prob, "more right tokens add strictly negative log-prob")
		testing.expect_value(t, s_mr_p[i].diverge_at, s_no_r[i].diverge_at)
	}

	// Exact Bayes identity: with self_lm_weight=0, diff between req_mr and req_no_r equals direct
	// autoregressive sum log P_LM(right | <s> [EE02] left + cand) via forward_raw_tokens.
	set_self_lm_weight(hp, 0.0)
	set_self_lm_right_weight(hp, 1.0)
	s_rw_only: [3]model.Score
	s_kkc_only: [3]model.Score
	testing.expect_value(t, plain_adapter().score(hp, req_mr, nil, s_rw_only[:]), model.Status.Done)
	testing.expect_value(t, plain_adapter().score(hp, req_no_r, nil, s_kkc_only[:]), model.Status.Done)

	eng_p := (^Engine)(hp)
	logits_buf := make([]f32, int(cfg.vocab_size))
	defer delete(logits_buf)
	for ci in 0 ..< len(cands) {
		// Compare delta from lw=0.5/rw=1.0 vs delta from lw=0.0/rw=1.0.
		d_full := s_mr_p[ci].log_prob - s_no_r[ci].log_prob
		d_only := s_rw_only[ci].log_prob - s_kkc_only[ci].log_prob
		testing.expectf(t, math.abs(d_full - d_only) < 1e-4, "cand %d right delta invariant: %f vs %f", ci, d_full, d_only)

		// Direct token-by-token reference via forward_raw_tokens on <s> [EE02] left + cand + right.
		lm_prompt: [MAX_LM_PROMPT]u32
		n_lm, ok_p := build_self_lm_prompt(&eng_p.w.tok, req_mr.left, 3, 3, eng_p.lm_cache.cap, int(cfg.max_seq), lm_prompt[:])
		testing.expect(t, ok_p, "build_self_lm_prompt")
		c_ids: [32]u32
		c_offs: [32]i32
		n_c, ok_c := encode_candidate(&eng_p.w.tok, cands[ci], c_ids[:], c_offs[:])
		testing.expect(t, ok_c, "encode_candidate")
		r_ids: [32]u32
		r_ends: [model.LINE_MAX_CONTEXT_RUNES]int
		n_r, _, ok_r := encode_right_context(&eng_p.w.tok, req_mr.right, r_ids[:], r_ends[:])
		testing.expect(t, ok_r && n_r > 0, "encode_right_context")

		seq := make([dynamic]u32)
		defer delete(seq)
		for t_id in lm_prompt[:n_lm] { append(&seq, t_id) }
		for t_id in c_ids[:n_c] { append(&seq, t_id) }

		ref_right_lp := f32(0)
		for rt in r_ids[:n_r] {
			testing.expect(t, forward_raw_tokens(eng_p, seq[:], false, logits_buf), "forward_raw_tokens")
			_, lse := logits_summary(logits_buf)
			ref_right_lp += min(f32(0), logits_buf[rt] - lse)
			append(&seq, rt)
		}
		testing.expectf(t, math.abs(d_only - ref_right_lp) < 1e-4, "cand %d trie=%f ref=%f", ci, d_only, ref_right_lp)
	}
}

@(private = "file")
write_synthetic_q8_safetensors :: proc(path: string, cfg: Model_Config, allocator := context.allocator) -> bool {
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)
	if C % Q8_GROUP_SIZE != 0 || I % Q8_GROUP_SIZE != 0 {
		return false
	}

	Entry :: struct {
		name:  string,
		dtype: string, // "BF16" or "U32"
		bytes: u64,
		kind:  int, // 0: bf16 pattern, 1: bf16 ones, 2: bf16 zeros, 3: u32 q8 bytes, 4: bf16 scales, 5: bf16 biases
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
		n_groups := rows * (cols / Q8_GROUP_SIZE)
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
			for i in 0 ..< int(e.bytes / 2) { put_bf16(slice, i, 0.0) }
		case 3:
			for i in 0 ..< int(e.bytes) {
				slice[i] = u8((i * 29 + idx * 17 + 7) & 0xFF)
			}
		case 4:
			for i in 0 ..< int(e.bytes / 2) {
				put_bf16(slice, i, 0.001 + f32((i + idx) % 7) * 0.0002)
			}
		case 5:
			for i in 0 ..< int(e.bytes / 2) {
				put_bf16(slice, i, -0.15 - f32((i + idx) % 5) * 0.02)
			}
		case:
			for i in 0 ..< int(e.bytes / 2) {
				v := f32(int((i * 13 + idx * 19) % 23) - 11) * 0.025
				put_bf16(slice, i, v)
			}
		}
		off += e.bytes
	}
	return os.write_entire_file(path, buf) == nil
}

@(test)
test_gpt2_q8_g64_convert_config_conformance_and_parity :: proc(t: ^testing.T) {
	// 1. Verify parse_config_json on valid 24L/1024C/16H config and malformed inputs.
	cfg_json := `{"vocab_size":6000,"n_embd":1024,"n_inner":null,"n_layer":24,"n_head":16,"n_positions":1024,"layer_norm_epsilon":1e-5}`
	parsed, ok_cfg := parse_config_json(transmute([]u8)cfg_json)
	testing.expect(t, ok_cfg, "parse valid 310M config.json")
	testing.expect_value(t, parsed.num_layers, u32(24))
	testing.expect_value(t, parsed.hidden_size, u32(1024))
	testing.expect_value(t, parsed.intermediate_size, u32(4096))
	testing.expect_value(t, parsed.num_heads, u32(16))
	testing.expect_value(t, parsed.head_dim, u32(64))

	bad_cfg := `{"vocab_size":6000,"n_embd":1024,"n_layer":0,"n_head":16}`
	_, ok_bad := parse_config_json(transmute([]u8)bad_cfg)
	testing.expect(t, !ok_bad, "reject zero-layer config.json")

	// 2. Convert synthetic Q8_G64 model and test conformance + Plain vs Accelerate parity.
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-q8-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	valid_dir, _ := filepath.join({tmp_dir, "valid"})
	missing_dir, _ := filepath.join({tmp_dir, "missing"})
	trunc_dir, _ := filepath.join({tmp_dir, "trunc"})
	wrong_dir, _ := filepath.join({tmp_dir, "wrong"})
	bad_dtype_dir, _ := filepath.join({tmp_dir, "bad_dtype"})
	sf_path, _ := filepath.join({tmp_dir, "model-8bit.safetensors"})
	out_path, _ := filepath.join({valid_dir, "konbu.weights"})
	defer {
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
		delete(bad_dtype_dir)
		delete(sf_path)
		delete(out_path)
	}
	_ = os.make_directory(valid_dir)
	_ = os.make_directory(trunc_dir)
	_ = os.make_directory(wrong_dir)
	_ = os.make_directory(bad_dtype_dir)

	cfg := Model_Config{
		vocab_size        = 260,
		hidden_size       = 64,
		intermediate_size = 128,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 32,
		max_seq           = 128,
		norm_eps          = 1e-5,
	}
	testing.expect(t, write_synthetic_q8_safetensors(sf_path, cfg), "write synthetic q8 safetensors")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)

	sha: [32]u8
	stats, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-gpt2-q8", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert q8 safetensors: %s", emsg)
	testing.expect_value(t, stats.total_tensors, 28)

	// Build truncated, wrong-adapter, and bad-dtype fixtures.
	raw, rerr := os.read_entire_file_from_path(out_path, context.allocator)
	testing.expect(t, rerr == nil, "read converted q8 weights")
	defer delete(raw)

	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"})
	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"})
	bad_w, _ := filepath.join({bad_dtype_dir, "konbu.weights"})
	defer {
		delete(trunc_w)
		delete(wrong_w)
		delete(bad_w)
	}
	_ = os.write_entire_file(trunc_w, raw[:int(PAGE_SIZE) + 128])

	wrong_buf := make([]u8, len(raw))
	defer delete(wrong_buf)
	copy(wrong_buf, raw)
	(^Weights_Header)(raw_data(wrong_buf)).adapter_name = {}
	copy((^Weights_Header)(raw_data(wrong_buf)).adapter_name[:], "other")
	_ = os.write_entire_file(wrong_w, wrong_buf)

	bad_buf := make([]u8, len(raw))
	defer delete(bad_buf)
	copy(bad_buf, raw)
	bhdr := (^Weights_Header)(raw_data(bad_buf))
	bhdr.tensors[6].dtype = Storage_Dtype(99)
	_ = os.write_entire_file(bad_w, bad_buf)

	_, err_bad := plain_adapter().open(bad_dtype_dir, context.allocator)
	testing.expect_value(t, err_bad, model.Error.Bad_Format)

	ccfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}
	ok_p, msg_p := model.run_conformance(plain_adapter(), ccfg)
	defer delete(msg_p)
	testing.expectf(t, ok_p, "q8 plain conformance: %s", msg_p)
	ok_a, msg_a := model.run_conformance(accelerate_adapter(), ccfg)
	defer delete(msg_a)
	testing.expectf(t, ok_a, "q8 accelerate conformance: %s", msg_a)

	hp, ep := plain_adapter().open(valid_dir, context.allocator)
	ha, ea := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ep == .None && ea == .None, "open q8 plain and accelerate")
	defer plain_adapter().close(hp)
	defer accelerate_adapter().close(ha)

	cands := []string{"a", "bc", "def", "ghij"}
	req := model.Request{left = "xy", right = "z12", reading = "pq", candidates = cands}
	sp: [4]model.Score
	sa: [4]model.Score
	testing.expect_value(t, plain_adapter().score(hp, req, nil, sp[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(ha, req, nil, sa[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expectf(t, math.abs(sp[i].log_prob - sa[i].log_prob) < 1e-4, "q8 cand %d plain=%f accel=%f", i, sp[i].log_prob, sa[i].log_prob)
	}

	// 3. Verify quantize_q8 = true on float safetensors matches F16 closely and satisfies Plain == Accelerate.
	sf_f32_path, _ := filepath.join({tmp_dir, "model_f32.safetensors"})
	f16_dir, _ := filepath.join({tmp_dir, "f16_out"})
	q8q_dir, _ := filepath.join({tmp_dir, "q8q_out"})
	f16_w, _ := filepath.join({f16_dir, "konbu.weights"})
	q8q_w, _ := filepath.join({q8q_dir, "konbu.weights"})
	defer {
		delete(sf_f32_path)
		delete(f16_dir)
		delete(q8q_dir)
		delete(f16_w)
		delete(q8q_w)
	}
	_ = os.make_directory(f16_dir)
	_ = os.make_directory(q8q_dir)
	testing.expect(t, write_synthetic_safetensors(sf_f32_path, cfg), "write synthetic f32 safetensors")

	_, e1, ok1 := convert_safetensors(sf_f32_path, tok_blob, cfg, "tiny-f16", sha, f16_w, context.allocator, quantize_q8 = false)
	defer delete(e1)
	testing.expectf(t, ok1, "convert f16: %s", e1)

	qstats, e2, ok2 := convert_safetensors(sf_f32_path, tok_blob, cfg, "tiny-q8q", sha, q8q_w, context.allocator, quantize_q8 = true)
	defer delete(e2)
	testing.expectf(t, ok2, "convert quantize_q8: %s", e2)
	testing.expect(t, qstats.file_bytes > 0, "q8q file_bytes > 0")

	hf16, ef16 := plain_adapter().open(f16_dir, context.allocator)
	hq8p, eq8p := plain_adapter().open(q8q_dir, context.allocator)
	hq8a, eq8a := accelerate_adapter().open(q8q_dir, context.allocator)
	testing.expect(t, ef16 == .None && eq8p == .None && eq8a == .None, "open f16 and quantized q8")
	defer plain_adapter().close(hf16)
	defer plain_adapter().close(hq8p)
	defer accelerate_adapter().close(hq8a)

	sf16: [4]model.Score
	sq8p: [4]model.Score
	sq8a: [4]model.Score
	testing.expect_value(t, plain_adapter().score(hf16, req, nil, sf16[:]), model.Status.Done)
	testing.expect_value(t, plain_adapter().score(hq8p, req, nil, sq8p[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(hq8a, req, nil, sq8a[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		testing.expect(t, sq8p[i].has_kkc_log_prob && sq8a[i].has_kkc_log_prob, "kkc_log_prob populated")
		testing.expectf(t, sq8p[i].kkc_log_prob <= 0 && sq8p[i].log_prob <= sq8p[i].kkc_log_prob + 1e-5, "self-lm only adds <= 0 to kkc_log_prob")
		testing.expectf(t, math.abs(sq8p[i].kkc_log_prob - sq8a[i].kkc_log_prob) < 1e-4, "q8q kkc_log_prob cand %d plain=%f accel=%f", i, sq8p[i].kkc_log_prob, sq8a[i].kkc_log_prob)
		testing.expectf(t, math.abs(sq8p[i].log_prob - sq8a[i].log_prob) < 1e-4, "q8q cand %d plain=%f accel=%f", i, sq8p[i].log_prob, sq8a[i].log_prob)
		tol := f32(0.01) * math.abs(sf16[i].log_prob) + 0.05
		testing.expectf(t, math.abs(sq8p[i].log_prob - sf16[i].log_prob) < tol, "q8q vs f16 cand %d q8=%f f16=%f", i, sq8p[i].log_prob, sf16[i].log_prob)
	}
}

@(test)
test_select_and_apply_self_lm_pruning :: proc(t: ^testing.T) {
	mk :: proc(kkc: f32, div: i32 = 0, has := true) -> model.Score {
		return model.Score{
			log_prob         = kkc,
			kkc_log_prob     = kkc,
			diverge_at       = div,
			has_kkc_log_prob = has,
		}
	}

	// 1. Small batches (<= SELF_LM_PRUNE_MIN_CANDS = 4) never prune.
	{
		sc := [4]model.Score{mk(-0.05, -1), mk(-10.0), mk(-20.0), mk(-30.0)}
		idx: [4]int
		n, skip := select_self_lm_candidates(sc[:], false, idx[:])
		testing.expect_value(t, n, 4)
		testing.expect(t, !skip, "small batch never skips")
	}

	// 2. Lexical right context keeps all candidates even with large KKC gaps.
	{
		sc := [6]model.Score{mk(-0.05, -1), mk(-12.0), mk(-15.0), mk(-18.0), mk(-20.0), mk(-25.0)}
		idx: [6]int
		n, skip := select_self_lm_candidates(sc[:], true, idx[:])
		testing.expect_value(t, n, 6)
		testing.expect(t, !skip, "right context never skips")
	}

	// 3. Invalid inputs (missing has_kkc_log_prob, NaN, positive, negative margin) fall back to keeping all.
	{
		sc_missing := [5]model.Score{mk(-0.1, -1), mk(-12.0, 0, false), mk(-15.0), mk(-18.0), mk(-20.0)}
		sc_nan := [5]model.Score{mk(-0.1, -1), mk(math.nan_f32()), mk(-15.0), mk(-18.0), mk(-20.0)}
		sc_pos := [5]model.Score{mk(0.1, -1), mk(-12.0), mk(-15.0), mk(-18.0), mk(-20.0)}
		idx: [5]int
		n1, s1 := select_self_lm_candidates(sc_missing[:], false, idx[:])
		n2, s2 := select_self_lm_candidates(sc_nan[:], false, idx[:])
		n3, s3 := select_self_lm_candidates(sc_pos[:], false, idx[:])
		testing.expect(t, n1 == 5 && !s1 && n2 == 5 && !s2 && n3 == 5 && !s3, "invalid kkc falls back to all")
		sc_ok := [5]model.Score{mk(-0.1, -1), mk(-12.0), mk(-15.0), mk(-18.0), mk(-20.0)}
		n4, s4 := select_self_lm_candidates(sc_ok[:], false, idx[:], -1.0)
		testing.expect(t, n4 == 5 && !s4, "negative margin falls back to all")
	}

	// 4. Normal pruning + apply_self_lm_scores + permutation invariance.
	{
		sc := [6]model.Score{mk(-9.5), mk(-1.0, -1), mk(-4.5), mk(-15.0), mk(-7.9), mk(-8.1)}
		idx: [6]int
		n, skip := select_self_lm_candidates(sc[:], false, idx[:], 7.0)
		// max_kkc = -1.0, cutoff = -8.0 -> keeps indices 1 (-1.0), 2 (-4.5), 4 (-7.9); prunes 0 (-9.5), 3 (-15.0), 5 (-8.1).
		testing.expect_value(t, n, 3)
		testing.expect(t, !skip, "multi-survivor runs self-lm")
		testing.expect_value(t, idx[0], 1)
		testing.expect_value(t, idx[1], 2)
		testing.expect_value(t, idx[2], 4)

		lm := [3]model.Score{
			{log_prob = -2.0}, // for orig 1
			{log_prob = -5.0}, // for orig 2 (worst_kept_lm = -5.0)
			{log_prob = -3.0}, // for orig 4
		}
		testing.expect(t, apply_self_lm_scores(sc[:], idx[:n], lm[:]), "apply_self_lm_scores ok")
		testing.expectf(t, math.abs(sc[1].log_prob - (-3.0)) < 1e-6, "kept 1")
		testing.expectf(t, math.abs(sc[2].log_prob - (-9.5)) < 1e-6, "kept 2")
		testing.expectf(t, math.abs(sc[4].log_prob - (-10.9)) < 1e-6, "kept 4")
		// Pruned candidates get kkc + worst_kept_lm (-5.0), strictly below leader (-3.0) by > 7.0.
		testing.expectf(t, math.abs(sc[0].log_prob - (-14.5)) < 1e-6, "pruned 0")
		testing.expectf(t, math.abs(sc[3].log_prob - (-20.0)) < 1e-6, "pruned 3")
		testing.expectf(t, math.abs(sc[5].log_prob - (-13.1)) < 1e-6, "pruned 5")
		for pi in ([3]int{0, 3, 5}) {
			testing.expect(t, sc[pi].log_prob < sc[1].log_prob - 7.0, "pruned strictly below leader by > margin")
		}

		// Permuted order yields identical scores at corresponding original indices.
		perm := [6]int{5, 3, 4, 0, 2, 1}
		sc_p: [6]model.Score
		orig_sc := [6]model.Score{mk(-9.5), mk(-1.0, -1), mk(-4.5), mk(-15.0), mk(-7.9), mk(-8.1)}
		for i in 0 ..< 6 { sc_p[i] = orig_sc[perm[i]] }
		idx_p: [6]int
		np, skipp := select_self_lm_candidates(sc_p[:], false, idx_p[:], 7.0)
		testing.expect_value(t, np, 3)
		testing.expect(t, !skipp, "permuted multi-survivor")
		lm_by_orig := [6]f32{0, -2.0, -5.0, 0, -3.0, 0}
		lm_p: [3]model.Score
		for k in 0 ..< np {
			lm_p[k] = model.Score{log_prob = lm_by_orig[perm[idx_p[k]]]}
		}
		testing.expect(t, apply_self_lm_scores(sc_p[:], idx_p[:np], lm_p[:]), "apply permuted ok")
		for i in 0 ..< 6 {
			testing.expectf(t, math.abs(sc_p[i].log_prob - sc[perm[i]].log_prob) < 1e-6, "perm invariance at %d", i)
		}
	}

	// 5. Single-survivor skip requires explicit allow_skip = true AND exact greedy argmax
	//    (diverge_at < 0) AND kkc >= SELF_LM_SKIP_MIN_KKC_LP. Default allow_skip = false never skips.
	{
		sc_skip := [5]model.Score{mk(-10.0), mk(-0.08, -1), mk(-9.0), mk(-12.0), mk(-15.0)}
		idx: [5]int
		n_def, skip_def := select_self_lm_candidates(sc_skip[:], false, idx[:], 7.0)
		testing.expect_value(t, n_def, 1)
		testing.expect_value(t, idx[0], 1)
		testing.expect(t, !skip_def, "default allow_skip=false never skips Self-LM (preserves cross-call scale)")

		n, skip := select_self_lm_candidates(sc_skip[:], false, idx[:], 7.0, allow_skip = true)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, idx[0], 1)
		testing.expect(t, skip, "opt-in exact high-prob lone survivor skips Self-LM")

		sc_div := [5]model.Score{mk(-10.0), mk(-0.08, 2), mk(-9.0), mk(-12.0), mk(-15.0)}
		n_d, skip_d := select_self_lm_candidates(sc_div[:], false, idx[:], 7.0, allow_skip = true)
		testing.expect_value(t, n_d, 1)
		testing.expect(t, !skip_d, "diverging lone survivor must NOT skip Self-LM (R2/beam may run)")

		sc_low := [5]model.Score{mk(-10.0), mk(-0.50, -1), mk(-9.0), mk(-12.0), mk(-15.0)}
		n_l, skip_l := select_self_lm_candidates(sc_low[:], false, idx[:], 7.0, allow_skip = true)
		testing.expect_value(t, n_l, 1)
		testing.expect(t, !skip_l, "low-mass lone survivor must NOT skip Self-LM (beam may run)")
	}
}


@(test)
test_gpt2_inspect_weights_and_damaged_files :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-inspect-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	// Build a valid Q8_G64 model (hidden_size=64 so cols % 64 == 0).
	cfg := Model_Config{
		vocab_size        = 260,
		hidden_size       = 64,
		intermediate_size = 128,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 32,
		max_seq           = 128,
		norm_eps          = 1e-5,
	}
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"}, context.allocator)
	f16_dir, _ := filepath.join({tmp_dir, "valid_f16"}, context.allocator)
	q8_dir, _ := filepath.join({tmp_dir, "valid_q8"}, context.allocator)
	miss_dir, _ := filepath.join({tmp_dir, "missing"}, context.allocator)
	bad_dir, _ := filepath.join({tmp_dir, "damaged"}, context.allocator)
	defer {
		delete(sf_path); delete(f16_dir); delete(q8_dir); delete(miss_dir); delete(bad_dir)
	}
	testing.expect(t, os.make_directory(f16_dir) == nil, "mkdir f16")
	testing.expect(t, os.make_directory(q8_dir) == nil, "mkdir q8")
	testing.expect(t, os.make_directory(bad_dir) == nil, "mkdir bad")
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic sf")

	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "tok blob")
	defer delete(tok_blob)

	f16_w, _ := filepath.join({f16_dir, "konbu.weights"}, context.allocator)
	q8_w, _ := filepath.join({q8_dir, "konbu.weights"}, context.allocator)
	bad_w, _ := filepath.join({bad_dir, "konbu.weights"}, context.allocator)
	defer { delete(f16_w); delete(q8_w); delete(bad_w) }

	sha: [32]u8
	_, m1, ok1 := convert_safetensors(sf_path, tok_blob, cfg, "tiny-f16", sha, f16_w, quantize_q8 = false)
	defer delete(m1)
	testing.expectf(t, ok1, "convert f16: %s", m1)
	_, m2, ok2 := convert_safetensors(sf_path, tok_blob, cfg, "tiny-q8", sha, q8_w, quantize_q8 = true)
	defer delete(m2)
	testing.expectf(t, ok2, "convert q8: %s", m2)

	testing.expect_value(t, inspect_weights(f16_dir), model.Error.None)
	testing.expect_value(t, inspect_weights(q8_dir), model.Error.None)
	testing.expect_value(t, inspect_weights(miss_dir), model.Error.Not_Found)

	raw_q8, rerr := os.read_entire_file_from_path(q8_w, context.allocator)
	testing.expect(t, rerr == nil && len(raw_q8) >= int(PAGE_SIZE), "read q8 weights")
	defer delete(raw_q8)

	// 1. Truncated below header page.
	testing.expect(t, os.write_entire_file(bad_w, raw_q8[:128]) == nil, "write trunc")
	testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
	_, oe := open_weights(bad_dir)
	testing.expect_value(t, oe, model.Error.Bad_Format)

	// 2. Wrong magic.
	corrupt := make([]u8, len(raw_q8))
	defer delete(corrupt)
	copy(corrupt, raw_q8)
	corrupt[0] = 'X'
	testing.expect(t, os.write_entire_file(bad_w, corrupt) == nil, "write bad magic")
	testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
	_, oe = open_weights(bad_dir)
	testing.expect_value(t, oe, model.Error.Bad_Format)

	// 3. Wrong adapter name.
	copy(corrupt, raw_q8)
	for i in 16 ..< 48 { corrupt[i] = 0 }
	copy(corrupt[16:48], "wrong-adapter")
	testing.expect(t, os.write_entire_file(bad_w, corrupt) == nil, "write wrong adapter")
	testing.expect_value(t, inspect_weights(bad_dir), model.Error.Wrong_Model)
	_, oe = open_weights(bad_dir)
	testing.expect_value(t, oe, model.Error.Wrong_Model)

	// 4. Corrupted Q8 tensor offset (unaligned / out of bounds).
	copy(corrupt, raw_q8)
	hdr := (^Weights_Header)(raw_data(corrupt))
	hdr.tensors[6].f16_offset = 3 // unaligned for Q8_G64
	testing.expect(t, os.write_entire_file(bad_w, corrupt) == nil, "write bad tensor off")
	testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
	_, oe = open_weights(bad_dir)
	testing.expect_value(t, oe, model.Error.Bad_Format)

	// 5. Corrupted tokenizer bytes.
	copy(corrupt, raw_q8)
	hdr2 := (^Weights_Header)(raw_data(corrupt))
	tok_off := int(hdr2.sections[SECTION_TOKENIZER].offset)
	corrupt[tok_off] = 0xFF
	corrupt[tok_off + 1] = 0xFF
	testing.expect(t, os.write_entire_file(bad_w, corrupt) == nil, "write bad tok")
	testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
	_, oe = open_weights(bad_dir)
	testing.expect_value(t, oe, model.Error.Bad_Format)

	// 6. Wrapped 32-bit num_heads * head_dim == hidden_size (0x80000002 * 32 wraps u32 to 64).
	copy(corrupt, raw_q8)
	hdr3 := (^Weights_Header)(raw_data(corrupt))
	hdr3.config.hidden_size = 64
	hdr3.config.head_dim = 32
	hdr3.config.num_heads = 0x80000002
	testing.expect(t, !validate_config(hdr3.config), "validate_config rejects u32-wrapped num_heads*head_dim")
	testing.expect(t, os.write_entire_file(bad_w, corrupt) == nil, "write wrapped num_heads")
	testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
	_, oe = open_weights(bad_dir)
	testing.expect_value(t, oe, model.Error.Bad_Format)

	// 7. Overflowing u64 matrix dimensions in header (3*C*C wraps u64 even when validate_config passes)
	//    and direct checked-overflow guards in matrix_fits / slice_matrix_checked.
	{
		copy(corrupt, raw_q8)
		hdr4 := (^Weights_Header)(raw_data(corrupt))
		huge_c := u32(0x93CD3A40) // divisible by 64; 3 * u64(huge_c) * u64(huge_c) wraps u64
		hdr4.config.hidden_size = huge_c
		hdr4.config.head_dim = 64
		hdr4.config.num_heads = huge_c / 64
		testing.expect(t, validate_config(hdr4.config), "huge_c config passes validate_config")
		wrapped_numel := (3 * u64(huge_c)) * u64(huge_c)
		hdr4.tensors[0] = Tensor_Desc{
			layer      = 0,
			kind       = .Attn_C_Attn_Weight,
			dtype      = .Q8_G64,
			numel      = wrapped_numel,
			f16_offset = 0,
		}
		testing.expect(t, os.write_entire_file(bad_w, corrupt) == nil, "write overflowing matrix dims")
		testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
		_, oe = open_weights(bad_dir)
		testing.expect_value(t, oe, model.Error.Bad_Format)

		// Direct checks on mul_u64_checked, align_up_checked, matrix_fits, and slice_matrix_checked.
		_, m_ok := mul_u64_checked(3 * u64(huge_c), u64(huge_c))
		testing.expect(t, !m_ok, "mul_u64_checked detects 3*C*C overflow")
		_, m2_ok := mul_u64_checked(max(u64) / 2 + 1, 2)
		testing.expect(t, !m2_ok, "mul_u64_checked detects n_groups*2 overflow")
		_, a_ok := align_up_checked(max(u64) - 10, 64)
		testing.expect(t, !a_ok, "align_up_checked detects align wrap")

		dummy_mem: [256]u8
		dummy_reg := Mapped_Region{ptr = raw_data(dummy_mem[:]), len = len(dummy_mem)}
		td_wrap := Tensor_Desc{dtype = .Q8_G64, numel = wrapped_numel, f16_offset = 0}
		testing.expect(t, !matrix_fits(u64(len(dummy_mem)), td_wrap, 3 * u64(huge_c), u64(huge_c)), "matrix_fits rejects rows*cols overflow")
		_, sm_ok := slice_matrix_checked(dummy_reg, td_wrap, 3 * u64(huge_c), u64(huge_c))
		testing.expect(t, !sm_ok, "slice_matrix_checked rejects rows*cols overflow")

		// Non-overflowing rows*cols near max(u64) that would wrap align_up(..., 64).
		td_align := Tensor_Desc{dtype = .Q8_G64, numel = max(u64) - 63, f16_offset = 0}
		testing.expect(t, !matrix_fits(max(u64), td_align, 1, max(u64) - 63), "matrix_fits rejects overflowing Q8 layout")
		_, sm_ok2 := slice_matrix_checked(dummy_reg, td_align, 1, max(u64) - 63)
		testing.expect(t, !sm_ok2, "slice_matrix_checked rejects overflowing Q8 layout")
	}

	// 8. Malformed safetensors header length >= max(u64) - 7 must not wrap 8 + hdr_len or panic.
	{
		bad_sf, _ := filepath.join({tmp_dir, "bad_hdrlen.safetensors"}, context.allocator)
		defer delete(bad_sf)
		bad_hdr: [16]u8
		huge_len := max(u64)
		mem.copy(raw_data(bad_hdr[:]), &huge_len, 8)
		testing.expect(t, os.write_entire_file(bad_sf, bad_hdr[:]) == nil, "write bad hdr_len sf")
		_, conv_err, conv_ok := convert_safetensors(bad_sf, tok_blob, cfg, "bad-sf", sha, bad_w)
		defer delete(conv_err)
		testing.expect(t, !conv_ok, "convert_safetensors rejects wrapping hdr_len cleanly")
	}
}

@(test)
test_gpt2_fits_and_failed_allocation :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-oom-*", context.allocator)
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
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "tok blob")
	defer delete(tok_blob)
	sha: [32]u8
	_, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-oom", sha, w_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	Fail_Alloc_State :: struct {
		backing:       runtime.Allocator,
		fail_after:    int,
		alloc_count:   int,
		force_fail:    bool,
	}
	fail_alloc_proc :: proc(
		allocator_data: rawptr,
		mode: runtime.Allocator_Mode,
		size, alignment: int,
		old_memory: rawptr,
		old_size: int,
		location := #caller_location,
	) -> ([]byte, runtime.Allocator_Error) {
		st := (^Fail_Alloc_State)(allocator_data)
		if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
			if st.force_fail || (st.fail_after >= 0 && st.alloc_count >= st.fail_after) {
				return nil, .Out_Of_Memory
			}
			st.alloc_count += 1
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}

	// 1. Inject allocation failure at every step of open_with_backend until convergence:
	//    covers all open allocations including trie_nodes, anc_offsets, and ancestors, with zero leaks.
	for backend in ([2]Backend{.Accelerate, .Plain}) {
		reached_ok := false
		ok_step := -1
		for k in 0 ..< 256 {
			st := Fail_Alloc_State{backing = context.allocator, fail_after = k}
			fa := runtime.Allocator{procedure = fail_alloc_proc, data = &st}
			h, err := open_with_backend(w_dir, backend, fa)
			if err == .None {
				reached_ok = true
				ok_step = k
				accelerate_adapter().close(h)
				break
			}
			testing.expect(t, h == nil, "failed open returns nil handle")
			testing.expect_value(t, err, model.Error.Memory)
		}
		testing.expectf(t, reached_ok, "open_with_backend(%v) must converge to .None", backend)
		testing.expectf(t, ok_step >= 20, "open_with_backend(%v) expected >= 20 alloc steps, got %d", backend, ok_step)
	}

	// 2. Inject allocation failure during runtime scratch growth and build_candidate_trie growth:
	//    must return .Failed with no stale cache and recover cleanly.
	st := Fail_Alloc_State{backing = context.allocator, fail_after = -1}
	fa := runtime.Allocator{procedure = fail_alloc_proc, data = &st}
	adp := accelerate_adapter()
	h, err := adp.open(w_dir, fa)
	testing.expect_value(t, err, model.Error.None)
	defer adp.close(h)

	eng := (^Engine)(h)

	// Verify fits() does not mutate cache and rejects oversized reading.
	req_ok := model.Request{left = "ab", reading = "cd", candidates = []string{"ef", "gh"}}
	huge := strings.repeat("a", 300)
	defer delete(huge)
	req_huge := model.Request{reading = huge, candidates = []string{"a"}}
	testing.expect(t, adp.fits(h, req_ok), "fits valid")
	testing.expect(t, !adp.fits(h, req_huge), "rejects huge reading")
	testing.expect_value(t, eng.kkc_cache.len, 0)
	testing.expect(t, !eng.kkc_cache.last_logits_valid, "fits leaves cache untouched")

	// Prime cache with a valid request.
	out_ref: [2]model.Score
	testing.expect_value(t, adp.score(h, req_ok, nil, out_ref[:]), model.Status.Done)
	testing.expect(t, eng.kkc_cache.len > 0 && eng.kkc_cache.last_logits_valid, "cache primed")
	saved_kkc_len := eng.kkc_cache.len
	saved_lm_len := eng.lm_cache.len

	// 2a. Inject OOM during build_candidate_trie growth (> 256 initial node capacity).
	{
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
		out_trie_oom: [16]model.Score
		req_big_trie := model.Request{left = "xy", reading = "zw", candidates = big_cands[:]}
		testing.expect_value(t, adp.score(h, req_big_trie, nil, out_trie_oom[:]), model.Status.Failed)
		st.force_fail = false

		testing.expect_value(t, len(eng.trie_nodes), 0)
		testing.expect_value(t, eng.kkc_cache.len, saved_kkc_len)
		testing.expect(t, eng.kkc_cache.last_logits_valid, "trie growth OOM leaves kkc_cache intact")
		testing.expect_value(t, eng.lm_cache.len, saved_lm_len)

		// Direct build_candidate_trie OOM check with zero-capacity dynamic array.
		st_dir := Fail_Alloc_State{backing = context.allocator, force_fail = true}
		fa_dir := runtime.Allocator{procedure = fail_alloc_proc, data = &st_dir}
		oom_nodes := make([dynamic]Trie_Node, 0, 0, fa_dir)
		defer delete(oom_nodes)
		one_c := [1]Candidate_Tokens{{count = 2, ids = {0 = 10, 1 = 11}}}
		_, ok_dir := build_candidate_trie(one_c[:], &oom_nodes, true)
		testing.expect(t, !ok_dir, "build_candidate_trie returns ok=false on append OOM")
		testing.expect_value(t, len(oom_nodes), 0)
	}

	// 2b. Shrink batch_cap to 0 via forced scratch grow failure on a different prompt.
	eng.batch_cap = 0
	st.force_fail = true
	out_fail: [2]model.Score
	req_other := model.Request{left = "xy", reading = "zw", candidates = []string{"mn", "op"}}
	testing.expect_value(t, adp.score(h, req_other, nil, out_fail[:]), model.Status.Failed)
	st.force_fail = false

	// Subsequent call recovers cleanly and matches original reference scores.
	out_rec: [2]model.Score
	testing.expect_value(t, adp.score(h, req_ok, nil, out_rec[:]), model.Status.Done)
	for i in 0 ..< 2 {
		testing.expectf(t, math.abs(out_rec[i].log_prob - out_ref[i].log_prob) < 1e-5, "recovered score[%d] matches ref", i)
	}
}

// LM3: deadline or cancellation triggered during the last CPU layer
// must return .Deadline / .Cancelled (never .Done) and leave the handle usable and consistent.
@(test)
test_gpt2_lm3_cpu_last_layer_deadline_and_cancel :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-lm3-*", context.allocator)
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
	_, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-lm3", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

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

	// 1. Deadline expires during the last transformer layer -> must return .Deadline.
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

	// 2. Cancellation asserted during the last transformer layer -> must return .Cancelled.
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
		testing.expect(t, math.abs(out_reused[i].log_prob - out_fresh[i].log_prob) < 1e-4, "gpt2 cpu reused matches fresh")
	}
}

// Exact fits() boundaries (max_seq-1, max_seq, max_seq+1) and reading sanitization.
@(test)
test_gpt2_fits_exact_max_seq_boundaries :: proc(t: ^testing.T) {
	// Reading sanitization (hiragana -> katakana, ASCII space -> U+3000, newline dropped).
	rbuf: [64]u8
	rn, rok := sanitize_reading("きょうと で\nはたらく", rbuf[:])
	testing.expect(t, rok, "sanitize_reading ok")
	testing.expect_value(t, string(rbuf[:rn]), "キョウト\u3000デハタラク")

	// With byte-level tiny BPE (1 token per byte) and max_seq = 128:
	//   BOS (1) + TAG_INPUT (\uEE00, 3) + reading "a" (1) + TAG_OUTPUT (\uEE01, 3) = 8 mandatory prompt tokens.
	//   Candidate of 119 'x' -> 8 + 119 = 127 <= 128 (fits & scores Done)
	//   Candidate of 120 'x' -> 8 + 120 = 128 == 128 (fits & scores Done, trimming left context to 0)
	//   Candidate of 121 'x' -> 8 + 121 = 129 > 128 (!fits & scores Failed)
	cfg := tiny_gpt2_config()
	cfg.max_seq = 128
	dir, derr := os.make_directory_temp("", "konbu-gpt2-fits-*", context.allocator)
	testing.expect(t, derr == nil, "make temp dir")
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	sf_path, _ := filepath.join({dir, "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-fits", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

	adp := accelerate_adapter()
	h, err := adp.open(dir, context.allocator)
	testing.expect_value(t, err, model.Error.None)
	defer adp.close(h)

	c119 := strings.repeat("x", 119)
	defer delete(c119)
	c120 := strings.repeat("x", 120)
	defer delete(c120)
	c121 := strings.repeat("x", 121)
	defer delete(c121)

	cancel: u32 = 0
	out: [2]model.Score
	fut := time.tick_add(time.tick_now(), 30 * time.Second)

	req127 := model.Request{left = "left context", right = "", reading = "a", candidates = []string{"a", c119}, deadline = fut}
	req128 := model.Request{left = "left context", right = "", reading = "a", candidates = []string{"a", c120}, deadline = fut}
	req129 := model.Request{left = "left context", right = "", reading = "a", candidates = []string{"a", c121}, deadline = fut}

	testing.expect(t, adp.fits(h, req127), "127 tokens (max_seq-1) must fit")
	testing.expect_value(t, adp.score(h, req127, &cancel, out[:]), model.Status.Done)

	testing.expect(t, adp.fits(h, req128), "128 tokens (max_seq) must fit with context trimmed")
	testing.expect_value(t, adp.score(h, req128, &cancel, out[:]), model.Status.Done)

	testing.expect(t, !adp.fits(h, req129), "129 tokens (max_seq+1) must not fit")
	testing.expect_value(t, adp.score(h, req129, &cancel, out[:]), model.Status.Failed)
}

@(test)
test_s08c_256_token_budget_farthest_trim_and_long_line_cache_reuse :: proc(t: ^testing.T) {
	// Build a synthetic GPT-2 with max_seq = 512 so effective_total_tokens == 256 is exercised.
	cfg := tiny_gpt2_config()
	cfg.max_seq = 512
	dir, derr := os.make_directory_temp("", "konbu-gpt2-s08c-*", context.allocator)
	testing.expect(t, derr == nil, "make temp dir")
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	sf_path, _ := filepath.join({dir, "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-s08c", sha, w_path)
	defer delete(cmsg)
	testing.expectf(t, cok, "convert: %s", cmsg)

	adp := accelerate_adapter()
	h, err := adp.open(dir, context.allocator)
	testing.expect_value(t, err, model.Error.None)
	defer adp.close(h)
	eng := (^Engine)(h)

	// 1. Model reports 256-token active budget in all.
	testing.expect_value(t, adp.info(h).max_tokens, MAX_TOTAL_TOKENS)

	// 2. Symmetric farthest-first trimming drops farthest runes on both sides, keeping closest text.
	sel, sok := select_context_pair(&eng.w.tok, "ABCDEFGH", "12345678", model.context_range_line(), 6)
	testing.expect(t, sok, "select_context_pair ok")
	testing.expect_value(t, sel.left_len, 3)
	testing.expect_value(t, sel.right_len, 3)
	testing.expect_value(t, sel.left_runes[0], rune('F'))
	testing.expect_value(t, sel.left_runes[2], rune('H'))
	testing.expect_value(t, sel.right_runes[0], rune('1'))
	testing.expect_value(t, sel.right_runes[2], rune('3'))

	// Asymmetric: long left (12) + short right (2) with budget 6 -> right untouched, left trimmed from start.
	sel2, sok2 := select_context_pair(&eng.w.tok, "ABCDEFGHIJKL", "12", model.context_range_line(), 6)
	testing.expect(t, sok2)
	testing.expect_value(t, sel2.left_len, 4)
	testing.expect_value(t, sel2.right_len, 2)
	testing.expect_value(t, sel2.left_runes[0], rune('I'))
	testing.expect_value(t, sel2.right_runes[0], rune('1'))
	testing.expect_value(t, sel2.right_runes[1], rune('2'))

	// 3. Reading + candidates are never cut: 256 total fits, 257 fails even with max_seq = 512.
	c248 := strings.repeat("x", 248)
	defer delete(c248)
	c249 := strings.repeat("x", 249)
	defer delete(c249)
	fut := time.tick_add(time.tick_now(), 30 * time.Second)
	cancel: u32 = 0
	out2: [2]model.Score
	// Mandatory KKC: BOS(1) + EE00(3) + "a"(1) + EE01(3) = 8 tokens. 8 + 248 = 256 fits, 8 + 249 = 257 fails.
	r256 := model.Request{left = "long left", right = "long right", reading = "a", candidates = []string{"a", c248}, deadline = fut, context_range = model.context_range_line()}
	r257 := model.Request{left = "long left", right = "long right", reading = "a", candidates = []string{"a", c249}, deadline = fut, context_range = model.context_range_line()}
	testing.expect(t, adp.fits(h, r256), "256 tokens total must fit")
	testing.expect_value(t, adp.score(h, r256, &cancel, out2[:]), model.Status.Done)
	testing.expect(t, !adp.fits(h, r257), "257 tokens total must not fit")
	testing.expect_value(t, adp.score(h, r257, &cancel, out2[:]), model.Status.Failed)

	// 4. Long-line composition KV-cache stability: count prompt tokens computed per key across 10 keys.
	// With a 200-char left line + 200-char right line and context_reserve_tokens = COMPOSITION_RESERVE_TOKENS,
	// key 1 computes the kept prompt once; keys 2..10 compute ONLY the newly appended reading token + TAG_OUTPUT
	// in KKC (b_prompt <= 4) and 0 prompt tokens in Self-LM (b_prompt == 0).
	long_left := strings.repeat("abcdefghij", 20)
	defer delete(long_left)
	long_right := strings.repeat("0123456789", 20)
	defer delete(long_right)
	full_reading := "abcdefghij"
	cands_k: [2]string

	key1_kkc_prompt := u32(0)
	key1_lm_prompt := u32(0)
	for step in 1 ..= len(full_reading) {
		rd := full_reading[:step]
		cands_k = {rd, "Z"}
		tr: model.Trace
		req := model.Request{
			left                   = long_left,
			right                  = long_right,
			reading                = rd,
			candidates             = cands_k[:],
			deadline               = fut,
			trace                  = &tr,
			context_range          = model.context_range_line(),
			context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
		}
		testing.expect_value(t, adp.score(h, req, &cancel, out2[:]), model.Status.Done)

		kkc_bp := u32(0)
		lm_bp := u32(0)
		saw_kkc := false
		saw_lm := false
		for pi in 0 ..< tr.pass_count {
			pt := tr.passes[pi]
			if pt.kind == .GPT2_KKC {
				kkc_bp = pt.b_prompt
				saw_kkc = true
			} else if pt.kind == .GPT2_Self_LM {
				lm_bp = pt.b_prompt
				saw_lm = true
			}
		}
		testing.expect(t, saw_kkc && saw_lm, "both KKC and Self-LM passes traced")
		if step == 1 {
			key1_kkc_prompt = kkc_bp
			key1_lm_prompt = lm_bp
			testing.expect(t, key1_kkc_prompt >= 60, "key 1 computes initial long-line KKC prompt")
			testing.expect(t, key1_lm_prompt >= 60, "key 1 computes initial long-line Self-LM prompt")
		} else {
			// TAG_OUTPUT is 3 bytes in synthetic byte vocab + 1 new reading byte = 4 tokens.
			testing.expectf(t, kkc_bp <= 4, "step %d recomputed %d KKC prompt tokens (expected <= 4)", step, kkc_bp)
			testing.expectf(t, lm_bp == 0, "step %d recomputed %d Self-LM prompt tokens (expected 0)", step, lm_bp)
		}
	}
}

@(test)
test_speculative_beam_helpers_and_cpu_draft_parity :: proc(t: ^testing.T) {
	// 1. Pure anchor search and adaptive lookahead depth checks.
	draft := [?]u32{10, 20, 30, 40, 20, 50, 60}
	testing.expect_value(t, find_draft_anchor(draft[:], 20, 1), 1)
	testing.expect_value(t, find_draft_anchor(draft[:], 20, 4), 4)
	testing.expect_value(t, find_draft_anchor(draft[:], 99, 2), -1)
	testing.expect_value(t, find_draft_anchor(nil, 20, 1), -1)

	testing.expect_value(t, speculative_lookahead_depth(1, 1, false), 1)
	testing.expect_value(t, speculative_lookahead_depth(1, 1, true), SPEC_MAX_LOOKAHEAD)
	testing.expect_value(t, speculative_lookahead_depth(5, 5, true, 2), 3)
	testing.expect_value(t, speculative_lookahead_depth(5, 5, true, 0), 1)
	testing.expect_value(t, next_spec_max_extra(1, 32, 4, 1), SPEC_MAX_LOOKAHEAD)
	testing.expect_value(t, next_spec_max_extra(5, 2, 3, 1), 0)
	testing.expect_value(t, next_spec_max_extra(5, 0, 1, 1), 1)
	testing.expect_value(t, next_spec_max_extra(5, 2, 3, 3), 4)

	// 2. compute_beam_topk_row determinism (lower-tid tie-break, forbidden skip, NaN reject).
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "compile byte vocab")
	defer delete(tok_blob)
	tok, open_ok := bpe.open_from_bytes(tok_blob)
	testing.expect(t, open_ok, "open byte vocab")

	logits: [260]f32
	for i in 0 ..< len(logits) { logits[i] = -5.0 }
	logits[tok.hdr.bos_id] = 100.0 // forbidden: must be excluded from top-k while included in lse
	logits[70] = 3.0
	logits[65] = 3.0 // tie with 70 -> 65 must precede 70
	logits[80] = 2.0
	tk, ok_tk := compute_beam_topk_row(&tok, logits[:], 4)
	testing.expect(t, ok_tk, "topk ok")
	testing.expect_value(t, tk.has_error, u32(0))
	testing.expect_value(t, tk.count, u32(4))
	testing.expect_value(t, tk.ids[0], u32(65))
	testing.expect_value(t, tk.ids[1], u32(70))
	testing.expect_value(t, tk.ids[2], u32(80))
	testing.expect(t, tk.lse > 99.0, "lse includes full vocab including forbidden tokens")

	logits[90] = math.nan_f32()
	_, ok_nan := compute_beam_topk_row(&tok, logits[:], 4)
	testing.expect(t, !ok_nan, "NaN non-forbidden logit rejected")

	// 3. CPU generate parity: drafted (exact, partial, mismatched) == undrafted for K=1 and K=5,
	//    plus known_kkc_log_probs score reuse matches full KKC+Self-LM scoring.
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-spec-*", context.allocator)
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

	cfg := Model_Config{
		vocab_size        = 260,
		hidden_size       = 64,
		intermediate_size = 128,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 32,
		max_seq           = 128,
		norm_eps          = 1e-5,
	}
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic safetensors")
	sha: [32]u8
	_, emsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-spec", sha, out_path)
	defer delete(emsg)
	testing.expectf(t, cok, "convert: %s", emsg)

	h, herr := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect_value(t, herr, model.Error.None)
	defer accelerate_adapter().close(h)

	for nb in ([2]int{1, 5}) {
		g_base: [model.MAX_BEAMS]model.Generated_Candidate
		n_base, st_base := accelerate_adapter().generate(h, model.Generate_Request{
			left = "ctx", reading = "ab", num_beams = nb, max_new_tokens = 14,
		}, nil, g_base[:], context.allocator)
		defer model.free_generated_candidates(g_base[:n_base], context.allocator)
		testing.expect_value(t, st_base, model.Status.Done)

		// Test exact draft (if non-empty), partial draft, and totally mismatched draft.
		drafts := [3]string{
			g_base[0].surface if n_base > 0 else "abcd",
			"abxy",
			"zzzzzzzz",
		}
		for dr in drafts {
			g_spec: [model.MAX_BEAMS]model.Generated_Candidate
			n_spec, st_spec := accelerate_adapter().generate(h, model.Generate_Request{
				left = "ctx", reading = "ab", num_beams = nb, max_new_tokens = 14, draft_surface = dr,
			}, nil, g_spec[:], context.allocator)
			defer model.free_generated_candidates(g_spec[:n_spec], context.allocator)
			testing.expect_value(t, st_spec, model.Status.Done)
			testing.expect_value(t, n_spec, n_base)
			for i in 0 ..< n_base {
				testing.expect_value(t, g_spec[i].surface, g_base[i].surface)
				testing.expectf(t, math.abs(g_spec[i].log_prob - g_base[i].log_prob) < 1e-4, "cpu spec nb=%d i=%d", nb, i)
			}
		}
	}

	// Verify known_kkc_log_probs reuse skips KKC pass, sets diverge_at = 0 (not exact argmax),
	// and produces identical total scores.
	cands := []string{"ab", "cd", "efg"}
	tr_full, tr_known: model.Trace
	s_full, s_known: [3]model.Score
	testing.expect_value(t, accelerate_adapter().score(h, model.Request{left = "ctx", reading = "ab", candidates = cands, trace = &tr_full}, nil, s_full[:]), model.Status.Done)
	known := [3]f32{s_full[0].kkc_log_prob, s_full[1].kkc_log_prob, s_full[2].kkc_log_prob}
	testing.expect_value(t, accelerate_adapter().score(h, model.Request{left = "ctx", reading = "ab", candidates = cands, trace = &tr_known, known_kkc_log_probs = known[:]}, nil, s_known[:]), model.Status.Done)
	testing.expect_value(t, tr_full.pass_count, 2)
	testing.expect_value(t, tr_known.pass_count, 1)
	testing.expect_value(t, tr_known.passes[0].kind, model.Trace_Pass_Kind.GPT2_Self_LM)
	for i in 0 ..< 3 {
		testing.expect_value(t, s_known[i].diverge_at, i32(0))
		testing.expectf(t, math.abs(s_known[i].log_prob - s_full[i].log_prob) < 1e-5, "known_kkc cand %d", i)
	}

	// Mismatched cached prompt forces fallback to full KKC scoring.
	tr_mis: model.Trace
	s_mis: [3]model.Score
	testing.expect_value(t, accelerate_adapter().score(h, model.Request{left = "other", reading = "ab", candidates = cands, trace = &tr_mis, known_kkc_log_probs = known[:]}, nil, s_mis[:]), model.Status.Done)
	testing.expect_value(t, tr_mis.pass_count, 2)
}

@(test)
test_q6_pack_unpack_and_linear_parity :: proc(t: ^testing.T) {
	// 1. Exhaustive pack/unpack bijection across all 64 positions and all 6-bit values 0..63.
	for shift in 0 ..< 64 {
		q_in: [Q6_GROUP_SIZE]u8
		for j in 0 ..< Q6_GROUP_SIZE {
			q_in[j] = u8((j + shift) & 63)
		}
		packed: [Q6_GROUP_BYTES]u8
		pack_q6_group(q_in, packed[:])
		for j in 0 ..< Q6_GROUP_SIZE {
			testing.expect_value(t, unpack_q6_val(packed[:], j), q_in[j])
		}
	}

	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-q6-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "make vocab")
	defer delete(tok_blob)

	// 2. Test both C=64 (K%128==64) and C=128 (K%128==0) with Q6_G64 layers + Q8_G64 wte.
	for C_val in ([2]u32{64, 128}) {
		sub_dir := fmt.aprintf("%s/c%d", tmp_dir, C_val)
		defer delete(sub_dir)
		_ = os.make_directory(sub_dir)
		sf_path, _ := filepath.join({sub_dir, "model.safetensors"})
		w_path, _ := filepath.join({sub_dir, "konbu.weights"})
		defer { delete(sf_path); delete(w_path) }

		cfg := Model_Config{
			vocab_size        = 260,
			hidden_size       = C_val,
			intermediate_size = C_val * 2,
			num_layers        = 2,
			num_heads         = C_val / 32,
			head_dim          = 32,
			max_seq           = 128,
			norm_eps          = 1e-5,
		}
		testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic sf")
		sha: [32]u8
		stats, emsg, cok := convert_safetensors(
			sf_path, tok_blob, cfg, "synth-q6", sha, w_path, context.allocator,
			quant_mode = .Q6_G64, quantize_wte_q8 = true,
		)
		defer delete(emsg)
		testing.expectf(t, cok, "convert Q6_G64 failed: %s", emsg)
		testing.expect(t, stats.file_bytes > PAGE_SIZE, "weights size > header")
		testing.expect_value(t, inspect_weights(sub_dir), model.Error.None)

		mw, werr := open_weights(sub_dir)
		testing.expect_value(t, werr, model.Error.None)
		testing.expect_value(t, mw.wte_mat.dtype, Storage_Dtype.Q8_G64)
		testing.expect_value(t, mw.layers[0].c_attn_w.dtype, Storage_Dtype.Q6_G64)
		testing.expect_value(t, mw.layers[0].mlp_fc_w.dtype, Storage_Dtype.Q6_G64)
		close_weights(&mw)

		hp, ep := plain_adapter().open(sub_dir, context.allocator)
		ha, ea := accelerate_adapter().open(sub_dir, context.allocator)
		testing.expect_value(t, ep, model.Error.None)
		testing.expect_value(t, ea, model.Error.None)
		defer plain_adapter().close(hp)
		defer accelerate_adapter().close(ha)

		toks := [6]u32{2, 4 + 'a', 4 + 'b', 4 + 'c', 4 + 'd', 4 + 'e'}
		lp := make([]f32, int(cfg.vocab_size))
		la := make([]f32, int(cfg.vocab_size))
		defer { delete(lp); delete(la) }
		testing.expect(t, forward_raw_tokens((^Engine)(hp), toks[:], false, lp), "plain raw")
		testing.expect(t, forward_raw_tokens((^Engine)(ha), toks[:], false, la), "accel raw")
		max_d := f32(0)
		for i in 0 ..< int(cfg.vocab_size) {
			d := math.abs(lp[i] - la[i])
			if d > max_d { max_d = d }
		}
		testing.expectf(t, max_d < 1e-3, "Q6 plain vs accel raw logits diff=%v (C=%d)", max_d, C_val)

		cands := []string{"ab", "cd", "efg"}
		req := model.Request{left = "xy", reading = "ab", candidates = cands}
		sp, sa: [3]model.Score
		testing.expect_value(t, plain_adapter().score(hp, req, nil, sp[:]), model.Status.Done)
		testing.expect_value(t, accelerate_adapter().score(ha, req, nil, sa[:]), model.Status.Done)
		for i in 0 ..< 3 {
			testing.expectf(t, math.abs(sp[i].log_prob - sa[i].log_prob) < 1e-3, "Q6 score cand %d diff=%v (plain=%v accel=%v, C=%d)", i, math.abs(sp[i].log_prob - sa[i].log_prob), sp[i].log_prob, sa[i].log_prob, C_val)
		}

		// Truncated Q6 weights file must be rejected cleanly by both open_weights and inspect_weights.
		if C_val == 64 {
			raw_w, rerr := os.read_entire_file_from_path(w_path, context.allocator)
			testing.expect(t, rerr == nil, "read weights")
			defer delete(raw_w)
			bad_dir := fmt.aprintf("%s/trunc", tmp_dir)
			defer delete(bad_dir)
			_ = os.make_directory(bad_dir)
			bad_path, _ := filepath.join({bad_dir, "konbu.weights"})
			defer delete(bad_path)
			_ = os.write_entire_file(bad_path, raw_w[:int(PAGE_SIZE) + 1024])
			testing.expect_value(t, inspect_weights(bad_dir), model.Error.Bad_Format)
			bad_mw, berr := open_weights(bad_dir)
			if berr == .None {
				close_weights(&bad_mw)
			}
			testing.expect_value(t, berr, model.Error.Bad_Format)
		}
	}

	// 3. Re-quantizing an 8-bit safetensors checkpoint (is_q8_format == true) to Q6_G64 + Q8_G64 wte.
	{
		rq_dir := fmt.aprintf("%s/req8_to_q6", tmp_dir)
		defer delete(rq_dir)
		_ = os.make_directory(rq_dir)
		sf_q8_path, _ := filepath.join({rq_dir, "model_q8.safetensors"})
		w_q6_path, _ := filepath.join({rq_dir, "konbu.weights"})
		defer { delete(sf_q8_path); delete(w_q6_path) }

		cfg := Model_Config{
			vocab_size        = 260,
			hidden_size       = 64,
			intermediate_size = 128,
			num_layers        = 2,
			num_heads         = 2,
			head_dim          = 32,
			max_seq           = 128,
			norm_eps          = 1e-5,
		}
		testing.expect(t, write_synthetic_q8_safetensors(sf_q8_path, cfg), "write synthetic q8 sf")
		sha: [32]u8
		_, emsg, cok := convert_safetensors(
			sf_q8_path, tok_blob, cfg, "synth-req6", sha, w_q6_path, context.allocator,
			quant_mode = .Q6_G64, quantize_wte_q8 = true,
		)
		defer delete(emsg)
		testing.expectf(t, cok, "re-quantize Q8 sf to Q6 failed: %s", emsg)

		hp, ep := plain_adapter().open(rq_dir, context.allocator)
		ha, ea := accelerate_adapter().open(rq_dir, context.allocator)
		testing.expect_value(t, ep, model.Error.None)
		testing.expect_value(t, ea, model.Error.None)
		defer plain_adapter().close(hp)
		defer accelerate_adapter().close(ha)

		cands := []string{"ab", "cd", "ef"}
		req := model.Request{left = "xy", reading = "ab", candidates = cands}
		sp, sa: [3]model.Score
		testing.expect_value(t, plain_adapter().score(hp, req, nil, sp[:]), model.Status.Done)
		testing.expect_value(t, accelerate_adapter().score(ha, req, nil, sa[:]), model.Status.Done)
		for i in 0 ..< 3 {
			testing.expectf(t, math.abs(sp[i].log_prob - sa[i].log_prob) < 1e-3, "re-quant Q6 cand %d diff", i)
		}
	}
}

@(test)
test_context_range_default_80_and_explicit_40_prompt_behavior :: proc(t: ^testing.T) {
	// Trie budget: <= 40 keeps 512 (legacy explicit-40 parity); default 80 and > 40 / "line" use 2048.
	cr20, _ := model.context_range_chars(20)
	cr40, _ := model.context_range_chars(40)
	cr41, _ := model.context_range_chars(41)
	cr80, _ := model.context_range_chars(80)
	testing.expect_value(t, self_lm_trie_node_budget(cr20), MAX_SELF_LM_TRIE_NODES)
	testing.expect_value(t, self_lm_trie_node_budget(cr40), MAX_SELF_LM_TRIE_NODES)
	testing.expect_value(t, self_lm_trie_node_budget(cr41), MAX_SELF_LM_TRIE_NODES_EXTENDED)
	testing.expect_value(t, self_lm_trie_node_budget(cr80), MAX_SELF_LM_TRIE_NODES_EXTENDED)
	testing.expect_value(t, self_lm_trie_node_budget(model.Context_Range{}), MAX_SELF_LM_TRIE_NODES_EXTENDED)
	testing.expect_value(t, self_lm_trie_node_budget(model.context_range_line()), MAX_SELF_LM_TRIE_NODES_EXTENDED)

	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "make vocab")
	defer delete(tok_blob)
	tok, open_ok := bpe.open_from_bytes(tok_blob)
	testing.expect(t, open_ok, "open bpe")

	left_90 := strings.repeat("a", 90)
	defer delete(left_90)

	// Explicit 40 with reserve == 0 keeps max(0, 40 - max_cand_runes) runes (exact legacy 40 behavior).
	p40: [MAX_ACTIVE_PROMPT]u32
	n40, ok40 := build_self_lm_prompt(&tok, left_90, 5, 5, MAX_ACTIVE_PROMPT, 256, p40[:], "", cr40, 0)
	testing.expect(t, ok40, "build_self_lm_prompt cr=40")
	// 1 BOS + 1 TAG_LEFT (3 UTF-8 bytes in byte vocab) + 35 'a' bytes = 39 tokens.
	tag_ids: [4]u32
	tag_len, _ := bpe.encode(&tok, TAG_LEFT, tag_ids[:])
	testing.expect_value(t, n40, 1 + tag_len + 35)

	// Default 80 (and explicit 80) keeps full 80 runes regardless of max_cand_runes,
	// matching the KKC prompt left prefix so KV prefix sharing applies.
	p80_def: [MAX_ACTIVE_PROMPT]u32
	n80_def, ok80_def := build_self_lm_prompt(&tok, left_90, 5, 5, MAX_ACTIVE_PROMPT, 256, p80_def[:], "", model.Context_Range{}, 0)
	testing.expect(t, ok80_def, "build_self_lm_prompt default 80")
	testing.expect_value(t, n80_def, 1 + tag_len + 80)

	p80_exp: [MAX_ACTIVE_PROMPT]u32
	n80_exp, ok80_exp := build_self_lm_prompt(&tok, left_90, 5, 5, MAX_ACTIVE_PROMPT, 256, p80_exp[:], "", cr80, 0)
	testing.expect(t, ok80_exp, "build_self_lm_prompt explicit 80")
	testing.expect_value(t, n80_exp, n80_def)

	kkc80: [MAX_ACTIVE_PROMPT]u32
	n_kkc80, ok_kkc80 := build_kkc_prompt(&tok, left_90, "xy", 5, MAX_ACTIVE_PROMPT, 256, kkc80[:], "", cr80, 0)
	testing.expect(t, ok_kkc80 && n_kkc80 > n80_exp, "kkc prompt longer than lm prompt")
	for i in 0 ..< n80_exp {
		testing.expect_value(t, kkc80[i], p80_exp[i])
	}
}

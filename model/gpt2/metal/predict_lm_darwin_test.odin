#+build darwin
#+test
package gpt2_metal

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/gpt2"

@(private = "file")
make_metal_predict_test_weights :: proc(dir: string) -> bool {
	cfg := gpt2.Model_Config{
		vocab_size        = 260,
		hidden_size       = 128,
		intermediate_size = 256,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 64,
		max_seq           = 128,
		norm_eps          = 1e-5,
	}
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)

	Spec :: struct {
		name:  string,
		numel: u64,
		fill:  int,
	}
	specs := make([dynamic]Spec, 0, 32)
	defer {
		for s in specs { delete(s.name) }
		delete(specs)
	}
	add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64, fill := 0) {
		append(specs, Spec{name = name, numel = numel, fill = fill})
	}
	add(&specs, strings.clone("transformer.wte.weight"), V * C)
	add(&specs, strings.clone("transformer.wpe.weight"), M * C)
	add(&specs, strings.clone("transformer.ln_f.weight"), C, 1)
	add(&specs, strings.clone("transformer.ln_f.bias"), C, 2)
	for l in 0 ..< int(cfg.num_layers) {
		add(&specs, fmt.aprintf("transformer.h.%d.ln_1.weight", l), C, 1)
		add(&specs, fmt.aprintf("transformer.h.%d.ln_1.bias", l), C, 2)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_attn.weight", l), C * 3 * C)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_attn.bias", l), 3 * C)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_proj.weight", l), C * C)
		add(&specs, fmt.aprintf("transformer.h.%d.attn.c_proj.bias", l), C)
		add(&specs, fmt.aprintf("transformer.h.%d.ln_2.weight", l), C, 1)
		add(&specs, fmt.aprintf("transformer.h.%d.ln_2.bias", l), C, 2)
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

	total := 8 + hdr_len + cursor
	buf, berr := make([]u8, int(total))
	if berr != .None { return false }
	defer delete(buf)
	hlen_le := u64le(hdr_len)
	mem.copy(&buf[0], &hlen_le, 8)
	copy(buf[8 : 8 + hdr_len], transmute([]u8)hdr_str)
	data_off := 8 + int(hdr_len)
	for sp, idx in specs {
		for k in u64(0) ..< sp.numel {
			v: f32
			if sp.fill == 1 {
				v = 1.0
			} else if sp.fill == 2 {
				v = 0.0
			} else {
				h := (k * 2654435761 + u64(idx + 1) * 1013904223) & 0xFFFF
				v = (f32(h) / 65535.0 - 0.5) * 0.15
			}
			bits := transmute(u32)v
			le := u32le(bits)
			mem.copy(&buf[data_off], &le, 4)
			data_off += 4
		}
	}

	sf_path, serr := filepath.join({dir, "model.safetensors"})
	if serr != .None { return false }
	defer delete(sf_path)
	if os.write_entire_file(sf_path, buf) != nil { return false }

	pieces := make([][]u8, 260)
	defer delete(pieces)
	byte_backing: [256][1]u8
	for b in 0 ..< 256 {
		byte_backing[b][0] = u8(b)
		pieces[4 + b] = byte_backing[b][:]
	}
	tok_blob, tok_ok := bpe.compile_to_bytes(pieces, {0, 1, 2, 3}, nil, nil, nil)
	if !tok_ok { return false }
	defer delete(tok_blob)

	out_path, oerr := filepath.join({dir, "konbu.weights"})
	if oerr != .None { return false }
	defer delete(out_path)

	_, emsg, cok := gpt2.convert_safetensors(sf_path, tok_blob, cfg, "tiny-metal-lm", [32]u8{}, out_path)
	delete(emsg)
	return cok
}

@(test)
test_metal_score_lm_and_continue_lm_parity :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "konbu-metal-predict-lm-*", context.allocator)
	testing.expect(t, derr == nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	testing.expect(t, make_metal_predict_test_weights(dir))

	madp := adapter()
	cadp := gpt2.plain_adapter()

	mh, merr := madp.open(dir, context.allocator)
	testing.expect_value(t, merr, model.Error.None)
	defer madp.close(mh)

	ch, cerr := cadp.open(dir, context.allocator)
	testing.expect_value(t, cerr, model.Error.None)
	defer cadp.close(ch)

	cands: [model.MAX_PREDICT_CANDIDATES]string
	for i in 0 ..< model.MAX_PREDICT_CANDIDATES {
		cands[i] = fmt.aprintf("c%02d", i)
	}
	defer for s in cands { delete(s) }

	req := model.LM_Request{
		left       = "abc ",
		right      = " xyz",
		candidates = cands[:],
	}
	mout: [model.MAX_PREDICT_CANDIDATES]model.LM_Score
	cout: [model.MAX_PREDICT_CANDIDATES]model.LM_Score
	testing.expect_value(t, madp.score_lm(mh, req, nil, mout[:]), model.Status.Done)
	testing.expect_value(t, cadp.score_lm(ch, req, nil, cout[:]), model.Status.Done)

	for i in 0 ..< model.MAX_PREDICT_CANDIDATES {
		testing.expect(t, math.abs(mout[i].cand_log_prob - cout[i].cand_log_prob) < 2e-2)
		testing.expect(t, math.abs(mout[i].right_log_prob - cout[i].right_log_prob) < 2e-2)
		testing.expect_value(t, mout[i].token_count, cout[i].token_count)
		testing.expect_value(t, mout[i].right_tokens, cout[i].right_tokens)
	}

	mres: model.Continue_Result
	cres: model.Continue_Result
	defer model.free_continue_result(&mres, context.allocator)
	defer model.free_continue_result(&cres, context.allocator)
	creq := model.Continue_Request{left = "abc ", max_tokens = 4, stop_at_punct = true}
	testing.expect_value(t, madp.continue_lm(mh, creq, nil, &mres, context.allocator), model.Status.Done)
	testing.expect_value(t, cadp.continue_lm(ch, creq, nil, &cres, context.allocator), model.Status.Done)
	testing.expect_value(t, mres.token_count, cres.token_count)
	testing.expect_value(t, mres.text, cres.text)
}

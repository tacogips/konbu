#+test
package konbu_model

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import "konbu:model"
import "konbu:model/bpe"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:model/rwkv"
import rwkv_metal "konbu:model/rwkv/metal"
import "konbu:model/zenz"
import zenz_metal "konbu:model/zenz/metal"

// Helper: build tiny valid zenz-hc4 and rwkv7 weight directories offline for M1/M4 tests.
@(private = "file")
create_tiny_zenz_model_dir :: proc(t: ^testing.T, root_dir, model_name: string) -> string {
	repo_dir, _ := filepath.join({root_dir, "zenz_repo"}, context.allocator)
	manifest_path, _ := filepath.join({root_dir, "zenz_manifest.json"}, context.allocator)
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	vocab_path, _ := filepath.join({repo_dir, "vocab.json"}, context.allocator)
	merges_path, _ := filepath.join({repo_dir, "merges.txt"}, context.allocator)
	defer {
		delete(repo_dir)
		delete(manifest_path)
		delete(sf_path)
		delete(vocab_path)
		delete(merges_path)
	}
	testing.expect(t, mkdir_p(repo_dir), "mkdir zenz repo")

	cfg := zenz.Model_Config{
		vocab_size        = 12,
		hidden_size       = 16,
		intermediate_size = 32,
		num_layers        = 2,
		num_heads         = 2,
		num_kv_heads      = 2,
		head_dim          = 8,
		num_streams       = 4,
		max_seq           = 64,
		num_experts       = 2,
		moe_layer_mask    = (1 << 1),
		engram_layer      = 1,
		engram_sizes      = {8, 8, 8},
		engram_dims       = {4, 2, 2},
		engram_gate_width = 4,
		rms_eps           = 1e-6,
		rope_base         = 10000.0,
	}
	testing.expect(t, write_mini_safetensors(sf_path, cfg), "write mini zenz safetensors")
	vocab_str := `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7,"e":8,"f":9,"g":10,"h":11}`
	merges_str := "#version: 0.2\n"
	testing.expect(t, os.write_entire_file(vocab_path, transmute([]u8)vocab_str) == nil, "write zenz vocab")
	testing.expect(t, os.write_entire_file(merges_path, transmute([]u8)merges_str) == nil, "write zenz merges")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	sf_sha := sha256_hex(sf_bytes)
	v_sha := sha256_hex(transmute([]u8)vocab_str)
	m_sha := sha256_hex(transmute([]u8)merges_str)
	defer { delete(sf_sha); delete(v_sha); delete(m_sha) }

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"%s","adapter":"zenz-hc4","repository":"test/zenz","revision":"rev1","licence":"test","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"vocab.json","size":%d,"sha256":"%s"}},{{"name":"merges.txt","size":%d,"sha256":"%s"}}]}}]}}`,
		model_name, len(sf_bytes), sf_sha, len(vocab_str), v_sha, len(merges_str), m_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write zenz manifest")

	enc_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(enc_repo)
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name      = model_name,
		out_dir         = root_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(res.err_msg)
	testing.expect(t, res.ok, res.err_msg)

	model_dir, _ := filepath.join({root_dir, model_name}, context.allocator)
	return model_dir
}

@(private = "file")
create_tiny_rwkv_model_dir :: proc(t: ^testing.T, root_dir, model_name: string) -> string {
	repo_dir, _ := filepath.join({root_dir, "rwkv_repo"}, context.allocator)
	manifest_path, _ := filepath.join({root_dir, "rwkv_manifest.json"}, context.allocator)
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	tok_path, _ := filepath.join({repo_dir, "tokenizer.json"}, context.allocator)
	defer {
		delete(repo_dir)
		delete(manifest_path)
		delete(sf_path)
		delete(tok_path)
	}
	testing.expect(t, mkdir_p(repo_dir), "mkdir rwkv repo")

	cfg := rwkv.Model_Config{
		vocab_size        = 11,
		hidden_size       = 16,
		intermediate_size = 32,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 8,
		decay_lora        = 4,
		a_lora            = 4,
		v_lora            = 4,
		g_lora            = 4,
		max_seq           = 64,
		norm_eps          = 1e-5,
	}
	testing.expect(t, write_mini_rwkv_safetensors(sf_path, cfg), "write mini rwkv safetensors")
	tok_str := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`
	testing.expect(t, os.write_entire_file(tok_path, transmute([]u8)tok_str) == nil, "write rwkv tokenizer")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	sf_sha := sha256_hex(sf_bytes)
	tok_sha := sha256_hex(transmute([]u8)tok_str)
	defer { delete(sf_sha); delete(tok_sha) }

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"%s","adapter":"rwkv7","repository":"test/rwkv","revision":"rev1","licence":"Apache-2.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		model_name, len(sf_bytes), sf_sha, len(tok_str), tok_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write rwkv manifest")

	enc_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(enc_repo)
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name      = model_name,
		out_dir         = root_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(res.err_msg)
	testing.expect(t, res.ok, res.err_msg)

	model_dir, _ := filepath.join({root_dir, model_name}, context.allocator)
	return model_dir
}

@(private = "file")
create_tiny_gpt2_model_dir :: proc(t: ^testing.T, root_dir, model_name: string) -> string {
	repo_dir, _ := filepath.join({root_dir, "gpt2_repo"}, context.allocator)
	manifest_path, _ := filepath.join({root_dir, "gpt2_manifest.json"}, context.allocator)
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	cfg_path, _ := filepath.join({repo_dir, "config.json"}, context.allocator)
	tok_path, _ := filepath.join({repo_dir, "tokenizer.json"}, context.allocator)
	defer {
		delete(repo_dir)
		delete(manifest_path)
		delete(sf_path)
		delete(cfg_path)
		delete(tok_path)
	}
	testing.expect(t, mkdir_p(repo_dir), "mkdir gpt2 repo")

	cfg_str := `{"vocab_size":8,"n_embd":64,"n_inner":128,"n_layer":1,"n_head":2,"n_positions":32,"layer_norm_epsilon":1e-5}`
	testing.expect(t, os.write_entire_file(cfg_path, transmute([]u8)cfg_str) == nil, "write gpt2 config")

	tok_str := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7},"merges":[]}}`
	testing.expect(t, os.write_entire_file(tok_path, transmute([]u8)tok_str) == nil, "write gpt2 tokenizer")

	// Minimal valid BF16 GPT-2 safetensors matching cfg_str (C=64 divisible by Q8_GROUP_SIZE=64).
	C := u64(64)
	I := u64(128)
	V := u64(8)
	M := u64(32)
	Sf_Spec :: struct {
		name:  string,
		numel: u64,
	}
	specs := []Sf_Spec{
		{"transformer.wte.weight", V * C},
		{"transformer.wpe.weight", M * C},
		{"transformer.ln_f.weight", C},
		{"transformer.ln_f.bias", C},
		{"transformer.h.0.ln_1.weight", C},
		{"transformer.h.0.ln_1.bias", C},
		{"transformer.h.0.attn.c_attn.weight", C * (3 * C)},
		{"transformer.h.0.attn.c_attn.bias", 3 * C},
		{"transformer.h.0.attn.c_proj.weight", C * C},
		{"transformer.h.0.attn.c_proj.bias", C},
		{"transformer.h.0.ln_2.weight", C},
		{"transformer.h.0.ln_2.bias", C},
		{"transformer.h.0.mlp.c_fc.weight", C * I},
		{"transformer.h.0.mlp.c_fc.bias", I},
		{"transformer.h.0.mlp.c_proj.weight", I * C},
		{"transformer.h.0.mlp.c_proj.bias", C},
	}
	hdr_b := strings.builder_make(0, 2048)
	defer strings.builder_destroy(&hdr_b)
	strings.write_byte(&hdr_b, '{')
	cursor := u64(0)
	for sp, idx in specs {
		if idx > 0 { strings.write_byte(&hdr_b, ',') }
		bytes := sp.numel * 2
		fmt.sbprintf(&hdr_b, "%q:{{\"dtype\":\"BF16\",\"shape\":[%d],\"data_offsets\":[%d,%d]}}", sp.name, sp.numel, cursor, cursor + bytes)
		cursor += bytes
	}
	strings.write_byte(&hdr_b, '}')
	hdr_str := strings.to_string(hdr_b)
	hdr_len := u64(len(hdr_str))
	sf_buf := make([]u8, int(8 + hdr_len + cursor))
	defer delete(sf_buf)
	for b in 0 ..< 8 {
		sf_buf[b] = u8((hdr_len >> u64(b * 8)) & 0xFF)
	}
	copy(sf_buf[8 : 8 + hdr_len], hdr_str)
	testing.expect(t, os.write_entire_file(sf_path, sf_buf) == nil, "write mini gpt2 safetensors")

	sf_sha := sha256_hex(sf_buf)
	cfg_sha := sha256_hex(transmute([]u8)cfg_str)
	tok_sha := sha256_hex(transmute([]u8)tok_str)
	defer { delete(sf_sha); delete(cfg_sha); delete(tok_sha) }

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"%s","adapter":"gpt2","repository":"test/gpt2","revision":"rev1","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		model_name, len(sf_buf), sf_sha, len(cfg_str), cfg_sha, len(tok_str), tok_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write gpt2 manifest")

	enc_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(enc_repo)
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name    = model_name,
		out_dir       = root_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(res.err_msg)
	testing.expect(t, res.ok, res.err_msg)

	model_dir, _ := filepath.join({root_dir, model_name}, context.allocator)
	return model_dir
}

// M1: Benchmark and parity stop with a diagnostic if Metal falls back to CPU
// under simulated missing-device or failed-pipeline conditions for all engines,
// while the product's direct Metal adapters keep their automatic CPU fallback.
@(test)
test_m1_rejects_simulated_metal_fallback_both_engines :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-m1-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	zenz_dir := create_tiny_zenz_model_dir(t, tmp_dir, "tiny-zenz")
	defer delete(zenz_dir)
	rwkv_dir := create_tiny_rwkv_model_dir(t, tmp_dir, "tiny-rwkv")
	defer delete(rwkv_dir)
	gpt2_dir := create_tiny_gpt2_model_dir(t, tmp_dir, "tiny-gpt2")
	defer delete(gpt2_dir)

	prompts_path, _ := filepath.join({tmp_dir, "prompts.txt"}, context.allocator)
	defer delete(prompts_path)
	testing.expect(t, os.write_entire_file(prompts_path, transmute([]u8)string("a\n")) == nil, "write prompts")

	bindings := default_adapters()
	zb, zok := find_adapter(bindings, zenz.ADAPTER_NAME)
	rb, rok := find_adapter(bindings, rwkv.ADAPTER_NAME)
	gb, gok := find_adapter(bindings, gpt2.ADAPTER_NAME)
	testing.expect(t, zok && rok && gok, "all built-in adapters registered")

	Case :: struct {
		label:      string,
		model_name: string,
		model_dir:  string,
		binding:    ^Adapter_Binding,
		opts:       Open_Backend_Options,
	}
	cases := [6]Case{
		{"zenz missing device", "tiny-zenz", zenz_dir, zb, Open_Backend_Options{simulate_missing_device = true}},
		{"zenz pipeline fail",  "tiny-zenz", zenz_dir, zb, Open_Backend_Options{simulate_pipeline_fail = true}},
		{"rwkv missing device", "tiny-rwkv", rwkv_dir, rb, Open_Backend_Options{simulate_missing_device = true}},
		{"rwkv pipeline fail",  "tiny-rwkv", rwkv_dir, rb, Open_Backend_Options{simulate_pipeline_fail = true}},
		{"gpt2 missing device", "tiny-gpt2", gpt2_dir, gb, Open_Backend_Options{simulate_missing_device = true}},
		{"gpt2 pipeline fail",  "tiny-gpt2", gpt2_dir, gb, Open_Backend_Options{simulate_pipeline_fail = true}},
	}

	for c, idx in cases {
		// 1. Checked backend open rejects BOTH metal and metal+keep_awake.
		for kind in ([2]Backend_Kind{.Metal, .Metal_Keep_Awake}) {
			ad, h, msg, ok := open_checked_backend(c.binding, kind, c.model_dir, c.opts)
			if ok && h != nil {
				ad.close(h)
			}
			testing.expect(t, !ok, c.label)
			testing.expect(t, strings.contains(msg, "backend mismatch"), msg)
			testing.expect(t, strings.contains(msg, `requested "metal"`), msg)
			delete(msg)
		}

		// 2. Checked parity open rejects metal fallback.
		ps, pmsg, pok := open_checked_parity(c.binding, .Metal, c.model_dir, c.opts)
		if pok && ps.close != nil {
			ps.close(&ps)
		}
		testing.expect(t, !pok, c.label)
		testing.expect(t, strings.contains(pmsg, "backend mismatch"), pmsg)
		delete(pmsg)

		// 3. Full parity-eval command fails and writes NO output file.
		parity_out, _ := filepath.join({tmp_dir, fmt.tprintf("parity_%d.bin", idx)}, context.allocator)
		defer delete(parity_out)
		prc := run_parity_eval_with_bindings(bindings, c.model_name, tmp_dir, .Metal, false, prompts_path, parity_out, c.opts)
		testing.expect(t, prc != 0, "parity-eval refuses fallback")
		testing.expect(t, !os.exists(parity_out), "no parity output file after rejected fallback")

		// 4. Full bench command fails and writes NO JSON report.
		bench_out, _ := filepath.join({tmp_dir, fmt.tprintf("bench_%d.json", idx)}, context.allocator)
		defer delete(bench_out)
		brc := run_bench_with_bindings(bindings, c.model_name, Bench_Config{
			dir                  = tmp_dir,
			out_json             = bench_out,
			workload_mode        = .Legacy,
			alternating_reps     = 1,
			sleep_scale          = 0.0,
			enforce_typing_shape = false,
			open_opts            = c.opts,
		})
		testing.expect(t, brc != 0, "bench refuses fallback")
		testing.expect(t, !os.exists(bench_out), "no bench report written after rejected fallback")
	}

	// 5. Verify normal Metal opens succeed on Darwin, and product fallback stays intact.
	when ODIN_OS == .Darwin {
		zad, zh, zmsg, z_ok := open_checked_backend(zb, .Metal, zenz_dir)
		testing.expect(t, z_ok, zmsg)
		delete(zmsg)
		if z_ok { zad.close(zh) }

		rad, rh, rmsg, r_ok := open_checked_backend(rb, .Metal, rwkv_dir)
		testing.expect(t, r_ok, rmsg)
		delete(rmsg)
		if r_ok { rad.close(rh) }

		gad, gh, gmsg, g_ok := open_checked_backend(gb, .Metal, gpt2_dir)
		testing.expect(t, g_ok, gmsg)
		delete(gmsg)
		if g_ok { gad.close(gh) }
	}

	// Product fallback check (must still return a working CPU handle).
	h_zf, err_zf := zenz_metal.open_with_options(zenz_dir, zenz_metal.Open_Options{simulate_missing_device = true}, context.allocator)
	testing.expect(t, err_zf == .None && h_zf != nil, "product zenz fallback intact")
	if h_zf != nil {
		b := zenz_metal.adapter().info(h_zf).backend
		testing.expect(t, b == "accelerate" || b == "plain", "zenz product fallback backend is CPU")
		zenz_metal.adapter().close(h_zf)
	}
	h_rf, err_rf := rwkv_metal.open_with_options(rwkv_dir, rwkv_metal.Open_Options{simulate_pipeline_fail = true}, context.allocator)
	testing.expect(t, err_rf == .None && h_rf != nil, "product rwkv fallback intact")
	if h_rf != nil {
		b := rwkv_metal.adapter().info(h_rf).backend
		testing.expect(t, b == "accelerate" || b == "plain", "rwkv product fallback backend is CPU")
		rwkv_metal.adapter().close(h_rf)
	}
	h_gf, err_gf := gpt2_metal.open_with_options(gpt2_dir, gpt2_metal.Open_Options{simulate_pipeline_fail = true}, context.allocator)
	testing.expect(t, err_gf == .None && h_gf != nil, "product gpt2 fallback intact")
	if h_gf != nil {
		b := gpt2_metal.adapter().info(h_gf).backend
		testing.expect(t, b == "accelerate" || b == "plain", "gpt2 product fallback backend is CPU")
		gpt2_metal.adapter().close(h_gf)
	}
}

// ---------- Test-only third adapter ("mock-third") for M4 ----------

@(private = "file")
MOCK_THIRD_ADAPTER :: "mock-third"
@(private = "file")
MOCK_THIRD_MAGIC :: "KNBWGHT1"
@(private = "file")
MOCK_THIRD_MIN_BYTES :: 128

@(private = "file")
Mock_Third_Handle :: struct {
	allocator:    runtime.Allocator,
	backend:      string,
	open_cbs:     u64,
	last_req_cbs: u64,
	total_cbs:    u64,
	gpu_ns:       u64,
	tok_blob:     []u8,
	tok:          bpe.Table,
}

@(private = "file")
mock_third_make_tok_blob :: proc(allocator: runtime.Allocator) -> []u8 {
	// Valid GPT-2 BPE vocab covering single-byte tokens so any UTF-8 text encodes cleanly.
	vocab_sb := strings.builder_make(0, 4096, allocator)
	defer strings.builder_destroy(&vocab_sb)
	strings.write_string(&vocab_sb, `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3`)
	// Map printable ASCII + Latin-1 byte-level BPE glyphs for all 256 byte values.
	bs := make([dynamic]int, 0, 256, allocator)
	cs := make([dynamic]int, 0, 256, allocator)
	defer { delete(bs); delete(cs) }
	for b in 33 ..= 126 { append(&bs, b); append(&cs, b) }
	for b in 161 ..= 172 { append(&bs, b); append(&cs, b) }
	for b in 174 ..= 255 { append(&bs, b); append(&cs, b) }
	extra := 0
	for b in 0 ..< 256 {
		found := false
		for x in bs { if x == b { found = true; break } }
		if !found {
			append(&bs, b)
			append(&cs, 256 + extra)
			extra += 1
		}
	}
	for i in 0 ..< 256 {
		r := rune(cs[i])
		strings.write_string(&vocab_sb, `,"`)
		switch r {
		case '"':  strings.write_string(&vocab_sb, `\"`)
		case '\\': strings.write_string(&vocab_sb, `\\`)
		case:      strings.write_rune(&vocab_sb, r)
		}
		fmt.sbprintf(&vocab_sb, `":%d`, 4 + i)
	}
	strings.write_byte(&vocab_sb, '}')
	merges := "#version: 0.2\n"
	blob, _ := bpe.parse_gpt2_files(transmute([]u8)strings.to_string(vocab_sb), transmute([]u8)merges, 260, allocator)
	return blob
}

@(private = "file")
mock_third_validate_dir :: proc(dir: string, allocator: runtime.Allocator) -> model.Error {
	wpath, _ := filepath.join({dir, "konbu.weights"}, allocator)
	defer delete(wpath, allocator)
	raw, rerr := os.read_entire_file_from_path(wpath, allocator)
	if rerr != nil {
		return .Not_Found
	}
	defer delete(raw, allocator)
	if len(raw) < MOCK_THIRD_MIN_BYTES {
		return .Bad_Format
	}
	if string(raw[0:8]) != MOCK_THIRD_MAGIC {
		return .Bad_Format
	}
	name_bytes := raw[16:48]
	n := 0
	for n < len(name_bytes) && name_bytes[n] != 0 {
		n += 1
	}
	if string(name_bytes[:n]) != MOCK_THIRD_ADAPTER {
		return .Wrong_Model
	}
	return .None
}

@(private = "file")
mock_third_open_impl :: proc(dir, backend: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	if verr := mock_third_validate_dir(dir, allocator); verr != .None {
		return nil, verr
	}
	h, aerr := new(Mock_Third_Handle, allocator)
	if aerr != nil || h == nil {
		return nil, .Memory
	}
	h.allocator = allocator
	h.backend = backend
	h.tok_blob = mock_third_make_tok_blob(allocator)
	tok, tok_ok := bpe.open_from_bytes(h.tok_blob)
	if !tok_ok {
		delete(h.tok_blob, allocator)
		free(h, allocator)
		return nil, .Bad_Format
	}
	h.tok = tok
	return model.Handle(h), .None
}

@(private = "file")
mock_third_open_acc :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	return mock_third_open_impl(dir, "accelerate", allocator)
}
@(private = "file")
mock_third_open_plain :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	return mock_third_open_impl(dir, "plain", allocator)
}
@(private = "file")
mock_third_open_metal :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	return mock_third_open_impl(dir, "metal", allocator)
}

@(private = "file")
mock_third_close :: proc(h: model.Handle) {
	if h == nil { return }
	m := (^Mock_Third_Handle)(h)
	al := m.allocator
	delete(m.tok_blob, al)
	free(m, al)
}

@(private = "file")
mock_third_info :: proc(h: model.Handle) -> model.Info {
	if h == nil { return {} }
	m := (^Mock_Third_Handle)(h)
	return model.Info{
		name             = "tiny-third",
		max_tokens       = 256,
		weights_bytes    = MOCK_THIRD_MIN_BYTES,
		backend          = m.backend,
		rank_deadline_ms = 60,
	}
}

@(private = "file")
mock_third_fits :: proc(h: model.Handle, r: model.Request) -> bool {
	if h == nil { return false }
	max_c := 0
	for c in r.candidates {
		if len(c) > max_c { max_c = len(c) }
	}
	return len(r.reading) > 0 && len(r.reading) + max_c <= 240
}

@(private = "file")
mock_third_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	if h == nil || len(r.candidates) == 0 || len(out) < len(r.candidates) {
		return .Failed
	}
	if !mock_third_fits(h, r) {
		return .Failed
	}
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return .Cancelled
	}
	if r.deadline._nsec != 0 && time.tick_now()._nsec >= r.deadline._nsec {
		return .Deadline
	}
	m := (^Mock_Third_Handle)(h)
	for cand, i in r.candidates {
		// Deterministic hash-based negative log-prob independent of candidate order.
		acc := u32(17)
		for b in transmute([]u8)r.left { acc = acc * 31 + u32(b) }
		for b in transmute([]u8)r.reading { acc = acc * 31 + u32(b) }
		for b in transmute([]u8)cand { acc = acc * 31 + u32(b) }
		lp := -0.5 - f32(acc % 1000) / 500.0
		out[i] = model.Score{log_prob = lp, diverge_at = -1}
	}
	if m.backend == "metal" {
		m.last_req_cbs = 1
		m.total_cbs += 1
		m.gpu_ns += 100_000
	}
	return .Done
}

@(private = "file")
mock_third_adapter :: proc(kind: Backend_Kind) -> model.Adapter {
	open_fn := mock_third_open_plain
	switch kind {
	case .Metal, .Metal_Keep_Awake: open_fn = mock_third_open_metal
	case .Accelerate:               open_fn = mock_third_open_acc
	case .Plain:                    open_fn = mock_third_open_plain
	}
	return model.Adapter{
		name             = MOCK_THIRD_ADAPTER,
		rank_deadline_ms = 60,
		open             = open_fn,
		close            = mock_third_close,
		info             = mock_third_info,
		score            = mock_third_score,
		fits             = mock_third_fits,
	}
}

@(private = "file")
mock_third_convert :: proc(input: model_fetch.Convert_Input, allocator: runtime.Allocator) -> (model_fetch.Convert_Stats, string, bool) {
	sf, ok := model_fetch.find_staged_file(input.entry, input.staged_paths, "model.safetensors")
	if !ok {
		return {}, strings.clone("missing safetensors", allocator), false
	}
	raw, rerr := os.read_entire_file_from_path(sf, allocator)
	if rerr != nil {
		return {}, strings.clone("read safetensors failed", allocator), false
	}
	defer delete(raw, allocator)
	out := make([]u8, MOCK_THIRD_MIN_BYTES, allocator)
	defer delete(out, allocator)
	copy(out[0:8], MOCK_THIRD_MAGIC)
	copy(out[16:16 + len(MOCK_THIRD_ADAPTER)], MOCK_THIRD_ADAPTER)
	if os.write_entire_file(input.out_weights_path, out) != nil {
		return {}, strings.clone("write weights failed", allocator), false
	}
	return model_fetch.Convert_Stats{
		rounded_values   = 0,
		rounded_engram   = 0,
		rounded_matrices = 0,
		total_tensors    = 1,
		file_bytes       = u64(len(out)),
	}, "", true
}

@(private = "file")
mock_third_open_backend :: proc(
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options,
	allocator: runtime.Allocator,
) -> (ad: model.Adapter, h: model.Handle, err: model.Error) {
	if (kind == .Metal || kind == .Metal_Keep_Awake) && (opts.simulate_missing_device || opts.simulate_pipeline_fail) {
		ad = mock_third_adapter(.Accelerate)
		h, err = ad.open(model_dir, allocator)
		return
	}
	ad = mock_third_adapter(kind)
	h, err = ad.open(model_dir, allocator)
	return
}

@(private = "file")
mock_third_parity_fwd :: proc(s: ^Parity_Session, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	_ = reuse_cache
	if s == nil || len(tokens) == 0 || len(out_logits) < s.vocab_size {
		return false
	}
	for i in 0 ..< s.vocab_size {
		out_logits[i] = -1.0
	}
	idx := int(tokens[len(tokens) - 1]) % s.vocab_size
	out_logits[idx] = 2.0
	return true
}

@(private = "file")
mock_third_parity_close :: proc(s: ^Parity_Session) {
	if s == nil || s.userdata == nil { return }
	mock_third_close(model.Handle(s.userdata))
	s^ = {}
}

@(private = "file")
mock_third_open_parity :: proc(
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options,
	allocator: runtime.Allocator,
) -> (sess: Parity_Session, err_msg: string, ok: bool) {
	ad, h, err := mock_third_open_backend(kind, model_dir, opts, allocator)
	if err != .None || h == nil {
		return {}, fmt.aprintf("mock-third open failed: %v", err, allocator = allocator), false
	}
	m := (^Mock_Third_Handle)(h)
	return Parity_Session{
		userdata    = rawptr(m),
		tok         = &m.tok,
		vocab_size  = 260,
		backend     = ad.info(h).backend,
		forward_raw = mock_third_parity_fwd,
		close       = mock_third_parity_close,
	}, "", true
}

@(private = "file")
mock_third_tok_close :: proc(s: ^Tokenizer_Session) {
	if s == nil || s.userdata == nil { return }
	mock_third_close(model.Handle(s.userdata))
	s^ = {}
}

@(private = "file")
mock_third_open_tokenizer :: proc(model_dir: string, allocator: runtime.Allocator) -> (sess: Tokenizer_Session, err_msg: string, ok: bool) {
	h, err := mock_third_open_plain(model_dir, allocator)
	if err != .None || h == nil {
		return {}, fmt.aprintf("mock-third tok open failed: %v", err, allocator = allocator), false
	}
	m := (^Mock_Third_Handle)(h)
	return Tokenizer_Session{
		userdata = rawptr(m),
		tok      = &m.tok,
		max_seq  = 256,
		close    = mock_third_tok_close,
	}, "", true
}

@(private = "file")
mock_third_encode_shape :: proc(ts: ^Tokenizer_Session, req: model.Request, prompt_out: []u32) -> (Request_Shape, bool) {
	if ts == nil || ts.tok == nil || len(req.candidates) == 0 {
		return {}, false
	}
	n, ok := bpe.encode(ts.tok, req.reading, prompt_out)
	if !ok || n == 0 {
		return {}, false
	}
	max_depth := 0
	total_nodes := 0
	toks: [256]u32
	for c in req.candidates {
		cn, cok := bpe.encode(ts.tok, c, toks[:])
		if !cok { return {}, false }
		if cn > max_depth { max_depth = cn }
		total_nodes += cn
	}
	return Request_Shape{
		prompt_tokens = n,
		trie_nodes    = total_nodes,
		trie_depth    = max_depth,
	}, true
}

@(private = "file")
mock_third_zc :: proc(h: model.Handle) -> bool { _ = h; return true }
@(private = "file")
mock_third_cbs :: proc(h: model.Handle) -> u64 { return (^Mock_Third_Handle)(h).total_cbs if h != nil else 0 }
@(private = "file")
mock_third_last_cbs :: proc(h: model.Handle) -> u64 { return (^Mock_Third_Handle)(h).last_req_cbs if h != nil else 0 }
@(private = "file")
mock_third_gpu_ns :: proc(h: model.Handle) -> u64 { return (^Mock_Third_Handle)(h).gpu_ns if h != nil else 0 }

@(private = "file")
mock_third_binding :: proc() -> Adapter_Binding {
	return Adapter_Binding{
		adapter                      = MOCK_THIRD_ADAPTER,
		convert                      = mock_third_convert,
		slow_plain_cpu               = false,
		open_backend                 = mock_third_open_backend,
		open_parity                  = mock_third_open_parity,
		open_tokenizer               = mock_third_open_tokenizer,
		encode_request_shape         = mock_third_encode_shape,
		weights_zero_copy            = mock_third_zc,
		command_buffers_submitted    = mock_third_cbs,
		last_request_command_buffers = mock_third_last_cbs,
		total_gpu_ns                 = mock_third_gpu_ns,
		extra_conformance            = nil,
	}
}

// M4: Unknown adapter is refused everywhere; adding a third binding in a test
// exercises shared fetch, conformance, parity-eval, tokenize, and benchmark
// without changing any shared code; `all` comes from models/models.json.
@(test)
test_m4_registry_unknown_adapter_and_third_binding :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-m4-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	// 1. Real manifest `all` names come from models/models.json.
	real_names, real_ok := resolve_target_models("all", "models/models.json")
	testing.expect(t, real_ok && len(real_names) >= 2, "resolve real manifest models")
	if real_ok {
		testing.expect_value(t, real_names[0], "zenz-v3.5-xsmall")
		testing.expect_value(t, real_names[1], "nagamochi-v1-stage2")
		destroy_string_slice(real_names)
	}

	// 2. Prepare synthetic repo + 3rd-adapter manifest.
	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp_dir, "models.json"}, context.allocator)
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	prompts_path, _ := filepath.join({tmp_dir, "prompts.txt"}, context.allocator)
	tok_out, _ := filepath.join({tmp_dir, "tok_out.txt"}, context.allocator)
	parity_out, _ := filepath.join({tmp_dir, "parity_out.bin"}, context.allocator)
	bench_out, _ := filepath.join({tmp_dir, "bench_out.json"}, context.allocator)
	defer {
		delete(repo_dir); delete(out_dir); delete(manifest_path); delete(sf_path)
		delete(prompts_path); delete(tok_out); delete(parity_out); delete(bench_out)
	}
	testing.expect(t, mkdir_p(repo_dir) && mkdir_p(out_dir), "mkdir test dirs")

	payload := "third-adapter-source-weights"
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)payload) == nil, "write third payload")
	p_sha := sha256_hex(transmute([]u8)payload)
	defer delete(p_sha)

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"tiny-third","adapter":"mock-third","repository":"test/third","revision":"rev1","licence":"MIT","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}}]}}]}}`,
		len(payload), p_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write third manifest")
	testing.expect(t, os.write_entire_file(prompts_path, transmute([]u8)string("abc\nxyz\n")) == nil, "write prompts")

	enc_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(enc_repo)
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	// 3. Built-in default registry refuses the unknown "mock-third" adapter in fetch!
	default_reg := default_adapters()
	_, found_unk := find_adapter(default_reg, MOCK_THIRD_ADAPTER)
	testing.expect(t, !found_unk, "mock-third not in default registry")
	rc_unk_fetch := run_fetch_with_bindings(default_reg, "all", Fetch_Options{
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	testing.expect(t, rc_unk_fetch != 0, "default registry refuses unknown adapter in fetch")

	// 4. Add mock-third to a test registry slice — zero changes to shared code!
	extended := [3]Adapter_Binding{
		default_reg[0],
		default_reg[1],
		mock_third_binding(),
	}

	// Shared fetch with `all` resolved from manifest.
	rc_fetch := run_fetch_with_bindings(extended[:], "all", Fetch_Options{
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	testing.expect_value(t, rc_fetch, 0)

	// Default registry must refuse the installed mock-third weights across conformance, parity, tokenize, bench!
	testing.expect(t, run_conformance_with_bindings(default_reg, "tiny-third", out_dir, 5) != 0, "default refuses unknown in conformance")
	testing.expect(t, run_parity_eval_with_bindings(default_reg, "tiny-third", out_dir, .Accelerate, false, prompts_path, parity_out) != 0, "default refuses unknown in parity")
	testing.expect(t, run_tokenize_with_bindings(default_reg, "tiny-third", out_dir, prompts_path, tok_out) != 0, "default refuses unknown in tokenize")
	testing.expect(t, run_bench_with_bindings(default_reg, "tiny-third", Bench_Config{
		dir = out_dir, out_json = bench_out, workload_mode = .Legacy, alternating_reps = 1, sleep_scale = 0.0,
	}) != 0, "default refuses unknown in bench")

	// Extended registry succeeds across EVERY shared CLI path with zero shared-code edits!
	testing.expect_value(t, run_conformance_with_bindings(extended[:], "tiny-third", out_dir, 5), 0)
	testing.expect_value(t, run_tokenize_with_bindings(extended[:], "tiny-third", out_dir, prompts_path, tok_out), 0)
	testing.expect(t, os.exists(tok_out), "tokenize wrote output")

	testing.expect_value(t, run_parity_eval_with_bindings(extended[:], "tiny-third", out_dir, .Metal, false, prompts_path, parity_out), 0)
	testing.expect(t, os.exists(parity_out), "parity-eval wrote output")
	// Simulated fallback is still rejected for the third binding too!
	testing.expect(t, run_parity_eval_with_bindings(
		extended[:], "tiny-third", out_dir, .Metal, false, prompts_path, parity_out,
		Open_Backend_Options{simulate_missing_device = true},
	) != 0, "third binding metal fallback rejected in parity")

	// Shared alternating dual-workload benchmark runs cleanly on third binding!
	testing.expect_value(t, run_bench_with_bindings(extended[:], "tiny-third", Bench_Config{
		dir                  = out_dir,
		out_json             = bench_out,
		typing_workload_path = DEFAULT_TYPING_WORKLOAD_PATH,
		workload_mode        = .All,
		alternating_reps     = 2,
		sleep_scale          = 0.0,
		enforce_typing_shape = false,
	}), 0)
	testing.expect(t, os.exists(bench_out), "bench wrote JSON report")

	// Verify generated JSON parses cleanly and contains both workloads + alternating_order.
	jdata, jread_err := os.read_entire_file_from_path(bench_out, context.allocator)
	testing.expect(t, jread_err == nil, "read bench JSON")
	defer delete(jdata)
	jval, jperr := json.parse(jdata)
	testing.expect(t, jperr == .None, "bench JSON valid")
	if jperr == .None {
		defer json.destroy_value(jval)
		root := jval.(json.Object)
		testing.expect_value(t, string(root["adapter"].(json.String)), MOCK_THIRD_ADAPTER)
		warr := root["workloads"].(json.Array)
		testing.expect_value(t, len(warr), 2)
		testing.expect_value(t, string(warr[0].(json.Object)["name"].(json.String)), "legacy_27")
		testing.expect_value(t, string(warr[1].(json.Object)["name"].(json.String)), "typing_replay")
		ord := warr[1].(json.Object)["alternating_order"].(json.Array)
		testing.expect_value(t, len(ord), 7)
		testing.expect_value(t, string(ord[0].(json.String)), "metal")
		testing.expect_value(t, string(ord[2].(json.String)), "accelerate")
		testing.expect_value(t, string(ord[3].(json.String)), "accelerate")
		testing.expect_value(t, string(ord[5].(json.String)), "metal")
		testing.expect_value(t, string(ord[6].(json.String)), "plain")
	}
}

// M3: Legacy 27-request workload retained, fixed typing workload from eval/typing.tsv
// loads cleanly, alternating order reverses across repetitions, and Design 8.6 rule works.
@(test)
test_m3_workloads_alternating_and_decision_rule :: proc(t: ^testing.T) {
	// 1. Original 27 requests preserved intact.
	leg := build_legacy_workload()
	defer destroy_bench_workload(&leg)
	testing.expect_value(t, len(leg.keys), 27)
	for k in leg.keys {
		testing.expect_value(t, k.cand_count, model.MAX_CANDIDATES)
	}

	// 2. Fixed typing workload from eval/typing.tsv loads cleanly with 16 candidates per request.
	tw, tw_ok := load_typing_workload(DEFAULT_TYPING_WORKLOAD_PATH)
	testing.expect(t, tw_ok, "load models/bench_typing_workload.json")
	defer destroy_bench_workload(&tw)
	testing.expect(t, len(tw.keys) >= 24, "typing workload has at least 24 requests")
	for k in tw.keys {
		testing.expect_value(t, k.cand_count, model.MAX_CANDIDATES)
		testing.expect(t, len(k.reading) > 0, "non-empty reading")
	}

	// 3. Alternating schedule reverses on odd repetitions.
	base := [3]Backend_Kind{.Metal, .Metal_Keep_Awake, .Accelerate}
	sched := build_alternating_order(base[:], 2)
	defer delete(sched)
	testing.expect_value(t, len(sched), 6)
	testing.expect_value(t, sched[0], Backend_Kind.Metal)
	testing.expect_value(t, sched[1], Backend_Kind.Metal_Keep_Awake)
	testing.expect_value(t, sched[2], Backend_Kind.Accelerate)
	testing.expect_value(t, sched[3], Backend_Kind.Accelerate)
	testing.expect_value(t, sched[4], Backend_Kind.Metal_Keep_Awake)
	testing.expect_value(t, sched[5], Backend_Kind.Metal)

	// 4. Design 8.6 decision rules (10% p95 margin, 20% keep-awake threshold, energy tiebreak).
	mk_rep :: proc(name: string, p95: f64, cpu_e: f64) -> Backend_Report {
		return Backend_Report{
			name                 = name,
			spacing_120ms        = Bench_Stats{n = 28, p50 = p95 * 0.7, p95 = p95},
			cpu_energy_mj_per_1k = cpu_e,
		}
	}

	d1 := decide_design_8_6(mk_rep("metal", 10.0, 700), mk_rep("metal+keep_awake", 9.0, 900), mk_rep("accelerate", 25.0, 30000))
	defer delete(d1.reason)
	testing.expect_value(t, d1.winner, "metal")
	testing.expect(t, !d1.keep_awake_ship, "10% improvement does not ship keep-awake")

	d2 := decide_design_8_6(mk_rep("metal", 10.0, 700), mk_rep("metal+keep_awake", 7.5, 900), mk_rep("accelerate", 25.0, 30000))
	defer delete(d2.reason)
	testing.expect_value(t, d2.winner, "metal+keep_awake")
	testing.expect(t, d2.keep_awake_ship, "25% improvement ships keep-awake")

	d3 := decide_design_8_6(mk_rep("metal", 30.0, 700), mk_rep("metal+keep_awake", 29.0, 900), mk_rep("accelerate", 15.0, 30000))
	defer delete(d3.reason)
	testing.expect_value(t, d3.winner, "accelerate")

	d4 := decide_design_8_6(mk_rep("metal", 10.5, 700), mk_rep("metal+keep_awake", 10.4, 900), mk_rep("accelerate", 10.0, 30000))
	defer delete(d4.reason)
	testing.expect_value(t, d4.winner, "metal")
}

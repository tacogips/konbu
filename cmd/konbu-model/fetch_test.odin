#+test
package konbu_model

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

import "konbu:model"
import "konbu:model/bpe"
import model_fetch "konbu:model/fetch"
import "konbu:model/rwkv"
import rwkv_metal "konbu:model/rwkv/metal"
import "konbu:model/zenz"
import zenz_metal "konbu:model/zenz/metal"

@(private = "file")
tiny_test_cfg :: proc() -> zenz.Model_Config {
	return zenz.Model_Config{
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
}

@(private)
sha256_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
	hx := hex.encode(digest[:], allocator)
	defer delete(hx, allocator)
	return strings.to_lower(string(hx), allocator)
}

@(private)
write_mini_safetensors :: proc(path: string, cfg: zenz.Model_Config, allocator := context.allocator) -> bool {
	H := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	S := u64(cfg.num_streams)
	KV := u64(cfg.num_kv_heads * cfg.head_dim)
	EW := u64(cfg.engram_dims[0] + cfg.engram_dims[1] + cfg.engram_dims[2])
	GW := u64(cfg.engram_gate_width)

	Spec :: struct { name: string, numel: u64 }
	specs := make([dynamic]Spec, 0, 64, allocator)
	defer {
		for s in specs { delete(s.name, allocator) }
		delete(specs)
	}
	add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64) {
		append(specs, Spec{name = name, numel = numel})
	}
	add(&specs, strings.clone("embed_tokens.weight", allocator), u64(cfg.vocab_size) * H)
	add(&specs, strings.clone("norm.weight", allocator), H)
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
		add(&specs, fmt.aprintf("layers.%d.input_layernorm.weight", l, allocator = allocator), H)
		add(&specs, fmt.aprintf("layers.%d.post_attention_layernorm.weight", l, allocator = allocator), H)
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
	for i in 0 ..< len(data) {
		data[i] = 0x3C00 // BF16 0.0078125
	}

	hb := strings.builder_make(0, 4096, allocator)
	defer strings.builder_destroy(&hb)
	strings.write_byte(&hb, '{')
	cur := u64(0)
	for s, idx in specs {
		if idx > 0 { strings.write_byte(&hb, ',') }
		fmt.sbprintf(&hb, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, s.name, s.numel, cur * 2, (cur + s.numel) * 2)
		cur += s.numel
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
test_fetch_atomic_and_error_cases :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-fetch-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_ok, _ := filepath.join({tmp_dir, "manifest_ok.json"}, context.allocator)
	manifest_bad_hash, _ := filepath.join({tmp_dir, "manifest_bad_hash.json"}, context.allocator)
	manifest_cut, _ := filepath.join({tmp_dir, "manifest_cut.json"}, context.allocator)
	defer {
		delete(repo_dir)
		delete(out_dir)
		delete(manifest_ok)
		delete(manifest_bad_hash)
		delete(manifest_cut)
	}
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	cfg := tiny_test_cfg()
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	vocab_path, _ := filepath.join({repo_dir, "vocab.json"}, context.allocator)
	merges_path, _ := filepath.join({repo_dir, "merges.txt"}, context.allocator)
	defer {
		delete(sf_path)
		delete(vocab_path)
		delete(merges_path)
	}

	testing.expect(t, write_mini_safetensors(sf_path, cfg), "write mini safetensors")
	vocab_str := `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7,"e":8,"f":9,"g":10,"h":11}`
	merges_str := "#version: 0.2\n"
	testing.expect(t, os.write_entire_file(vocab_path, transmute([]u8)vocab_str) == nil, "write vocab")
	testing.expect(t, os.write_entire_file(merges_path, transmute([]u8)merges_str) == nil, "write merges")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	sf_sha := sha256_hex(sf_bytes)
	vocab_sha := sha256_hex(transmute([]u8)vocab_str)
	merges_sha := sha256_hex(transmute([]u8)merges_str)
	defer {
		delete(sf_sha)
		delete(vocab_sha)
		delete(merges_sha)
	}

	write_manifest :: proc(path: string, sf_size: int, sf_hash, v_size_str, v_hash, m_size_str, m_hash: string) -> bool {
		content := fmt.aprintf(
			`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"test","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"vocab.json","size":%s,"sha256":"%s"}},{{"name":"merges.txt","size":%s,"sha256":"%s"}}]}}]}}`,
			sf_size, sf_hash, v_size_str, v_hash, m_size_str, m_hash,
		)
		defer delete(content)
		return os.write_entire_file(path, transmute([]u8)content) == nil
	}

	vsz := fmt.aprintf("%d", len(vocab_str))
	msz := fmt.aprintf("%d", len(merges_str))
	defer { delete(vsz); delete(msz) }

	testing.expect(t, write_manifest(manifest_ok, len(sf_bytes), sf_sha, vsz, vocab_sha, msz, merges_sha), "write manifest ok")
	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	testing.expect(t, write_manifest(manifest_bad_hash, len(sf_bytes), bad_sha, vsz, vocab_sha, msz, merges_sha), "write manifest bad hash")
	testing.expect(t, write_manifest(manifest_cut, len(sf_bytes) + 100, sf_sha, vsz, vocab_sha, msz, merges_sha), "write manifest cut")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	final_w, _ := filepath.join({out_dir, "tiny-zenz", "konbu.weights"}, context.allocator)
	defer delete(final_w)

	// 1. Wrong hash fails and leaves NO konbu.weights behind.
	r1 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_bad_hash,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(r1.err_msg)
	testing.expect(t, !r1.ok, "wrong hash must fail")
	testing.expect(t, !os.exists(final_w), "no half-made model after wrong hash")

	// 2. Cut file (wrong size) fails and leaves NO konbu.weights behind.
	r2 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_cut,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(r2.err_msg)
	testing.expect(t, !r2.ok, "cut file must fail")
	testing.expect(t, !os.exists(final_w), "no half-made model after cut file")

	// 3. Valid fetch succeeds and produces valid konbu.weights.
	r3 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_ok,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(r3.err_msg)
	testing.expect(t, r3.ok, r3.err_msg)
	testing.expect(t, os.exists(final_w), "konbu.weights created")
	testing.expect(t, r3.stats.total_tensors > 0, "tensors converted")

	// 4. Subsequent failed fetch (e.g. bad hash or missing source) leaves the existing valid model usable!
	encoded_tmp, _ := strings.replace_all(tmp_dir, " ", "%20", context.allocator)
	defer delete(encoded_tmp)
	bad_url := fmt.aprintf("file://%s/nonexistent", encoded_tmp)
	defer delete(bad_url)
	r4 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_bad_hash,
		base_url        = bad_url,
		config_override = &cfg,
	})
	defer delete(r4.err_msg)
	testing.expect(t, !r4.ok, "failed re-fetch must fail")
	model_dir, _ := filepath.join({out_dir, "tiny-zenz"}, context.allocator)
	defer delete(model_dir)
	w, werr := zenz.open_weights(model_dir, context.allocator)
	testing.expect(t, werr == .None, "existing valid model stays usable after failed re-fetch")
	zenz.close_weights(&w)
}

@(private)
write_mini_rwkv_safetensors :: proc(path: string, cfg: rwkv.Model_Config, allocator := context.allocator) -> bool {
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	Rw := u64(cfg.decay_lora)
	Ra := u64(cfg.a_lora)
	Rv := u64(cfg.v_lora)
	Rg := u64(cfg.g_lora)

	Spec :: struct { name: string, numel: u64 }
	specs := make([dynamic]Spec, 0, 128, allocator)
	defer {
		for s in specs { delete(s.name, allocator) }
		delete(specs)
	}
	add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64) {
		append(specs, Spec{name = name, numel = numel})
	}
	add(&specs, strings.clone("rwkv7.emb.weight", allocator), V * C)
	add(&specs, strings.clone("rwkv7.blocks.0.ln0.weight", allocator), C)
	add(&specs, strings.clone("rwkv7.blocks.0.ln0.bias", allocator), C)
	add(&specs, strings.clone("rwkv7.ln_out.weight", allocator), C)
	add(&specs, strings.clone("rwkv7.ln_out.bias", allocator), C)
	add(&specs, strings.clone("head.weight", allocator), V * C)
	for l in 0 ..< int(cfg.num_layers) {
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln1.weight", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln1.bias", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln2.weight", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln2.bias", l, allocator = allocator), C)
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
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.k_k", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.k_a", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.r_k", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.receptance.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.key.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.value.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.output.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.ln_x.weight", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.ln_x.bias", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.x_k", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.key.weight", l, allocator = allocator), I * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.value.weight", l, allocator = allocator), C * I)
	}

	total := u64(0)
	for s in specs { total += s.numel }
	data := make([]u16, int(total), allocator)
	defer delete(data, allocator)
	for i in 0 ..< len(data) { data[i] = 0x3C00 }

	hb := strings.builder_make(0, 4096, allocator)
	defer strings.builder_destroy(&hb)
	strings.write_byte(&hb, '{')
	cur := u64(0)
	for s, idx in specs {
		if idx > 0 { strings.write_byte(&hb, ',') }
		fmt.sbprintf(&hb, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, s.name, s.numel, cur * 2, (cur + s.numel) * 2)
		cur += s.numel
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
test_fetch_rwkv_tokenizer_json :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-fetch-rwkv-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp_dir, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(out_dir); delete(manifest_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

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

	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	tok_path, _ := filepath.join({repo_dir, "tokenizer.json"}, context.allocator)
	defer { delete(sf_path); delete(tok_path) }

	testing.expect(t, write_mini_rwkv_safetensors(sf_path, cfg), "write mini rwkv sf")
	tok_str := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`
	testing.expect(t, os.write_entire_file(tok_path, transmute([]u8)tok_str) == nil, "write tokenizer.json")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	sf_sha := sha256_hex(sf_bytes)
	tok_sha := sha256_hex(transmute([]u8)tok_str)
	defer { delete(sf_sha); delete(tok_sha) }

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"tiny-rwkv","adapter":"rwkv7","repository":"test/rwkv","revision":"rev1","licence":"Apache-2.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), sf_sha, len(tok_str), tok_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name      = "tiny-rwkv",
		out_dir         = out_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(res.err_msg)
	testing.expect(t, res.ok, res.err_msg)
	testing.expect(t, res.stats.total_tensors > 0, "converted rwkv tensors")

	model_dir, _ := filepath.join({out_dir, "tiny-rwkv"}, context.allocator)
	defer delete(model_dir)
	w, werr := rwkv.open_weights(model_dir, context.allocator)
	testing.expect(t, werr == .None, "open converted rwkv weights")
	defer rwkv.close_weights(&w)

	ad_name, ad_ok := detect_weights_adapter(model_dir)
	defer delete(ad_name)
	testing.expect(t, ad_ok && ad_name == rwkv.ADAPTER_NAME, "detect rwkv7 adapter")

	// LL8(b): fetched RWKV weights must open cleanly with the default Metal backend.
	when ODIN_OS == .Darwin {
		hm, merr := rwkv_metal.adapter().open(model_dir, context.allocator)
		testing.expect_value(t, merr, model.Error.None)
		if merr == .None {
			rwkv_metal.adapter().close(hm)
		}
	}
}

@(test)
test_ll8b_fetched_zenz_opens_default_metal_and_no_f16_rejected :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-fetch-ll8b-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp_dir, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(out_dir); delete(manifest_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	cfg := tiny_test_cfg()
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	vocab_path, _ := filepath.join({repo_dir, "vocab.json"}, context.allocator)
	merges_path, _ := filepath.join({repo_dir, "merges.txt"}, context.allocator)
	defer { delete(sf_path); delete(vocab_path); delete(merges_path) }

	testing.expect(t, write_mini_safetensors(sf_path, cfg), "write mini sf")
	vocab_str := `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7,"e":8,"f":9,"g":10,"h":11}`
	merges_str := "#version: 0.2\n"
	testing.expect(t, os.write_entire_file(vocab_path, transmute([]u8)vocab_str) == nil, "write vocab")
	testing.expect(t, os.write_entire_file(merges_path, transmute([]u8)merges_str) == nil, "write merges")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	sf_sha := sha256_hex(sf_bytes)
	v_sha := sha256_hex(transmute([]u8)vocab_str)
	m_sha := sha256_hex(transmute([]u8)merges_str)
	defer { delete(sf_sha); delete(v_sha); delete(m_sha) }

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"test","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"vocab.json","size":%d,"sha256":"%s"}},{{"name":"merges.txt","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), sf_sha, len(vocab_str), v_sha, len(merges_str), m_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// 1. File installed by fetch_model MUST open with default Metal backend.
	res := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(res.err_msg)
	testing.expect(t, res.ok, res.err_msg)

	model_dir, _ := filepath.join({out_dir, "tiny-zenz"}, context.allocator)
	defer delete(model_dir)
	testing.expect(t, model_fetch.model_installed(out_dir, "tiny-zenz", zenz.ADAPTER_NAME), "fetched zenz reports installed")
	when ODIN_OS == .Darwin {
		hm, merr := zenz_metal.adapter().open(model_dir, context.allocator)
		testing.expect_value(t, merr, model.Error.None)
		if merr == .None {
			zenz_metal.adapter().close(hm)
		}
	}

	// 2. A zenz weights file converted without f16 matrices MUST be refused by Metal AND by model_installed.
	nof16_dir, _ := filepath.join({out_dir, "no-f16"}, context.allocator)
	nof16_w, _ := filepath.join({nof16_dir, "konbu.weights"}, context.allocator)
	defer { delete(nof16_dir); delete(nof16_w) }
	testing.expect(t, os.make_directory(nof16_dir) == nil, "mkdir no-f16")

	tok_blob, tok_ok := bpe.parse_gpt2_files(transmute([]u8)vocab_str, transmute([]u8)merges_str, int(cfg.vocab_size))
	testing.expect(t, tok_ok, "compile tok")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := zenz.convert_safetensors(sf_path, tok_blob, cfg, "no-f16", sha, nof16_w, false)
	defer delete(cmsg)
	testing.expect(t, cok, "convert without f16")

	testing.expect_value(t, zenz.inspect_weights(nof16_dir, true), model.Error.Bad_Format)
	testing.expect(t, !model_fetch.model_installed(out_dir, "no-f16", zenz.ADAPTER_NAME), "no-f16 zenz must not report installed")
	when ODIN_OS == .Darwin {
		hm_bad, err_bad := zenz_metal.adapter().open(nof16_dir, context.allocator)
		testing.expect_value(t, err_bad, model.Error.Bad_Format)
		if err_bad == .None {
			zenz_metal.adapter().close(hm_bad)
		}
	}
}

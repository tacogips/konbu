#+test
package konbu_model

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import gpt2_metal "konbu:model/gpt2/metal"

@(private)
sha256_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
	hx := hex.encode(digest[:], allocator)
	defer delete(hx, allocator)
	return strings.to_lower(string(hx), allocator)
}

@(private)
write_mini_gpt2_safetensors :: proc(path: string, vocab_size := u64(11), allocator := context.allocator) -> bool {
	C := u64(64)
	I := u64(128)
	V := vocab_size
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
	hdr_b := strings.builder_make(0, 2048, allocator)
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
	sf_buf := make([]u8, int(8 + hdr_len + cursor), allocator)
	defer delete(sf_buf, allocator)
	for b in 0 ..< 8 {
		sf_buf[b] = u8((hdr_len >> u64(b * 8)) & 0xFF)
	}
	copy(sf_buf[8 : 8 + hdr_len], hdr_str)
	return os.write_entire_file(path, sf_buf) == nil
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

	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	cfg_path, _ := filepath.join({repo_dir, "config.json"}, context.allocator)
	tok_path, _ := filepath.join({repo_dir, "tokenizer.json"}, context.allocator)
	defer {
		delete(sf_path)
		delete(cfg_path)
		delete(tok_path)
	}

	cfg_str := `{"vocab_size":11,"n_embd":64,"n_inner":128,"n_layer":1,"n_head":2,"n_positions":32,"layer_norm_epsilon":1e-5}`
	tok_str := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`

	testing.expect(t, write_mini_gpt2_safetensors(sf_path, 11), "write mini gpt2 safetensors")
	testing.expect(t, os.write_entire_file(cfg_path, transmute([]u8)cfg_str) == nil, "write config.json")
	testing.expect(t, os.write_entire_file(tok_path, transmute([]u8)tok_str) == nil, "write tokenizer.json")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	sf_sha := sha256_hex(sf_bytes)
	cfg_sha := sha256_hex(transmute([]u8)cfg_str)
	tok_sha := sha256_hex(transmute([]u8)tok_str)
	defer {
		delete(sf_sha)
		delete(cfg_sha)
		delete(tok_sha)
	}

	write_manifest :: proc(path: string, sf_size: int, sf_hash, c_size_str, c_hash, t_size_str, t_hash: string) -> bool {
		content := fmt.aprintf(
			`{{"models":[{{"name":"tiny-gpt2","adapter":"gpt2","repository":"test/tiny","revision":"rev1","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%s,"sha256":"%s"}},{{"name":"tokenizer.json","size":%s,"sha256":"%s"}}]}}]}}`,
			sf_size, sf_hash, c_size_str, c_hash, t_size_str, t_hash,
		)
		defer delete(content)
		return os.write_entire_file(path, transmute([]u8)content) == nil
	}

	csz := fmt.aprintf("%d", len(cfg_str))
	tsz := fmt.aprintf("%d", len(tok_str))
	defer { delete(csz); delete(tsz) }

	testing.expect(t, write_manifest(manifest_ok, len(sf_bytes), sf_sha, csz, cfg_sha, tsz, tok_sha), "write manifest ok")
	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	testing.expect(t, write_manifest(manifest_bad_hash, len(sf_bytes), bad_sha, csz, cfg_sha, tsz, tok_sha), "write manifest bad hash")
	testing.expect(t, write_manifest(manifest_cut, len(sf_bytes) + 100, sf_sha, csz, cfg_sha, tsz, tok_sha), "write manifest cut")

	encoded_repo, encoded_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if encoded_repo_owned {delete(encoded_repo)}
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	final_w, _ := filepath.join({out_dir, "tiny-gpt2", "konbu.weights"}, context.allocator)
	defer delete(final_w)

	// 1. Wrong hash fails and leaves NO konbu.weights behind.
	r1 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_bad_hash,
		base_url      = base_url,
	})
	defer delete(r1.err_msg)
	testing.expect(t, !r1.ok, "wrong hash must fail")
	testing.expect(t, !os.exists(final_w), "no half-made model after wrong hash")

	// 2. Cut file (wrong size) fails and leaves NO konbu.weights behind.
	r2 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_cut,
		base_url      = base_url,
	})
	defer delete(r2.err_msg)
	testing.expect(t, !r2.ok, "cut file must fail")
	testing.expect(t, !os.exists(final_w), "no half-made model after cut file")

	// 3. Valid fetch succeeds and produces valid konbu.weights that opens on CPU and default Metal.
	r3 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_ok,
		base_url      = base_url,
	})
	defer delete(r3.err_msg)
	testing.expect(t, r3.ok, r3.err_msg)
	testing.expect(t, os.exists(final_w), "konbu.weights created")
	testing.expect(t, r3.stats.total_tensors > 0, "tensors converted")

	model_dir, _ := filepath.join({out_dir, "tiny-gpt2"}, context.allocator)
	defer delete(model_dir)
	testing.expect(t, model_fetch.model_installed(out_dir, "tiny-gpt2", gpt2.ADAPTER_NAME), "fetched gpt2 reports installed")

	ad_name, ad_ok := detect_weights_adapter(model_dir)
	defer delete(ad_name)
	testing.expect(t, ad_ok && ad_name == gpt2.ADAPTER_NAME, "detect gpt2 adapter")

	when ODIN_OS == .Darwin {
		hm, merr := gpt2_metal.adapter().open(model_dir, context.allocator)
		testing.expect_value(t, merr, model.Error.None)
		if merr == .None {
			gpt2_metal.adapter().close(hm)
		}
	}

	// 4. Subsequent failed fetch (e.g. bad hash or missing source) leaves the existing valid model usable!
	encoded_tmp, encoded_tmp_owned := strings.replace_all(tmp_dir, " ", "%20", context.allocator)
	defer if encoded_tmp_owned {delete(encoded_tmp)}
	bad_url := fmt.aprintf("file://%s/nonexistent", encoded_tmp)
	defer delete(bad_url)
	r4 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_bad_hash,
		base_url      = bad_url,
	})
	defer delete(r4.err_msg)
	testing.expect(t, !r4.ok, "failed re-fetch must fail")
	w, werr := gpt2.open_weights(model_dir, context.allocator)
	testing.expect(t, werr == .None, "existing valid model stays usable after failed re-fetch")
	gpt2.close_weights(&w)
}

@(test)
test_classify_fetch_error_table :: proc(t: ^testing.T) {
	Case :: struct {
		msg:  string,
		want: string,
	}
	cases := [?]Case{
		{"download failed for config.json: curl exit 63: curl: (63) Maximum file size exceeded", "verify"},
		{"download failed for tokenizer.json: download exceeded expected size (100 bytes) for tokenizer.json", "verify"},
		{"size or SHA-256 mismatch for config.json", "verify"},
		{"download failed for config.json: curl exit 7: Failed to connect", "network"},
		{"download failed for tokenizer.json: curl exit 22: HTTP 404", "network"},
		{"download failed for config.json: download stalled (no data for 60000 ms) for config.json", "timeout"},
		{"download failed for tokenizer.json: curl exit 28: Operation timed out", "timeout"},
		{"download failed for model.safetensors: disk write failed for model.safetensors", "disk"},
		{"cannot create model directory /readonly/models/genmai-90M", "disk"},
		{"failed atomically renaming konbu.weights into /models/genmai-90M/konbu.weights", "disk"},
		{"invalid gpt2 config.json", "convert"},
		{"failed to compile tokenizer from tokenizer.json", "convert"},
		{"converted gpt2 weights failed metadata inspection: Bad_Format", "convert"},
		{"model \"missing\" not found in models/models.json", "not_found"},
		{"unsupported adapter \"bogus\" for foo", "not_found"},
		{"something unexpected", "unknown"},
	}
	for c in cases {
		got := classify_fetch_error(c.msg)
		testing.expectf(t, got == c.want, "classify_fetch_error(%q) = %q, want %q", c.msg, got, c.want)
	}
}

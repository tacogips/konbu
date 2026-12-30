#+test
package model_fetch

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/gpt2"
import "konbu:model/rwkv"
import "konbu:model/zenz"

@(private = "file")
tiny_cfg :: proc() -> zenz.Model_Config {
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

@(private = "file")
sha256_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
	hx := hex.encode(digest[:], allocator)
	defer delete(hx, allocator)
	return strings.to_lower(string(hx), allocator)
}

@(private = "file")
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
test_load_all_models_manifest :: proc(t: ^testing.T) {
	entries, ok := load_all_models("models/models.json", context.allocator)
	testing.expect(t, ok, "load models/models.json")
	if !ok {
		return
	}
	defer destroy_model_entries(entries, context.allocator)

	testing.expect(t, len(entries) >= 2, "at least 2 models in manifest")
	if len(entries) >= 2 {
		testing.expect_value(t, entries[0].name, "zenz-v3.5-xsmall")
		testing.expect(t, len(entries[0].licence) > 0, "zenz licence populated")
		testing.expect(t, total_download_size(entries[0]) > 60_000_000, "zenz download size > 60MB")
		u := source_url(entries[0], "", context.allocator)
		defer delete(u)
		testing.expect(t, strings.has_prefix(u, "https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall/resolve/"), "source_url")
	}
}

@(test)
test_progress_and_cancel :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-test-*", context.allocator)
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

	cfg := tiny_cfg()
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
		`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"CC-BY-SA-4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"vocab.json","size":%d,"sha256":"%s"}},{{"name":"merges.txt","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), sf_sha, len(vocab_str), v_sha, len(merges_str), m_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// 1. Pre-cancelled fetch exits immediately as cancelled and creates no konbu.weights.
	cancel_flag: u32 = 1
	res_c := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
		cancel          = &cancel_flag,
	})
	defer delete(res_c.err_msg)
	testing.expect(t, !res_c.ok && res_c.cancelled, "cancelled fetch reports cancelled")
	testing.expect(t, !model_installed(out_dir, "tiny-zenz", zenz.ADAPTER_NAME), "not installed after cancel")

	// 2. Full fetch with progress observer records stages through Done.
	Tracker :: struct {
		saw_download: bool,
		saw_verify:   bool,
		saw_convert:  bool,
		saw_done:     bool,
		last_frac:    f64,
		calls:        int,
	}
	tr: Tracker
	on_prog :: proc(p: Progress, user: rawptr) {
		tr := (^Tracker)(user)
		tr.calls += 1
		tr.last_frac = p.fraction
		#partial switch p.stage {
		case .Downloading: tr.saw_download = true
		case .Verifying:   tr.saw_verify = true
		case .Converting:  tr.saw_convert = true
		case .Done:        tr.saw_done = true
		}
	}
	sync.atomic_store_explicit(&cancel_flag, 0, .Release)
	res_ok := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
		cancel          = &cancel_flag,
		on_progress     = on_prog,
		progress_user   = &tr,
	})
	defer delete(res_ok.err_msg)
	testing.expect(t, res_ok.ok, res_ok.err_msg)
	testing.expect(t, tr.saw_download && tr.saw_verify && tr.saw_convert && tr.saw_done, "observed all stages")
	testing.expect(t, tr.last_frac == 1.0, "final fraction 1.0")
	testing.expect(t, model_installed(out_dir, "tiny-zenz", zenz.ADAPTER_NAME), "installed after fetch")
}

@(test)
test_unknown_adapter_and_custom_converter :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-ext-*", context.allocator)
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

	payload := "mock-third-weights-payload"
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	defer delete(sf_path)
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)payload) == nil, "write payload")
	p_sha := sha256_hex(transmute([]u8)payload)
	defer delete(p_sha)

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"tiny-third","adapter":"mock-third","repository":"test/third","revision":"rev1","licence":"MIT","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}}]}}]}}`,
		len(payload), p_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// 1. Default converters refuse unknown adapter explicitly.
	r_unk := fetch_model(Fetch_Options{
		model_name    = "tiny-third",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(r_unk.err_msg)
	testing.expect(t, !r_unk.ok, "unknown adapter refused")
	testing.expect(t, strings.contains(r_unk.err_msg, "unsupported adapter"), "diagnostic names unsupported adapter")

	// 2. Registering a third converter + inspector works with zero changes to shared fetch code.
	mock_convert :: proc(input: Convert_Input, allocator: runtime.Allocator) -> (Convert_Stats, string, bool) {
		sf, ok := find_staged_file(input.entry, input.staged_paths, "model.safetensors")
		if !ok {
			return {}, strings.clone("missing safetensors", allocator), false
		}
		raw, rerr := os.read_entire_file_from_path(sf, allocator)
		if rerr != nil {
			return {}, strings.clone("read failed", allocator), false
		}
		defer delete(raw, allocator)
		hdr := make([]u8, 64, allocator)
		defer delete(hdr, allocator)
		copy(hdr[0:8], "KNBWGHT1")
		copy(hdr[16:26], "mock-third")
		if os.write_entire_file(input.out_weights_path, hdr) != nil {
			return {}, strings.clone("write failed", allocator), false
		}
		return Convert_Stats{
			rounded_values   = 0,
			rounded_engram   = 0,
			rounded_matrices = 0,
			total_tensors    = 1,
			file_bytes       = u64(len(hdr)),
		}, "", true
	}

	mock_inspect :: proc(model_dir: string, allocator: runtime.Allocator) -> model.Error {
		wpath, jerr := filepath.join({model_dir, "konbu.weights"}, allocator)
		if jerr != nil { return .Memory }
		defer delete(wpath, allocator)
		raw, rerr := os.read_entire_file_from_path(wpath, allocator)
		if rerr != nil { return .Not_Found }
		defer delete(raw, allocator)
		if len(raw) < 64 || string(raw[0:8]) != "KNBWGHT1" {
			return .Bad_Format
		}
		if string(raw[16:26]) != "mock-third" {
			return .Wrong_Model
		}
		return .None
	}

	custom := [1]Converter_Entry{
		{adapter = "mock-third", convert = mock_convert, inspect = mock_inspect},
	}
	r_ok := fetch_model(Fetch_Options{
		model_name    = "tiny-third",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
		converters    = custom[:],
	})
	defer delete(r_ok.err_msg)
	testing.expect(t, r_ok.ok, r_ok.err_msg)
	testing.expect_value(t, r_ok.stats.total_tensors, 1)
	testing.expect(t, !model_installed(out_dir, "tiny-third", "mock-third"), "default converters reject unknown adapter in inspect_model")
	testing.expect(t, model_installed(out_dir, "tiny-third", "mock-third", context.allocator, custom[:]), "third adapter installed via custom inspector")
}

@(private = "file")
tiny_rwkv_cfg :: proc() -> rwkv.Model_Config {
	return rwkv.Model_Config{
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
}

@(private = "file")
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
test_lp16_lm6_model_installed_rejects_truncated_and_foreign :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-lp16-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	// Build intact tiny zenz and tiny rwkv konbu.weights files as ground truth.
	z_sf, _ := filepath.join({tmp_dir, "z.safetensors"}, context.allocator)
	r_sf, _ := filepath.join({tmp_dir, "r.safetensors"}, context.allocator)
	z_intact_dir, _ := filepath.join({tmp_dir, "z-intact"}, context.allocator)
	r_intact_dir, _ := filepath.join({tmp_dir, "r-intact"}, context.allocator)
	z_intact_w, _ := filepath.join({z_intact_dir, "konbu.weights"}, context.allocator)
	r_intact_w, _ := filepath.join({r_intact_dir, "konbu.weights"}, context.allocator)
	defer {
		delete(z_sf); delete(r_sf)
		delete(z_intact_dir); delete(r_intact_dir)
		delete(z_intact_w); delete(r_intact_w)
	}
	testing.expect(t, os.make_directory(z_intact_dir) == nil, "mkdir z-intact")
	testing.expect(t, os.make_directory(r_intact_dir) == nil, "mkdir r-intact")

	zcfg := tiny_cfg()
	rcfg := tiny_rwkv_cfg()
	testing.expect(t, write_mini_safetensors(z_sf, zcfg), "write z sf")
	testing.expect(t, write_mini_rwkv_safetensors(r_sf, rcfg), "write r sf")

	zv := `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7,"e":8,"f":9,"g":10,"h":11}`
	zm := "#version: 0.2\n"
	z_tok, ztok_ok := bpe.parse_gpt2_files(transmute([]u8)zv, transmute([]u8)zm, int(zcfg.vocab_size))
	testing.expect(t, ztok_ok, "z tok")
	defer delete(z_tok)

	rt := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`
	r_tok, rtok_ok := bpe.parse_tokenizer_json(transmute([]u8)rt, int(rcfg.vocab_size))
	testing.expect(t, rtok_ok, "r tok")
	defer delete(r_tok)

	sha: [32]u8
	_, zmsg, zok := zenz.convert_safetensors(z_sf, z_tok, zcfg, "z-intact", sha, z_intact_w, true)
	defer delete(zmsg)
	testing.expect(t, zok, "convert z intact")

	_, rmsg, rok := rwkv.convert_safetensors(r_sf, r_tok, rcfg, "r-intact", sha, r_intact_w)
	defer delete(rmsg)
	testing.expect(t, rok, "convert r intact")

	z_full, _ := os.read_entire_file_from_path(z_intact_w, context.allocator)
	r_full, _ := os.read_entire_file_from_path(r_intact_w, context.allocator)
	defer { delete(z_full); delete(r_full) }

	// Helper to write a named fixture and assert inspect_model agrees with actual adapter open.
	check_case :: proc(
		t: ^testing.T,
		root, name, adapter: string,
		data: []u8,
		create_file: bool,
		want_state: Install_State,
	) {
		dir, _ := filepath.join({root, name}, context.allocator)
		wpath, _ := filepath.join({dir, "konbu.weights"}, context.allocator)
		defer { delete(dir); delete(wpath) }
		if create_file {
			_ = os.make_directory(dir)
			testing.expect(t, os.write_entire_file(wpath, data) == nil, "write fixture")
		}
		got_state, got_err := inspect_model(root, name, adapter)
		testing.expect_value(t, got_state, want_state)
		testing.expect_value(t, model_installed(root, name, adapter), want_state == .Installed)

		if adapter == zenz.ADAPTER_NAME {
			w1, e1 := zenz.open_weights(dir, context.allocator)
			if e1 == .None { zenz.close_weights(&w1) }
			w2, e2 := zenz.open_f16_weights(dir, context.allocator)
			if e2 == .None { zenz.close_f16_weights(&w2) }
			open_ok := (e1 == .None && e2 == .None)
			testing.expect_value(t, open_ok, want_state == .Installed)
			if !open_ok { testing.expect(t, got_err != .None, "error reported for invalid zenz") }
		} else {
			wr, er := rwkv.open_weights(dir, context.allocator)
			if er == .None { rwkv.close_weights(&wr) }
			testing.expect_value(t, er == .None, want_state == .Installed)
			if er != .None { testing.expect(t, got_err != .None, "error reported for invalid rwkv") }
		}
	}

	// Matrix for zenz-hc4: missing, 47B, 48B, header-only 16KB, cut mid-section, wrong-version, foreign (rwkv), intact.
	check_case(t, tmp_dir, "z-missing", zenz.ADAPTER_NAME, nil, false, .Missing)
	check_case(t, tmp_dir, "z-47",      zenz.ADAPTER_NAME, z_full[:47], true, .Invalid)
	check_case(t, tmp_dir, "z-48",      zenz.ADAPTER_NAME, z_full[:48], true, .Invalid)
	check_case(t, tmp_dir, "z-hdr",     zenz.ADAPTER_NAME, z_full[:int(zenz.PAGE_SIZE)], true, .Invalid)
	check_case(t, tmp_dir, "z-cut",     zenz.ADAPTER_NAME, z_full[:len(z_full) - int(zenz.PAGE_SIZE)], true, .Invalid)
	check_case(t, tmp_dir, "z-foreign", zenz.ADAPTER_NAME, r_full, true, .Invalid)
	z_bad_ver := make([]u8, len(z_full))
	defer delete(z_bad_ver)
	copy(z_bad_ver, z_full)
	(^zenz.Weights_Header)(raw_data(z_bad_ver)).version = 99
	check_case(t, tmp_dir, "z-badver",  zenz.ADAPTER_NAME, z_bad_ver, true, .Invalid)
	z_bad_tok := make([]u8, len(z_full))
	defer delete(z_bad_tok)
	copy(z_bad_tok, z_full)
	z_tok_off := (^zenz.Weights_Header)(raw_data(z_bad_tok)).sections[zenz.SECTION_TOKENIZER].offset
	(^bpe.Header)(raw_data(z_bad_tok[z_tok_off:])).vocab_size = bpe.NO_TOKEN
	check_case(t, tmp_dir, "z-badtok",  zenz.ADAPTER_NAME, z_bad_tok, true, .Invalid)
	check_case(t, tmp_dir, "z-intact",  zenz.ADAPTER_NAME, z_full, false, .Installed)

	// Matrix for rwkv7: missing, 47B, 48B, header-only 16KB, cut mid-section, wrong-version, foreign (zenz), intact.
	check_case(t, tmp_dir, "r-missing", rwkv.ADAPTER_NAME, nil, false, .Missing)
	check_case(t, tmp_dir, "r-47",      rwkv.ADAPTER_NAME, r_full[:47], true, .Invalid)
	check_case(t, tmp_dir, "r-48",      rwkv.ADAPTER_NAME, r_full[:48], true, .Invalid)
	check_case(t, tmp_dir, "r-hdr",     rwkv.ADAPTER_NAME, r_full[:int(rwkv.PAGE_SIZE)], true, .Invalid)
	check_case(t, tmp_dir, "r-cut",     rwkv.ADAPTER_NAME, r_full[:len(r_full) - int(rwkv.PAGE_SIZE)], true, .Invalid)
	check_case(t, tmp_dir, "r-foreign", rwkv.ADAPTER_NAME, z_full, true, .Invalid)
	r_bad_ver := make([]u8, len(r_full))
	defer delete(r_bad_ver)
	copy(r_bad_ver, r_full)
	(^rwkv.Weights_Header)(raw_data(r_bad_ver)).version = 99
	check_case(t, tmp_dir, "r-badver",  rwkv.ADAPTER_NAME, r_bad_ver, true, .Invalid)
	r_bad_tok := make([]u8, len(r_full))
	defer delete(r_bad_tok)
	copy(r_bad_tok, r_full)
	r_tok_off := (^rwkv.Weights_Header)(raw_data(r_bad_tok)).sections[rwkv.SECTION_TOKENIZER].offset
	(^bpe.Header)(raw_data(r_bad_tok[r_tok_off:])).vocab_size = bpe.NO_TOKEN
	check_case(t, tmp_dir, "r-badtok",  rwkv.ADAPTER_NAME, r_bad_tok, true, .Invalid)
	check_case(t, tmp_dir, "r-intact",  rwkv.ADAPTER_NAME, r_full, false, .Installed)
}

@(test)
test_ll1_stale_staging_cleanup_and_ll7_verified_files_kept :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-ll1-ll7-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_bad_last, _ := filepath.join({tmp_dir, "manifest_bad_last.json"}, context.allocator)
	manifest_ok, _ := filepath.join({tmp_dir, "manifest_ok.json"}, context.allocator)
	defer { delete(repo_dir); delete(out_dir); delete(manifest_bad_last); delete(manifest_ok) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	cfg := tiny_cfg()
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

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	m_bad := fmt.aprintf(
		`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"CC-BY-SA-4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"vocab.json","size":%d,"sha256":"%s"}},{{"name":"merges.txt","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), sf_sha, len(vocab_str), v_sha, len(merges_str), bad_sha,
	)
	defer delete(m_bad)
	testing.expect(t, os.write_entire_file(manifest_bad_last, transmute([]u8)m_bad) == nil, "write manifest_bad_last")

	m_good := fmt.aprintf(
		`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"CC-BY-SA-4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"vocab.json","size":%d,"sha256":"%s"}},{{"name":"merges.txt","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), sf_sha, len(vocab_str), v_sha, len(merges_str), m_sha,
	)
	defer delete(m_good)
	testing.expect(t, os.write_entire_file(manifest_ok, transmute([]u8)m_good) == nil, "write manifest_ok")

	// Plant a stale .staging-* directory simulating a previous crash/kill (LL1).
	model_dir, _ := filepath.join({out_dir, "tiny-zenz"}, context.allocator)
	stale_dir, _ := filepath.join({model_dir, ".staging-999999-12345"}, context.allocator)
	stale_file, _ := filepath.join({stale_dir, "model.safetensors"}, context.allocator)
	defer { delete(model_dir); delete(stale_dir); delete(stale_file) }
	testing.expect(t, mkdir_p(stale_dir), "mkdir stale staging")
	testing.expect(t, os.write_entire_file(stale_file, transmute([]u8)string("leftover")) == nil, "write stale file")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// Run 1: last file (merges.txt) fails hash check.
	// Expect: stale_dir cleaned up (LL1), AND verified files 1 & 2 preserved in source/ (LL7).
	r1 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_bad_last,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(r1.err_msg)
	testing.expect(t, !r1.ok, "bad last file must fail")
	testing.expect(t, !os.exists(stale_dir), "LL1: stale .staging-* dir must be cleaned up on next fetch")

	// Remove files 1 & 2 from repo_dir so Run 2 MUST reuse the verified cached files without re-downloading.
	_ = os.remove(sf_path)
	_ = os.remove(vocab_path)

	r2 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_ok,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(r2.err_msg)
	testing.expect(t, r2.ok, "LL7: second fetch must succeed reusing verified files without re-downloading")
}

@(test)
test_ll6_oversized_download_stopped_near_expected_size :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-ll6-*", context.allocator)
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

	// Serve a 4 MB vocab.json when the manifest expects 88 bytes.
	big := make([]u8, 4 * 1024 * 1024)
	defer delete(big)
	for i in 0 ..< len(big) { big[i] = 'a' }
	vocab_path, _ := filepath.join({repo_dir, "vocab.json"}, context.allocator)
	defer delete(vocab_path)
	testing.expect(t, os.write_entire_file(vocab_path, big) == nil, "write oversized vocab")

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	m := fmt.aprintf(
		`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"test","files":[{{"name":"vocab.json","size":88,"sha256":"%s"}}]}}]}}`,
		bad_sha,
	)
	defer delete(m)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)m) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	cfg := tiny_cfg()
	res := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(res.err_msg)
	testing.expect(t, !res.ok, "oversized download must fail")
	// Must stop during download with an oversized message (not finish downloading 4 MB and fail SHA-256).
	testing.expect(t, strings.contains(res.err_msg, "exceeded expected size"), "LL6: must report size limit exceeded")
}

@(test)
test_ll6_stalled_fifo_times_out_with_clear_message :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-stall-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp_dir, "manifest.json"}, context.allocator)
	fifo_path, _ := filepath.join({repo_dir, "vocab.json"}, context.allocator)
	defer { delete(repo_dir); delete(out_dir); delete(manifest_path); delete(fifo_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	cfifo, _ := strings.clone_to_cstring(fifo_path, context.allocator)
	defer delete(cfifo)
	testing.expect(t, posix.mkfifo(cfifo, {.IRUSR, .IWUSR}) == .OK, "mkfifo")

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	m := fmt.aprintf(
		`{{"models":[{{"name":"tiny-zenz","adapter":"zenz-hc4","repository":"test/tiny","revision":"rev1","licence":"test","files":[{{"name":"vocab.json","size":64,"sha256":"%s"}}]}}]}}`,
		bad_sha,
	)
	defer delete(m)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)m) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	cfg := tiny_cfg()
	t0 := time.tick_now()
	res := fetch_model(Fetch_Options{
		model_name       = "tiny-zenz",
		out_dir          = out_dir,
		manifest_path    = manifest_path,
		base_url         = base_url,
		stall_timeout_ms = 250,
		config_override  = &cfg,
	})
	elapsed_ms := time.duration_milliseconds(time.tick_since(t0))
	defer delete(res.err_msg)

	testing.expect(t, !res.ok && !res.cancelled, "stalled download must fail cleanly")
	testing.expect(t, strings.contains(res.err_msg, "stalled"), "LL6: clear stall message required")
	testing.expect(t, elapsed_ms < 5000.0, "stalled download ended promptly")
}

@(test)
test_ll1_live_staging_protected_and_ll7_cancel_during_convert :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-live-*", context.allocator)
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

	cfg := tiny_cfg()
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

	// Part 1 (LL1): While Fetch A holds its flock-locked staging dir, plant a dead staging dir
	// and run Fetch B. Fetch B must remove the dead staging dir WITHOUT touching Fetch A's live one!
	model_dir, _ := filepath.join({out_dir, "tiny-zenz"}, context.allocator)
	dead_dir, _ := filepath.join({model_dir, ".staging-888888-dead"}, context.allocator)
	defer { delete(model_dir); delete(dead_dir) }
	testing.expect(t, mkdir_p(dead_dir), "mkdir dead staging")

	Worker_Ctx :: struct {
		opts:     Fetch_Options,
		entered:  u32, // atomic
		release:  u32, // atomic
		res_ok:   bool,
	}
	wctx := Worker_Ctx{
		opts = Fetch_Options{
			model_name      = "tiny-zenz",
			out_dir         = out_dir,
			manifest_path   = manifest_path,
			base_url        = base_url,
			config_override = &cfg,
		},
	}
	wctx.opts.on_progress = proc(p: Progress, user: rawptr) {
		c := (^Worker_Ctx)(user)
		if p.stage == .Checking && sync.atomic_load_explicit(&c.entered, .Acquire) == 0 {
			sync.atomic_store_explicit(&c.entered, 1, .Release)
			t0 := time.tick_now()
			for sync.atomic_load_explicit(&c.release, .Acquire) == 0 {
				if time.tick_since(t0) > 5 * time.Second { break }
				time.sleep(2 * time.Millisecond)
			}
		}
	}
	wctx.opts.progress_user = &wctx

	// lifetime: wctx stays on this stack frame until thread.destroy(th) joins before returning.
	th := thread.create_and_start_with_poly_data(&wctx, proc(c: ^Worker_Ctx) {
		r := fetch_model(c.opts)
		c.res_ok = r.ok
		delete(r.err_msg)
	})
	testing.expect(t, th != nil, "start concurrent fetch A")
	if th == nil { return }

	// Wait until Fetch A has created & locked its staging dir.
	t0 := time.tick_now()
	for sync.atomic_load_explicit(&wctx.entered, .Acquire) == 0 && time.tick_since(t0) < 5 * time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expect(t, sync.atomic_load_explicit(&wctx.entered, .Acquire) != 0, "fetch A entered staging")

	// Find Fetch A's live staging directory name.
	entries_before, _ := os.read_all_directory_by_path(model_dir, context.allocator)
	live_dir_name := ""
	for e in entries_before {
		if strings.has_prefix(e.name, ".staging-") && !strings.has_suffix(e.name, ".lock") && e.name != ".staging-888888-dead" {
			live_dir_name = strings.clone(e.name)
			break
		}
	}
	os.file_info_slice_delete(entries_before, context.allocator)
	defer delete(live_dir_name)
	testing.expect(t, len(live_dir_name) > 0, "found fetch A live staging dir")

	// Run Fetch B while Fetch A is still alive: must clean dead_dir and keep live_dir_name!
	rb := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(rb.err_msg)
	testing.expect(t, rb.ok, "fetch B succeeded")
	testing.expect(t, !os.exists(dead_dir), "LL1: dead staging dir removed")
	live_dir_path, _ := filepath.join({model_dir, live_dir_name}, context.allocator)
	defer delete(live_dir_path)
	testing.expect(t, os.exists(live_dir_path), "LL1: live staging dir of running fetch A must NOT be touched")

	sync.atomic_store_explicit(&wctx.release, 1, .Release)
	thread.destroy(th)
	testing.expect(t, wctx.res_ok, "fetch A completed cleanly after release")
	testing.expect(t, !os.exists(live_dir_path), "fetch A cleaned up its own staging dir on exit")

	// Part 2 (LL7): Cancel during .Converting preserves ALL verified files in source/.
	out_dir2, _ := filepath.join({tmp_dir, "models2"}, context.allocator)
	defer delete(out_dir2)
	testing.expect(t, os.make_directory(out_dir2) == nil, "mkdir out2")

	cancel_conv: u32 = 0
	on_conv_cancel :: proc(p: Progress, user: rawptr) {
		if p.stage == .Converting {
			sync.atomic_store_explicit((^u32)(user), 1, .Release)
		}
	}
	rc := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir2,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
		cancel          = &cancel_conv,
		on_progress     = on_conv_cancel,
		progress_user   = &cancel_conv,
	})
	defer delete(rc.err_msg)
	testing.expect(t, !rc.ok && rc.cancelled, "cancelled during convert")

	// Delete ALL source files from repo_dir; next fetch MUST still succeed from source/ cache!
	_ = os.remove(sf_path)
	_ = os.remove(vocab_path)
	_ = os.remove(merges_path)
	sync.atomic_store_explicit(&cancel_conv, 0, .Release)
	rc2 := fetch_model(Fetch_Options{
		model_name      = "tiny-zenz",
		out_dir         = out_dir2,
		manifest_path   = manifest_path,
		base_url        = base_url,
		config_override = &cfg,
	})
	defer delete(rc2.err_msg)
	testing.expect(t, rc2.ok, "LL7: after cancel during convert, verified files are reused without re-downloading")
}


@(test)
test_gpt2_manifest_and_fetch_convert_inspect :: proc(t: ^testing.T) {
	// 1. Real models/models.json pins genmai-90M and genmai-310M with CC BY-SA 4.0 and base models.
	entries, ok := load_all_models("models/models.json", context.allocator)
	testing.expect(t, ok && len(entries) >= 4, "load models/models.json with >=4 entries")
	if ok {
		defer destroy_model_entries(entries, context.allocator)
		found_90, found_310 := false, false
		for e in entries {
			if e.name == "genmai-90M" {
				found_90 = true
				testing.expect_value(t, e.adapter, gpt2.ADAPTER_NAME)
				testing.expect_value(t, e.repository, "subdiox/genmai-90M")
				testing.expect(t, strings.contains(e.licence, "CC BY-SA 4.0"), "genmai-90M CC BY-SA 4.0")
				testing.expect(t, strings.contains(e.base_model, "zenz-v3.2-small"), "genmai-90M base model")
			}
			if e.name == "genmai-310M" {
				found_310 = true
				testing.expect_value(t, e.adapter, gpt2.ADAPTER_NAME)
				testing.expect_value(t, e.repository, "subdiox/genmai-310M")
				testing.expect(t, strings.contains(e.licence, "CC BY-SA 4.0"), "genmai-310M CC BY-SA 4.0")
				testing.expect(t, strings.contains(e.base_model, "zenz-v2.5-medium"), "genmai-310M base model")
			}
		}
		testing.expect(t, found_90 && found_310, "both genmai models present in manifest")
	}

	// 2. End-to-end offline fetch + local Q8_G64 conversion + metadata inspection for gpt2.
	tmp_dir, terr := os.make_directory_temp("", "konbu-gpt2-fetch-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	repo_dir, _ := filepath.join({tmp_dir, "repo"}, context.allocator)
	out_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp_dir, "manifest.json"}, context.allocator)
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	cfg_path, _ := filepath.join({repo_dir, "config.json"}, context.allocator)
	tok_path, _ := filepath.join({repo_dir, "tokenizer.json"}, context.allocator)
	defer {
		delete(repo_dir); delete(out_dir); delete(manifest_path)
		delete(sf_path); delete(cfg_path); delete(tok_path)
	}
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	// Tiny GPT-2 config with hidden_size=64 (divisible by Q8_GROUP_SIZE=64) and vocab_size=8.
	cfg_json := `{"vocab_size":8,"n_embd":64,"n_inner":128,"n_layer":1,"n_head":2,"n_positions":32,"layer_norm_epsilon":1e-5}`
	testing.expect(t, os.write_entire_file(cfg_path, transmute([]u8)cfg_json) == nil, "write config.json")

	tok_json := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7},"merges":[]}}`
	testing.expect(t, os.write_entire_file(tok_path, transmute([]u8)tok_json) == nil, "write tokenizer.json")

	// Write synthetic GPT-2 safetensors (BF16).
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
		bytes_len := sp.numel * 2
		fmt.sbprintf(&hdr_b, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, sp.name, sp.numel, cursor, cursor + bytes_len)
		cursor += bytes_len
	}
	strings.write_byte(&hdr_b, '}')
	hdr_str := strings.to_string(hdr_b)
	sf_buf := make([]u8, 8 + len(hdr_str) + int(cursor))
	defer delete(sf_buf)
	(^u64)(raw_data(sf_buf))^ = u64(len(hdr_str))
	copy(sf_buf[8 : 8 + len(hdr_str)], transmute([]u8)hdr_str)
	testing.expect(t, os.write_entire_file(sf_path, sf_buf) == nil, "write synthetic gpt2 sf")

	sf_sha := sha256_hex(sf_buf)
	cfg_sha := sha256_hex(transmute([]u8)cfg_json)
	tok_sha := sha256_hex(transmute([]u8)tok_json)
	defer { delete(sf_sha); delete(cfg_sha); delete(tok_sha) }

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"tiny-gpt2","adapter":"gpt2","repository":"test/tiny-gpt2","revision":"rev1","base_model":"test/base","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_buf), sf_sha,
		len(cfg_json), cfg_sha,
		len(tok_json), tok_sha,
	)
	defer delete(manifest)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)manifest) == nil, "write manifest")

	enc_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(enc_repo)
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(res.err_msg)
	testing.expectf(t, res.ok, "fetch tiny-gpt2 failed: %s", res.err_msg)
	testing.expect(t, model_installed(out_dir, "tiny-gpt2", gpt2.ADAPTER_NAME), "tiny-gpt2 installed")

	// Verify converted weights actually use Q8_G64 for layer matrices.
	mdir, _ := filepath.join({out_dir, "tiny-gpt2"}, context.allocator)
	defer delete(mdir)
	w, werr := gpt2.open_weights(mdir)
	testing.expect_value(t, werr, model.Error.None)
	if werr == .None {
		defer gpt2.close_weights(&w)
		testing.expect_value(t, w.layers[0].c_attn_w.dtype, gpt2.Storage_Dtype.Q8_G64)
		testing.expect_value(t, w.layers[0].mlp_fc_w.dtype, gpt2.Storage_Dtype.Q8_G64)
	}
}

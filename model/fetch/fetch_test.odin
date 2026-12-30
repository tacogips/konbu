#+test
package model_fetch

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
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

@(private = "file")
TINY_GPT2_CFG_JSON :: `{"vocab_size":11,"n_embd":64,"n_inner":128,"n_layer":1,"n_head":2,"n_positions":32,"layer_norm_epsilon":1e-5}`

@(private = "file")
TINY_GPT2_TOK_JSON :: `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`

@(private = "file")
sha256_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
	hx := hex.encode(digest[:], allocator)
	defer delete(hx, allocator)
	return strings.to_lower(string(hx), allocator)
}

@(private = "file")
write_mini_gpt2_safetensors :: proc(path: string, allocator := context.allocator) -> bool {
	C := u64(64)
	I := u64(128)
	V := u64(11)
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
		bytes_len := sp.numel * 2
		fmt.sbprintf(&hdr_b, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, sp.name, sp.numel, cursor, cursor + bytes_len)
		cursor += bytes_len
	}
	strings.write_byte(&hdr_b, '}')
	hdr_str := strings.to_string(hdr_b)
	sf_buf := make([]u8, 8 + len(hdr_str) + int(cursor), allocator)
	defer delete(sf_buf, allocator)
	(^u64)(raw_data(sf_buf))^ = u64(len(hdr_str))
	copy(sf_buf[8 : 8 + len(hdr_str)], transmute([]u8)hdr_str)
	return os.write_entire_file(path, sf_buf) == nil
}

@(private = "file")
Tiny_Gpt2_Repo :: struct {
	sf_path:  string,
	cfg_path: string,
	tok_path: string,
	sf_size:  int,
	sf_sha:   string,
	cfg_sha:  string,
	tok_sha:  string,
}

@(private = "file")
setup_tiny_gpt2_repo :: proc(t: ^testing.T, repo_dir: string) -> Tiny_Gpt2_Repo {
	r: Tiny_Gpt2_Repo
	r.sf_path, _ = filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	r.cfg_path, _ = filepath.join({repo_dir, "config.json"}, context.allocator)
	r.tok_path, _ = filepath.join({repo_dir, "tokenizer.json"}, context.allocator)

	testing.expect(t, write_mini_gpt2_safetensors(r.sf_path), "write mini gpt2 sf")
	testing.expect(t, os.write_entire_file(r.cfg_path, transmute([]u8)string(TINY_GPT2_CFG_JSON)) == nil, "write config.json")
	testing.expect(t, os.write_entire_file(r.tok_path, transmute([]u8)string(TINY_GPT2_TOK_JSON)) == nil, "write tokenizer.json")

	sf_bytes, _ := os.read_entire_file_from_path(r.sf_path, context.allocator)
	defer delete(sf_bytes)
	r.sf_size = len(sf_bytes)
	r.sf_sha = sha256_hex(sf_bytes)
	r.cfg_sha = sha256_hex(transmute([]u8)string(TINY_GPT2_CFG_JSON))
	r.tok_sha = sha256_hex(transmute([]u8)string(TINY_GPT2_TOK_JSON))
	return r
}

@(private = "file")
destroy_tiny_gpt2_repo :: proc(r: ^Tiny_Gpt2_Repo) {
	delete(r.sf_path)
	delete(r.cfg_path)
	delete(r.tok_path)
	delete(r.sf_sha)
	delete(r.cfg_sha)
	delete(r.tok_sha)
	r^ = {}
}

@(private = "file")
write_tiny_gpt2_manifest :: proc(path, model_name: string, r: Tiny_Gpt2_Repo, tok_sha_override := "") -> bool {
	tok_sha := tok_sha_override if len(tok_sha_override) > 0 else r.tok_sha
	manifest := fmt.aprintf(
		`{{"models":[{{"name":"%s","adapter":"gpt2","repository":"test/tiny-gpt2","revision":"rev1","base_model":"test/base","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		model_name,
		r.sf_size, r.sf_sha,
		len(TINY_GPT2_CFG_JSON), r.cfg_sha,
		len(TINY_GPT2_TOK_JSON), tok_sha,
	)
	defer delete(manifest)
	return os.write_entire_file(path, transmute([]u8)manifest) == nil
}

@(test)
test_load_all_models_manifest :: proc(t: ^testing.T) {
	entries, ok := load_all_models("models/models.json", context.allocator)
	testing.expect(t, ok, "load models/models.json")
	if !ok {
		return
	}
	defer destroy_model_entries(entries, context.allocator)

	testing.expect_value(t, len(entries), 2)
	if len(entries) >= 2 {
		testing.expect_value(t, entries[0].name, "genmai-90M")
		testing.expect_value(t, entries[0].adapter, gpt2.ADAPTER_NAME)
		testing.expect(t, len(entries[0].licence) > 0, "genmai-90M licence populated")
		testing.expect(t, total_download_size(entries[0]) > 300_000_000, "genmai-90M download size > 300MB")
		u := source_url(entries[0], "", context.allocator)
		defer delete(u)
		testing.expect(t, strings.has_prefix(u, "https://huggingface.co/subdiox/genmai-90M/resolve/"), "source_url")

		testing.expect_value(t, entries[1].name, "genmai-310M")
		testing.expect_value(t, entries[1].adapter, gpt2.ADAPTER_NAME)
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

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_tiny_gpt2_manifest(manifest_path, "tiny-gpt2", repo), "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// 1. Pre-cancelled fetch exits immediately as cancelled and creates no konbu.weights.
	cancel_flag: u32 = 1
	res_c := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
		cancel        = &cancel_flag,
	})
	defer delete(res_c.err_msg)
	testing.expect(t, !res_c.ok && res_c.cancelled, "cancelled fetch reports cancelled")
	testing.expect(t, !model_installed(out_dir, "tiny-gpt2", gpt2.ADAPTER_NAME), "not installed after cancel")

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
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
		cancel        = &cancel_flag,
		on_progress   = on_prog,
		progress_user = &tr,
	})
	defer delete(res_ok.err_msg)
	testing.expect(t, res_ok.ok, res_ok.err_msg)
	testing.expect(t, tr.saw_download && tr.saw_verify && tr.saw_convert && tr.saw_done, "observed all stages")
	testing.expect(t, tr.last_frac == 1.0, "final fraction 1.0")
	testing.expect(t, model_installed(out_dir, "tiny-gpt2", gpt2.ADAPTER_NAME), "installed after fetch")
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

	payload := "mock-other-weights-payload"
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	defer delete(sf_path)
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)payload) == nil, "write payload")
	p_sha := sha256_hex(transmute([]u8)payload)
	defer delete(p_sha)

	manifest := fmt.aprintf(
		`{{"models":[{{"name":"tiny-other","adapter":"mock-other","repository":"test/other","revision":"rev1","licence":"MIT","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}}]}}]}}`,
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
		model_name    = "tiny-other",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(r_unk.err_msg)
	testing.expect(t, !r_unk.ok, "unknown adapter refused")
	testing.expect(t, strings.contains(r_unk.err_msg, "unsupported adapter"), "diagnostic names unsupported adapter")

	// 2. Registering another converter + inspector works with zero changes to shared fetch code.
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
		copy(hdr[16:26], "mock-other")
		if os.write_entire_file(input.out_weights_path, hdr) != nil {
			return {}, strings.clone("write failed", allocator), false
		}
		return Convert_Stats{
			rounded_values   = 0,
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
		if string(raw[16:26]) != "mock-other" {
			return .Wrong_Model
		}
		return .None
	}

	custom := [1]Converter_Entry{
		{adapter = "mock-other", convert = mock_convert, inspect = mock_inspect},
	}
	r_ok := fetch_model(Fetch_Options{
		model_name    = "tiny-other",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
		converters    = custom[:],
	})
	defer delete(r_ok.err_msg)
	testing.expect(t, r_ok.ok, r_ok.err_msg)
	testing.expect_value(t, r_ok.stats.total_tensors, 1)
	testing.expect(t, !model_installed(out_dir, "tiny-other", "mock-other"), "default converters reject unknown adapter in inspect_model")
	testing.expect(t, model_installed(out_dir, "tiny-other", "mock-other", context.allocator, custom[:]), "other adapter installed via custom inspector")
}

@(test)
test_lp16_lm6_model_installed_rejects_truncated_and_foreign :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-mfetch-lp16-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	// Build intact tiny gpt2 konbu.weights as ground truth.
	g_sf, _ := filepath.join({tmp_dir, "g.safetensors"}, context.allocator)
	g_intact_dir, _ := filepath.join({tmp_dir, "g-intact"}, context.allocator)
	g_intact_w, _ := filepath.join({g_intact_dir, "konbu.weights"}, context.allocator)
	defer {
		delete(g_sf)
		delete(g_intact_dir)
		delete(g_intact_w)
	}
	testing.expect(t, os.make_directory(g_intact_dir) == nil, "mkdir g-intact")
	testing.expect(t, write_mini_gpt2_safetensors(g_sf), "write g sf")

	gcfg, cfg_ok := gpt2.parse_config_json(transmute([]u8)string(TINY_GPT2_CFG_JSON))
	testing.expect(t, cfg_ok, "parse tiny gpt2 config")
	g_tok, gtok_ok := bpe.parse_tokenizer_json(transmute([]u8)string(TINY_GPT2_TOK_JSON), int(gcfg.vocab_size))
	testing.expect(t, gtok_ok, "compile tiny gpt2 tok")
	defer delete(g_tok)

	sha: [32]u8
	_, gmsg, gok := gpt2.convert_safetensors(g_sf, g_tok, gcfg, "g-intact", sha, g_intact_w, context.allocator, quantize_q8 = true)
	defer delete(gmsg)
	testing.expect(t, gok, gmsg)

	g_full, _ := os.read_entire_file_from_path(g_intact_w, context.allocator)
	defer delete(g_full)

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

		wg, eg := gpt2.open_weights(dir, context.allocator)
		if eg == .None { gpt2.close_weights(&wg) }
		testing.expect_value(t, eg == .None, want_state == .Installed)
		if eg != .None { testing.expect(t, got_err != .None, "error reported for invalid gpt2") }
	}

	// Matrix for gpt2: missing, 47B, 48B, header-only 16KB, cut mid-section, wrong-version, foreign adapter, bad tokenizer, intact.
	check_case(t, tmp_dir, "g-missing", gpt2.ADAPTER_NAME, nil, false, .Missing)
	check_case(t, tmp_dir, "g-47",      gpt2.ADAPTER_NAME, g_full[:47], true, .Invalid)
	check_case(t, tmp_dir, "g-48",      gpt2.ADAPTER_NAME, g_full[:48], true, .Invalid)
	check_case(t, tmp_dir, "g-hdr",     gpt2.ADAPTER_NAME, g_full[:int(gpt2.PAGE_SIZE)], true, .Invalid)
	check_case(t, tmp_dir, "g-cut",     gpt2.ADAPTER_NAME, g_full[:len(g_full) - int(gpt2.PAGE_SIZE)], true, .Invalid)

	g_foreign := make([]u8, len(g_full))
	defer delete(g_foreign)
	copy(g_foreign, g_full)
	(^gpt2.Weights_Header)(raw_data(g_foreign)).adapter_name = {}
	copy((^gpt2.Weights_Header)(raw_data(g_foreign)).adapter_name[:], "other-adapter")
	check_case(t, tmp_dir, "g-foreign", gpt2.ADAPTER_NAME, g_foreign, true, .Invalid)

	g_bad_ver := make([]u8, len(g_full))
	defer delete(g_bad_ver)
	copy(g_bad_ver, g_full)
	(^gpt2.Weights_Header)(raw_data(g_bad_ver)).version = 99
	check_case(t, tmp_dir, "g-badver",  gpt2.ADAPTER_NAME, g_bad_ver, true, .Invalid)

	g_bad_tok := make([]u8, len(g_full))
	defer delete(g_bad_tok)
	copy(g_bad_tok, g_full)
	g_tok_off := (^gpt2.Weights_Header)(raw_data(g_bad_tok)).sections[gpt2.SECTION_TOKENIZER].offset
	(^bpe.Header)(raw_data(g_bad_tok[g_tok_off:])).vocab_size = bpe.NO_TOKEN
	check_case(t, tmp_dir, "g-badtok",  gpt2.ADAPTER_NAME, g_bad_tok, true, .Invalid)

	check_case(t, tmp_dir, "g-intact",  gpt2.ADAPTER_NAME, g_full, false, .Installed)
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

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	testing.expect(t, write_tiny_gpt2_manifest(manifest_bad_last, "tiny-gpt2", repo, bad_sha), "write manifest_bad_last")
	testing.expect(t, write_tiny_gpt2_manifest(manifest_ok, "tiny-gpt2", repo), "write manifest_ok")

	// Plant a stale .staging-* directory simulating a previous crash/kill (LL1).
	model_dir, _ := filepath.join({out_dir, "tiny-gpt2"}, context.allocator)
	stale_dir, _ := filepath.join({model_dir, ".staging-999999-12345"}, context.allocator)
	stale_file, _ := filepath.join({stale_dir, "model.safetensors"}, context.allocator)
	defer { delete(model_dir); delete(stale_dir); delete(stale_file) }
	testing.expect(t, mkdir_p(stale_dir), "mkdir stale staging")
	testing.expect(t, os.write_entire_file(stale_file, transmute([]u8)string("leftover")) == nil, "write stale file")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// Run 1: last file (tokenizer.json) fails hash check.
	// Expect: stale_dir cleaned up (LL1), AND verified files 1 & 2 preserved in source/ (LL7).
	r1 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_bad_last,
		base_url      = base_url,
	})
	defer delete(r1.err_msg)
	testing.expect(t, !r1.ok, "bad last file must fail")
	testing.expect(t, !os.exists(stale_dir), "LL1: stale .staging-* dir must be cleaned up on next fetch")

	// Remove files 1 & 2 from repo_dir so Run 2 MUST reuse the verified cached files without re-downloading.
	_ = os.remove(repo.sf_path)
	_ = os.remove(repo.cfg_path)

	r2 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_ok,
		base_url      = base_url,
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

	// Serve a 4 MB config.json when the manifest expects 88 bytes.
	big := make([]u8, 4 * 1024 * 1024)
	defer delete(big)
	for i in 0 ..< len(big) { big[i] = 'a' }
	cfg_path, _ := filepath.join({repo_dir, "config.json"}, context.allocator)
	defer delete(cfg_path)
	testing.expect(t, os.write_entire_file(cfg_path, big) == nil, "write oversized config")

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	m := fmt.aprintf(
		`{{"models":[{{"name":"tiny-gpt2","adapter":"gpt2","repository":"test/tiny-gpt2","revision":"rev1","licence":"CC BY-SA 4.0","files":[{{"name":"config.json","size":88,"sha256":"%s"}}]}}]}}`,
		bad_sha,
	)
	defer delete(m)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)m) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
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
	fifo_path, _ := filepath.join({repo_dir, "config.json"}, context.allocator)
	defer { delete(repo_dir); delete(out_dir); delete(manifest_path); delete(fifo_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	cfifo, _ := strings.clone_to_cstring(fifo_path, context.allocator)
	defer delete(cfifo)
	testing.expect(t, posix.mkfifo(cfifo, {.IRUSR, .IWUSR}) == .OK, "mkfifo")

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	m := fmt.aprintf(
		`{{"models":[{{"name":"tiny-gpt2","adapter":"gpt2","repository":"test/tiny-gpt2","revision":"rev1","licence":"CC BY-SA 4.0","files":[{{"name":"config.json","size":64,"sha256":"%s"}}]}}]}}`,
		bad_sha,
	)
	defer delete(m)
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]u8)m) == nil, "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	t0 := time.tick_now()
	res := fetch_model(Fetch_Options{
		model_name       = "tiny-gpt2",
		out_dir          = out_dir,
		manifest_path    = manifest_path,
		base_url         = base_url,
		stall_timeout_ms = 250,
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

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_tiny_gpt2_manifest(manifest_path, "tiny-gpt2", repo), "write manifest")

	encoded_repo, _ := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer delete(encoded_repo)
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	// Part 1 (LL1): While Fetch A holds its flock-locked staging dir, plant a dead staging dir
	// and run Fetch B. Fetch B must remove the dead staging dir WITHOUT touching Fetch A's live one!
	model_dir, _ := filepath.join({out_dir, "tiny-gpt2"}, context.allocator)
	dead_dir, _ := filepath.join({model_dir, ".staging-888888-dead"}, context.allocator)
	defer { delete(model_dir); delete(dead_dir) }
	testing.expect(t, mkdir_p(dead_dir), "mkdir dead staging")

	Worker_Ctx :: struct {
		opts:    Fetch_Options,
		entered: u32, // atomic
		release: u32, // atomic
		res_ok:  bool,
	}
	wctx := Worker_Ctx{
		opts = Fetch_Options{
			model_name    = "tiny-gpt2",
			out_dir       = out_dir,
			manifest_path = manifest_path,
			base_url      = base_url,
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
		model_name    = "tiny-gpt2",
		out_dir       = out_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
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
		model_name    = "tiny-gpt2",
		out_dir       = out_dir2,
		manifest_path = manifest_path,
		base_url      = base_url,
		cancel        = &cancel_conv,
		on_progress   = on_conv_cancel,
		progress_user = &cancel_conv,
	})
	defer delete(rc.err_msg)
	testing.expect(t, !rc.ok && rc.cancelled, "cancelled during convert")

	// Delete ALL source files from repo_dir; next fetch MUST still succeed from source/ cache!
	_ = os.remove(repo.sf_path)
	_ = os.remove(repo.cfg_path)
	_ = os.remove(repo.tok_path)
	sync.atomic_store_explicit(&cancel_conv, 0, .Release)
	rc2 := fetch_model(Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = out_dir2,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(rc2.err_msg)
	testing.expect(t, rc2.ok, "LL7: after cancel during convert, verified files are reused without re-downloading")
}

@(test)
test_gpt2_manifest_and_fetch_convert_inspect :: proc(t: ^testing.T) {
	// 1. Real models/models.json pins only genmai-90M and genmai-310M with CC BY-SA 4.0 and base models.
	entries, ok := load_all_models("models/models.json", context.allocator)
	testing.expect(t, ok && len(entries) == 2, "load models/models.json with exactly 2 entries")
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
				testing.expect(t, e.compiled_bytes > 0, "genmai-90M compiled_bytes populated")
			}
			if e.name == "genmai-310M" {
				found_310 = true
				testing.expect_value(t, e.adapter, gpt2.ADAPTER_NAME)
				testing.expect_value(t, e.repository, "subdiox/genmai-310M")
				testing.expect(t, strings.contains(e.licence, "CC BY-SA 4.0"), "genmai-310M CC BY-SA 4.0")
				testing.expect(t, strings.contains(e.base_model, "zenz-v2.5-medium"), "genmai-310M base model")
				testing.expect(t, e.compiled_bytes > 0, "genmai-310M compiled_bytes populated")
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
	defer { delete(repo_dir); delete(out_dir); delete(manifest_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(out_dir) == nil, "mkdir out")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_tiny_gpt2_manifest(manifest_path, "tiny-gpt2", repo), "write manifest")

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

	// Verify converted float weights use Q6_G64 for layer matrices and Q8_G64 for wte.
	mdir, _ := filepath.join({out_dir, "tiny-gpt2"}, context.allocator)
	defer delete(mdir)
	w, werr := gpt2.open_weights(mdir)
	testing.expect_value(t, werr, model.Error.None)
	if werr == .None {
		defer gpt2.close_weights(&w)
		testing.expect_value(t, w.wte_mat.dtype, gpt2.Storage_Dtype.Q8_G64)
		testing.expect_value(t, w.layers[0].c_attn_w.dtype, gpt2.Storage_Dtype.Q6_G64)
		testing.expect_value(t, w.layers[0].mlp_fc_w.dtype, gpt2.Storage_Dtype.Q6_G64)
	}
}

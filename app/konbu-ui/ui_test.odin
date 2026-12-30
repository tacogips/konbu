#+test
#+build darwin
package konbu_ui

// Unattended gekko window tests for konbu-ui (Settings page and Models page).
// Run inline on the main thread (`-define:ODIN_TEST_INLINE=true`) with fatal bad-memory checks.
// Every test uses a temporary KONBU_HOME and local file:// URLs; never touches ~/Library.

import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"

import paint "gekko:scene_paint"
import window "gekko:window"

import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import "konbu:settings"

@(private)
Env_Guard :: struct {
	had_prev: bool,
	prev:     string,
}

@(private)
set_temp_konbu_home :: proc(dir: string) -> Env_Guard {
	prev, had := os.lookup_env("KONBU_HOME", context.allocator)
	_ = os.set_env("KONBU_HOME", dir)
	return Env_Guard{had_prev = had, prev = prev}
}

@(private)
restore_konbu_home :: proc(g: ^Env_Guard) {
	if g.had_prev {
		_ = os.set_env("KONBU_HOME", g.prev)
		delete(g.prev)
	} else {
		_ = os.unset_env("KONBU_HOME")
	}
	g^ = {}
}

@(private = "file")
UI_TINY_GPT2_CFG_JSON :: `{"vocab_size":11,"n_embd":64,"n_inner":128,"n_layer":1,"n_head":2,"n_positions":32,"layer_norm_epsilon":1e-5}`

@(private = "file")
UI_TINY_GPT2_TOK_JSON :: `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`

@(private)
sha256_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
	hx := hex.encode(digest[:], allocator)
	defer delete(hx, allocator)
	return strings.to_lower(string(hx), allocator)
}

@(private = "file")
write_mini_safetensors :: proc(path: string, allocator := context.allocator) -> bool {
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

	hb := strings.builder_make(0, 2048, allocator)
	defer strings.builder_destroy(&hb)
	strings.write_byte(&hb, '{')
	cur := u64(0)
	for sp, idx in specs {
		if idx > 0 { strings.write_byte(&hb, ',') }
		bytes_len := sp.numel * 2
		fmt.sbprintf(&hb, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, sp.name, sp.numel, cur, cur + bytes_len)
		cur += bytes_len
	}
	strings.write_byte(&hb, '}')
	hstr := strings.to_string(hb)
	hlen := u64(len(hstr))

	out := make([]u8, 8 + int(hlen) + int(cur), allocator)
	defer delete(out, allocator)
	(^u64)(raw_data(out))^ = hlen
	copy(out[8 : 8 + int(hlen)], transmute([]u8)hstr)
	return os.write_entire_file(path, out) == nil
}

@(private)
Tiny_Fixture :: struct {
	root:          string,
	konbu_home:    string,
	repo_dir:      string,
	manifest_ok:   string,
	manifest_bad:  string,
	base_url:      string,
	total_bytes:   u64,
	cfg:           gpt2.Model_Config,
}

@(private)
setup_tiny_fixture :: proc(t: ^testing.T) -> Tiny_Fixture {
	fx: Tiny_Fixture
	parsed, cfg_ok := gpt2.parse_config_json(transmute([]u8)string(UI_TINY_GPT2_CFG_JSON))
	testing.expect(t, cfg_ok, "parse tiny gpt2 config")
	fx.cfg = parsed

	tmp, terr := os.make_directory_temp("", "konbu-ui-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	fx.root = tmp
	fx.konbu_home, _ = filepath.join({tmp, "konbu_home"}, context.allocator)
	fx.repo_dir, _ = filepath.join({tmp, "repo"}, context.allocator)
	fx.manifest_ok, _ = filepath.join({tmp, "manifest_ok.json"}, context.allocator)
	fx.manifest_bad, _ = filepath.join({tmp, "manifest_bad.json"}, context.allocator)
	testing.expect(t, os.make_directory(fx.konbu_home) == nil, "mkdir konbu_home")
	testing.expect(t, os.make_directory(fx.repo_dir) == nil, "mkdir repo")

	sf_path, _ := filepath.join({fx.repo_dir, "model.safetensors"}, context.allocator)
	cfg_path, _ := filepath.join({fx.repo_dir, "config.json"}, context.allocator)
	tok_path, _ := filepath.join({fx.repo_dir, "tokenizer.json"}, context.allocator)
	defer { delete(sf_path); delete(cfg_path); delete(tok_path) }

	testing.expect(t, write_mini_safetensors(sf_path), "write mini safetensors")
	testing.expect(t, os.write_entire_file(cfg_path, transmute([]u8)string(UI_TINY_GPT2_CFG_JSON)) == nil, "write config.json")
	testing.expect(t, os.write_entire_file(tok_path, transmute([]u8)string(UI_TINY_GPT2_TOK_JSON)) == nil, "write tokenizer.json")

	sf_bytes, _ := os.read_entire_file_from_path(sf_path, context.allocator)
	defer delete(sf_bytes)
	fx.total_bytes = u64(len(sf_bytes)) + u64(len(UI_TINY_GPT2_CFG_JSON)) + u64(len(UI_TINY_GPT2_TOK_JSON))

	sf_sha := sha256_hex(sf_bytes)
	c_sha := sha256_hex(transmute([]u8)string(UI_TINY_GPT2_CFG_JSON))
	t_sha := sha256_hex(transmute([]u8)string(UI_TINY_GPT2_TOK_JSON))
	defer { delete(sf_sha); delete(c_sha); delete(t_sha) }

	ok_json := fmt.aprintf(
		`{{"models":[{{"name":"tiny-gpt2","adapter":"gpt2","repository":"example/tiny-gpt2","revision":"rev12345","licence":"CC BY-SA 4.0 test licence","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), sf_sha, len(UI_TINY_GPT2_CFG_JSON), c_sha, len(UI_TINY_GPT2_TOK_JSON), t_sha,
	)
	defer delete(ok_json)
	testing.expect(t, os.write_entire_file(fx.manifest_ok, transmute([]u8)ok_json) == nil, "write manifest_ok")

	bad_sha := "0000000000000000000000000000000000000000000000000000000000000000"
	bad_json := fmt.aprintf(
		`{{"models":[{{"name":"tiny-gpt2","adapter":"gpt2","repository":"example/tiny-gpt2","revision":"rev12345","licence":"CC BY-SA 4.0 test licence","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_bytes), bad_sha, len(UI_TINY_GPT2_CFG_JSON), c_sha, len(UI_TINY_GPT2_TOK_JSON), t_sha,
	)
	defer delete(bad_json)
	testing.expect(t, os.write_entire_file(fx.manifest_bad, transmute([]u8)bad_json) == nil, "write manifest_bad")

	encoded_repo, was_alloc := strings.replace_all(fx.repo_dir, " ", "%20", context.allocator)
	defer if was_alloc { delete(encoded_repo) }
	fx.base_url = fmt.aprintf("file://%s", encoded_repo)
	return fx
}

@(private)
teardown_tiny_fixture :: proc(fx: ^Tiny_Fixture) {
	if len(fx.root) > 0 {
		_ = os.remove_all(fx.root)
		delete(fx.root)
	}
	delete(fx.konbu_home)
	delete(fx.repo_dir)
	delete(fx.manifest_ok)
	delete(fx.manifest_bad)
	delete(fx.base_url)
	fx^ = {}
}

@(private)
assert_unattended_inert :: proc(t: ^testing.T, w: ^window.Window) {
	testing.expect(t, window.unattended_process_inert(), "process must remain inert Accessory")
	st := window.unattended_window_state(w)
	testing.expect(t, !st.visible && !st.key && !st.main, "unattended window must never be visible, key, or main")
}

// 1. Settings page changes all four values via gekko pointer hits in unattended mode,
// saves atomically under KONBU_HOME, and preserves unknown JSON fields.
@(test)
test_settings_page_unattended_changes_all_four_fields :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)
	seed := `{"live": true, "model": "genmai-90M", "context": true, "punctuation": "kuten_touten", "keep_unknown": "preserved", "extra_arr": [7, 8]}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed) == nil, "seed settings.json")

	Step_State :: struct {
		t:           ^testing.T,
		sf_path:     string,
		stage:       int,
		all_checked: bool,
	}
	st := Step_State{t = t, sf_path = sf_path}

	step_fn :: proc(app: ^App, w: ^window.Window) {
		s := (^Step_State)(app.config.unattended_user)
		assert_unattended_inert(s.t, w)
		gpu := window.gpu_snapshot(w)
		switch s.stage {
		case 0:
			if app.draws >= 1 && gpu.finished >= 1 {
				testing.expect(s.t, app_click_control(app, ID_TOGGLE_LIVE), "click live toggle")
				r := settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.status, settings.Load_Status.Ok)
				testing.expect_value(s.t, r.settings.live, false)

				testing.expect(s.t, app_click_control(app, ID_MODEL_GENMAI_310M), "click genmai-310M")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.model, settings.Model_Choice.Genmai_310M)

				testing.expect(s.t, app_click_control(app, ID_MODEL_NONE), "click model none")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.model, settings.Model_Choice.None)

				testing.expect(s.t, app_click_control(app, ID_TOGGLE_CONTEXT), "click context toggle")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.use_context, false)

				testing.expect(s.t, app_click_control(app, ID_PUNCT_COMMA_PERIOD), "click comma_period")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.punctuation, settings.Punctuation.Comma_Period)

				testing.expect(s.t, app_click_control(app, ID_PUNCT_KUTEN_PERIOD), "click kuten_period")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.punctuation, settings.Punctuation.Kuten_Period)

				s.stage = 1
			}
		case 1:
			if app.draws >= 2 && gpu.finished >= 2 {
				s.all_checked = true
				window.request_close(w)
				s.stage = 2
			}
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page    = .Settings,
		manifest_path   = fx.manifest_ok,
		base_url        = fx.base_url,
		unattended      = true,
		unattended_step = step_fn,
		unattended_user = &st,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "unattended settings session ok")
	testing.expect(t, st.all_checked, "all four settings controls exercised")
	testing.expect(t, res.gpu.completed >= 2 && res.gpu.failed == 0, "real Metal frames rendered cleanly")

	// Confirm unknown fields survived atomic replacement.
	raw, rerr := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr == nil, "read final settings.json")
	defer delete(raw)
	val, jerr := json.parse(raw, .JSON, true, context.allocator)
	testing.expect_value(t, jerr, json.Error.None)
	defer json.destroy_value(val, context.allocator)
	obj := val.(json.Object)
	testing.expect_value(t, string(obj["keep_unknown"].(json.String)), "preserved")
	testing.expect_value(t, len(obj["extra_arr"].(json.Array)), 2)
}

// 2. Broken settings file displays defaults & warning banner without overwriting the file.
@(test)
test_broken_settings_file_not_overwritten_by_ui :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)
	broken := "{broken json here"
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)broken) == nil, "seed broken settings")

	Step_State :: struct {
		t:       ^testing.T,
		checked: bool,
	}
	st := Step_State{t = t}

	step_fn :: proc(app: ^App, w: ^window.Window) {
		s := (^Step_State)(app.config.unattended_user)
		assert_unattended_inert(s.t, w)
		gpu := window.gpu_snapshot(w)
		if !s.checked && app.draws >= 1 && gpu.finished >= 1 {
			testing.expect_value(s.t, app.load_status, settings.Load_Status.Broken)
			testing.expect_value(s.t, app.cfg, settings.defaults())
			testing.expect(s.t, app_has_label_containing(app, "broken"), "warning banner shown")
			s.checked = true
			window.request_close(w)
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page    = .Settings,
		manifest_path   = fx.manifest_ok,
		unattended      = true,
		unattended_step = step_fn,
		unattended_user = &st,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "broken settings session ok")
	testing.expect(t, st.checked, "checked broken state")

	after, rerr := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr == nil, "read broken file after UI run")
	defer delete(after)
	testing.expect_value(t, string(after), broken)
}

// 3. Model page shows licence, size and source before download, runs konbu-model fetch over
// local file:// URL into temporary KONBU_HOME, keeps the window answering during download,
// updates progress, and installs valid konbu.weights.
@(test)
test_model_page_disclosure_download_and_responsiveness :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	Gate :: struct {
		t:                       ^testing.T,
		fx:                      ^Tiny_Fixture,
		stage:                   int,
		worker_in_download:      u32, // atomic
		release_worker:          u32, // atomic
		saw_disclosure:          bool,
		responded_mid_download:  bool,
		saw_progress_stage:      bool,
		completed_ok:            bool,
		max_click_ms:            f64,
		last_pulse:              time.Tick,
	}
	gate := Gate{t = t, fx = &fx, last_pulse = time.tick_now()}

	// Deterministic worker observer: pauses inside real fetch_model's .Downloading callback
	// until the main UI thread proves it still answers clicks and redraws, then continues.
	on_worker_progress :: proc(p: model_fetch.Progress, user: rawptr) {
		g := (^Gate)(user)
		if p.stage == .Downloading && sync.atomic_load_explicit(&g.worker_in_download, .Acquire) == 0 {
			sync.atomic_store_explicit(&g.worker_in_download, 1, .Release)
			start := time.tick_now()
			for sync.atomic_load_explicit(&g.release_worker, .Acquire) == 0 {
				if time.tick_since(start) > 5 * time.Second {
					break
				}
				time.sleep(2 * time.Millisecond)
			}
		}
	}

	step_fn :: proc(app: ^App, w: ^window.Window) {
		g := (^Gate)(app.config.unattended_user)
		assert_unattended_inert(g.t, w)
		gpu := window.gpu_snapshot(w)

		switch g.stage {
		case 0:
			// Verify pre-download disclosure of licence, size, and source.
			if app.draws >= 1 && gpu.finished >= 1 {
				size_str := fmt.aprintf("%d bytes", g.fx.total_bytes, allocator = context.allocator)
				defer delete(size_str)
				testing.expect(g.t, app_has_label_containing(app, "CC BY-SA 4.0 test licence"), "licence shown before download")
				testing.expect(g.t, app_has_label_containing(app, size_str), "size shown before download")
				testing.expect(g.t, app_has_label_containing(app, g.fx.base_url), "source URL shown before download")
				testing.expect(g.t, app_has_label_containing(app, "example/tiny-gpt2"), "repository shown before download")
				testing.expect(g.t, app_has_label_containing(app, "Not installed"), "not installed badge shown")
				g.saw_disclosure = true

				// Start real download on background worker thread.
				t0 := time.tick_now()
				testing.expect(g.t, app_click_control(app, ID_MODEL_ACTION_BASE), "click Download")
				dt_ms := time.duration_milliseconds(time.tick_since(t0))
				if dt_ms > g.max_click_ms { g.max_click_ms = dt_ms }
				testing.expect(g.t, app.dl_snap.active, "download active immediately without blocking")
				g.stage = 1
			}
		case 1:
			// Wait until worker actually entered fetch_model's .Downloading stage, then prove
			// the UI answers clicks, tab switches, settings edits, and redraws while downloading!
			if sync.atomic_load_explicit(&g.worker_in_download, .Acquire) != 0 {
				// Poll once after the Acquire barrier so app.dl_snap observes the Downloading update
				// published before progress_hook set worker_in_download = 1.
				_ = app_poll_download(app)
				testing.expect(g.t, app.dl_snap.active, "download still active during UI interaction")
				if app.dl_snap.stage == .Downloading {
					g.saw_progress_stage = true
				}
				t0 := time.tick_now()
				testing.expect(g.t, app_click_control(app, ID_TAB_SETTINGS), "switch to Settings while downloading")
				testing.expect_value(g.t, app.page, Page.Settings)
				testing.expect(g.t, app_click_control(app, ID_TOGGLE_LIVE), "toggle Live while downloading")
				testing.expect_value(g.t, app.cfg.live, false)
				mid_res := settings.load(app.paths.settings_file, context.allocator)
				testing.expect_value(g.t, mid_res.status, settings.Load_Status.Ok)
				testing.expect_value(g.t, mid_res.settings.live, false)
				testing.expect(g.t, app_click_control(app, ID_TAB_MODELS), "switch back to Models while downloading")
				testing.expect_value(g.t, app.page, Page.Models)
				dt_ms := time.duration_milliseconds(time.tick_since(t0))
				if dt_ms > g.max_click_ms { g.max_click_ms = dt_ms }
				testing.expect(g.t, app.dl_snap.active, "download remained active across UI interactions")
				g.responded_mid_download = true
				g.stage = 2
			}
		case 2:
			// Let at least one frame draw with progress visible while downloading, then release worker.
			if gpu.finished == gpu.submitted && app.draws >= 2 {
				sync.atomic_store_explicit(&g.release_worker, 1, .Release)
				g.stage = 3
			}
		case 3:
			// Wait for real curl + SHA-256 + conversion to complete.
			if !app.dl_snap.active {
				testing.expect(g.t, app.dl_snap.result_ok, "download succeeded")
				testing.expect_value(g.t, app.dl_snap.stage, model_fetch.Stage.Done)
				testing.expect(g.t, app.dl_snap.fraction == 1.0, "progress reached 100%")
				testing.expect(g.t, app.models[0].installed, "model marked installed")
				testing.expect(g.t, app_has_label_containing(app, "Installed"), "Installed badge shown")
				g.completed_ok = true
				g.stage = 4
				window.request_display(w)
			} else if time.duration_milliseconds(time.tick_since(g.last_pulse)) > 200 {
				g.last_pulse = time.tick_now()
				window.request_display(w)
			}
		case 4:
			if gpu.finished == gpu.submitted {
				window.request_close(w)
				g.stage = 5
			}
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page         = .Models,
		manifest_path        = fx.manifest_ok,
		base_url             = fx.base_url,
		unattended           = true,
		config_override      = &fx.cfg,
		progress_hook        = on_worker_progress,
		progress_user        = &gate,
		unattended_step      = step_fn,
		unattended_user      = &gate,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "model download session ok")
	testing.expect(t, gate.saw_disclosure, "licence, size and source shown before download")
	testing.expect(t, gate.responded_mid_download, "UI answered clicks and settings edits during download")
	testing.expect(t, gate.saw_progress_stage, "observed Downloading progress stage")
	testing.expect(t, gate.completed_ok, "download completed cleanly")

	// Verify real converted weights live under KONBU_HOME/models/tiny-gpt2 and open cleanly.
	model_dir, _ := filepath.join({fx.konbu_home, "models", "tiny-gpt2"}, context.allocator)
	defer delete(model_dir)
	w_check, werr := gpt2.open_weights(model_dir, context.allocator)
	testing.expect_value(t, werr, model.Error.None)
	if werr == .None {
		gpt2.close_weights(&w_check)
	}
}

// 4. Download error (bad SHA-256) shows error in UI and leaves no half-made model;
//    cancellation mid-download stops promptly and leaves no half-made model.
@(test)
test_model_page_error_and_cancel :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	// Subtest A: bad SHA-256 hash produces visible error and no konbu.weights.
	Err_State :: struct {
		t:         ^testing.T,
		stage:     int,
		saw_error: bool,
	}
	es := Err_State{t = t}
	err_step :: proc(app: ^App, w: ^window.Window) {
		s := (^Err_State)(app.config.unattended_user)
		assert_unattended_inert(s.t, w)
		gpu := window.gpu_snapshot(w)
		switch s.stage {
		case 0:
			if app.draws >= 1 && gpu.finished >= 1 {
				testing.expect(s.t, app_click_control(app, ID_MODEL_ACTION_BASE), "click Download (bad hash)")
				s.stage = 1
			}
		case 1:
			if !app.dl_snap.active && app.dl_snap.stage != .Idle {
				testing.expect_value(s.t, app.dl_snap.stage, model_fetch.Stage.Failed)
				testing.expect(s.t, !app.dl_snap.result_ok, "bad hash failed")
				testing.expect(s.t, app_has_label_containing(app, "Error:"), "error prefix shown")
				testing.expect(s.t, app_has_label_containing(app, "SHA-256"), "SHA-256 reason shown")
				testing.expect(s.t, !app.models[0].installed, "not installed on error")
				s.saw_error = true
				s.stage = 2
				window.request_display(w)
			}
		case 2:
			if gpu.finished == gpu.submitted {
				window.request_close(w)
				s.stage = 3
			}
		}
	}

	app_err: App
	res_err, ok_err := run_ui(&app_err, App_Config{
		initial_page         = .Models,
		manifest_path        = fx.manifest_bad,
		base_url             = fx.base_url,
		unattended           = true,
		config_override      = &fx.cfg,
		unattended_step      = err_step,
		unattended_user      = &es,
	})
	defer app_destroy(&app_err)
	testing.expect(t, ok_err && window.result_ok(res_err), "error session ok")
	testing.expect(t, es.saw_error, "error reported on model page")

	weights_path, _ := filepath.join({fx.konbu_home, "models", "tiny-gpt2", "konbu.weights"}, context.allocator)
	defer delete(weights_path)
	testing.expect(t, !os.exists(weights_path), "no half-made weights after bad hash")

	// Subtest B: clicking Cancel while downloading cancels cleanly without installing weights.
	Cancel_State :: struct {
		t:              ^testing.T,
		stage:          int,
		in_download:    u32, // atomic
		saw_cancelled:  bool,
		cancel_ptr:     ^u32,
	}
	cs := Cancel_State{t = t}

	cancel_progress_hook :: proc(p: model_fetch.Progress, user: rawptr) {
		s := (^Cancel_State)(user)
		if p.stage == .Downloading && sync.atomic_load_explicit(&s.in_download, .Acquire) == 0 {
			sync.atomic_store_explicit(&s.in_download, 1, .Release)
			// Wait until UI clicks Cancel (sets atomic cancel flag) so cancel is deterministic.
			start := time.tick_now()
			for s.cancel_ptr != nil && sync.atomic_load_explicit(s.cancel_ptr, .Acquire) == 0 {
				if time.tick_since(start) > 5 * time.Second {
					break
				}
				time.sleep(2 * time.Millisecond)
			}
		}
	}

	cancel_step :: proc(app: ^App, w: ^window.Window) {
		s := (^Cancel_State)(app.config.unattended_user)
		assert_unattended_inert(s.t, w)
		gpu := window.gpu_snapshot(w)
		if s.cancel_ptr == nil && app.downloads.shared != nil {
			s.cancel_ptr = &app.downloads.shared.cancel
		}
		switch s.stage {
		case 0:
			if app.draws >= 1 && gpu.finished >= 1 {
				testing.expect(s.t, app_click_control(app, ID_MODEL_ACTION_BASE), "click Download (cancel test)")
				s.stage = 1
			}
		case 1:
			if sync.atomic_load_explicit(&s.in_download, .Acquire) != 0 {
				_ = app_poll_download(app)
				testing.expect(s.t, app_has_label_containing(app, "Cancel"), "Cancel button shown while downloading")
				testing.expect(s.t, app_click_control(app, ID_MODEL_CANCEL_BASE), "click Cancel")
				s.stage = 2
			}
		case 2:
			if !app.dl_snap.active {
				testing.expect_value(s.t, app.dl_snap.stage, model_fetch.Stage.Cancelled)
				testing.expect(s.t, app.dl_snap.result_cancelled, "cancelled flag set")
				testing.expect(s.t, !app.models[0].installed, "not installed after cancel")
				s.saw_cancelled = true
				window.request_close(w)
				s.stage = 3
			}
		}
	}

	app_c: App
	res_c, ok_c := run_ui(&app_c, App_Config{
		initial_page         = .Models,
		manifest_path        = fx.manifest_ok,
		base_url             = fx.base_url,
		unattended           = true,
		config_override      = &fx.cfg,
		progress_hook        = cancel_progress_hook,
		progress_user        = &cs,
		unattended_step      = cancel_step,
		unattended_user      = &cs,
	})
	defer app_destroy(&app_c)
	testing.expect(t, ok_c && window.result_ok(res_c), "cancel session ok")
	testing.expect(t, cs.saw_cancelled, "observed clean cancellation")
	testing.expect(t, !os.exists(weights_path), "no half-made weights after cancel")
}

// 5. Offscreen gekko capture verifies both pages render real non-empty BGRA8 pixels at 1x and 2x.
@(test)
test_offscreen_capture_settings_and_models_pages :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json"}), "app_init")
	defer app_destroy(&app)

	painter: paint.Painter
	testing.expect_value(t, paint.init(&painter, {max_quads = MAX_SCENE_QUADS, max_labels = MAX_SCENE_LABELS}), paint.Error.None)
	defer paint.destroy(&painter)

	for scale in ([2]f64{1.0, 2.0}) {
		app.page = .Settings
		app.scale = scale
		testing.expect(t, app_rebuild_scene(&app), "rebuild settings")
		px_s, e1 := paint.capture(&painter, paint.Scene{
			scene      = &app.scene,
			generation = app.generation,
			width      = app.width,
			height     = app.height,
			scale      = scale,
			clear      = {0.96, 0.96, 0.97, 1.0},
			labels     = app.labels[:],
		})
		testing.expect_value(t, e1, paint.Error.None)
		defer paint.release(&px_s)

		app.page = .Models
		testing.expect(t, app_rebuild_scene(&app), "rebuild models")
		testing.expect_value(t, app.model_count, 2)
		testing.expect(t, app_has_label_containing(&app, "genmai-90M"), "real manifest genmai-90M present")
		testing.expect(t, app_has_label_containing(&app, "CC BY-SA 4.0"), "real manifest licence present")
		testing.expect(t, app_has_label_containing(&app, "Base model:"), "real manifest base model present")
		testing.expect(t, app_has_label_containing(&app, "genmai-310M"), "real manifest genmai-310M present")
		testing.expect(t, !app_has_label_containing(&app, "zenz-v3.5-xsmall"), "retired zenz hidden on Models page")
		testing.expect(t, !app_has_label_containing(&app, "nagamochi-v1-stage2"), "retired nagamochi hidden on Models page")
		px_m, e2 := paint.capture(&painter, paint.Scene{
			scene      = &app.scene,
			generation = app.generation,
			width      = app.width,
			height     = app.height,
			scale      = scale,
			clear      = {0.96, 0.96, 0.97, 1.0},
			labels     = app.labels[:],
		})
		testing.expect_value(t, e2, paint.Error.None)
		defer paint.release(&px_m)

		want_w := int(app.width * scale)
		want_h := int(app.height * scale)
		testing.expect_value(t, px_s.width, want_w)
		testing.expect_value(t, px_s.height, want_h)
		testing.expect_value(t, px_m.width, want_w)
		testing.expect_value(t, px_m.height, want_h)

		diffs := 0
		for i := 0; i < len(px_s.data) && i < len(px_m.data); i += 4 {
			if px_s.data[i] != px_m.data[i] || px_s.data[i+1] != px_m.data[i+1] || px_s.data[i+2] != px_m.data[i+2] {
				diffs += 1
			}
		}
		testing.expect(t, diffs > 1000, "Settings and Models pages render distinct pixels")
	}
}

// 6. LP13 reproduction: releasing Cancel after a download fails/finishes must NEVER start a new download.
@(test)
test_lp13_cancel_release_never_starts_download :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page  = .Models,
		manifest_path = fx.manifest_bad,
		base_url      = fx.base_url,
	}), "app_init")
	defer app_destroy(&app)

	// Simulate active download for model 0.
	sync.mutex_lock(&app.downloads.shared.mutex)
	app.downloads.shared.active = true
	app.downloads.shared.model_index = 0
	app.downloads.shared.stage = .Downloading
	app.downloads.shared.version = 10
	sync.mutex_unlock(&app.downloads.shared.mutex)
	_ = app_poll_download(&app)
	testing.expect(t, app_has_label_containing(&app, "Cancel"), "Cancel button visible")

	// Find Cancel button rect and press down (without releasing).
	cancel_rect, ok_r := app_control_rect(&app, ID_MODEL_CANCEL_BASE)
	testing.expect(t, ok_r, "cancel rect found")
	cx := f64(cancel_rect.left) + f64(cancel_rect.width) * 0.5
	cy := f64(cancel_rect.top) + f64(cancel_rect.height) * 0.5
	app_handle_pointer(&app, window.Pointer{kind = .Down, x = cx, y = cy, click_count = 1})

	// Before pointer-up, download fails terminally and UI polls/redraws.
	sync.mutex_lock(&app.downloads.shared.mutex)
	app.downloads.shared.active = false
	app.downloads.shared.finished = true
	app.downloads.shared.stage = .Failed
	app.downloads.shared.result_ok = false
	err_txt := "simulated failure"
	copy(app.downloads.shared.error_buf[:len(err_txt)], err_txt)
	app.downloads.shared.error_len = len(err_txt)
	app.downloads.shared.version = 11
	sync.mutex_unlock(&app.downloads.shared.mutex)
	_ = app_poll_download(&app)
	testing.expect(t, app_has_label_containing(&app, "simulated failure"), "error shown before release")

	// Release at the exact same coordinates after terminal Failed.
	app_handle_pointer(&app, window.Pointer{kind = .Up, x = cx, y = cy, click_count = 1})

	testing.expect(t, app.downloads.worker == nil, "LP13: releasing Cancel after Failed must not start a new worker")
	testing.expect(t, !app.dl_snap.active, "LP13: download must remain inactive after Cancel release")
	testing.expect(t, app_has_label_containing(&app, "simulated failure"), "LP13: terminal error must remain visible")

	// Repeat for terminal Done and terminal Cancelled transitions between press and release,
	// plus stale-scene release (without polling between terminal transition and pointer-up).
	for term_stage in ([2]model_fetch.Stage{.Done, .Cancelled}) {
		sync.mutex_lock(&app.downloads.shared.mutex)
		app.downloads.shared.active = true
		app.downloads.shared.finished = false
		app.downloads.shared.download_id += 1
		app.downloads.shared.model_index = 0
		app.downloads.shared.stage = .Downloading
		app.downloads.shared.version += 1
		sync.mutex_unlock(&app.downloads.shared.mutex)
		_ = app_poll_download(&app)

		cr, ok_c := app_control_rect(&app, ID_MODEL_CANCEL_BASE)
		testing.expect(t, ok_c, "cancel rect found for terminal transition test")
		tx := f64(cr.left) + f64(cr.width) * 0.5
		ty := f64(cr.top) + f64(cr.height) * 0.5
		app_handle_pointer(&app, window.Pointer{kind = .Down, x = tx, y = ty, click_count = 1})

		sync.mutex_lock(&app.downloads.shared.mutex)
		app.downloads.shared.active = false
		app.downloads.shared.finished = true
		app.downloads.shared.stage = term_stage
		app.downloads.shared.result_ok = (term_stage == .Done)
		app.downloads.shared.result_cancelled = (term_stage == .Cancelled)
		app.downloads.shared.version += 1
		sync.mutex_unlock(&app.downloads.shared.mutex)
		if term_stage == .Done {
			_ = app_poll_download(&app)
		}
		// Release at the same coordinates (both polled Done and unpolled stale-scene Cancelled).
		app_handle_pointer(&app, window.Pointer{kind = .Up, x = tx, y = ty, click_count = 1})
		testing.expect(t, app.downloads.worker == nil, "LP13: releasing Cancel never starts a download")
		testing.expect(t, !app.dl_snap.active || term_stage == .Cancelled, "LP13: no new active download")
		if term_stage == .Cancelled {
			_ = app_poll_download(&app)
			testing.expect(t, !app.dl_snap.active && app.downloads.worker == nil, "LP13: unpolled Cancel release never starts download")
		}
	}
}

// 7. LP14 reproduction: UI saving one field must preserve changes made by another writer,
//    preserve large numbers losslessly, and refuse to overwrite an unreadable file.
@(test)
test_lp14_ui_save_preserves_concurrent_writer :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)
	seed := `{"live": true, "model": "genmai-90M", "context": true, "punctuation": "kuten_touten", "future_big": 18446744073709551615}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed) == nil, "seed settings")

	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok}), "app_init")
	defer app_destroy(&app)

	// Another writer updates context=false on disk while the window is open.
	external := `{"live": true, "model": "genmai-90M", "context": false, "punctuation": "comma_period", "future_big": 18446744073709551615}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)external) == nil, "external write")

	// User clicks ONLY Live toggle in the window.
	testing.expect(t, app_click_control(&app, ID_TOGGLE_LIVE), "click Live toggle")

	reloaded := settings.load(sf_path, context.allocator)
	testing.expect_value(t, reloaded.status, settings.Load_Status.Ok)
	testing.expect_value(t, reloaded.settings.live, false)
	testing.expect_value(t, reloaded.settings.use_context, false)
	testing.expect_value(t, reloaded.settings.punctuation, settings.Punctuation.Comma_Period)

	raw_after, rerr := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr == nil, "read raw settings after UI save")
	defer delete(raw_after)
	testing.expect(t, strings.contains(string(raw_after), "18446744073709551615"), "large number preserved after UI save")

	// Unreadable settings file: clicking in UI must fail save without overwriting the file.
	cpath, _ := strings.clone_to_cstring(sf_path, context.allocator)
	defer delete(cpath)
	testing.expect(t, posix.chmod(cpath, {}) == .OK, "chmod 0000")
	defer _ = posix.chmod(cpath, {.IRUSR, .IWUSR})
	testing.expect(t, app_click_control(&app, ID_TOGGLE_LIVE), "click Live on unreadable file")
	testing.expect(t, app.save_error != .None, "UI records save error on unreadable file")
	_ = posix.chmod(cpath, {.IRUSR, .IWUSR})
	still_there, serr2 := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, serr2 == nil, "read back unreadable file")
	defer delete(still_there)
	testing.expect_value(t, string(still_there), string(raw_after))
}

// 7b. LP16/LM6 UI test: Missing, truncated 48B (Invalid), and intact (Installed) badges & actions.
@(test)
test_lp16_ui_model_page_states_missing_invalid_installed :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	// 1. Missing: Not installed + Download.
	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Models, manifest_path = fx.manifest_ok, base_url = fx.base_url}), "app_init missing")
	defer app_destroy(&app)
	testing.expect_value(t, app.models[0].install_state, model_fetch.Install_State.Missing)
	testing.expect(t, !app.models[0].installed, "missing is not installed")
	testing.expect(t, app_has_label_containing(&app, "Not installed"), "Not installed shown")
	testing.expect(t, app_has_label_containing(&app, "Download") && !app_has_label_containing(&app, "Re-download"), "Download offered for missing")

	// 2. 48-byte truncated file with matching adapter name -> Invalid file + Download (NEVER Installed or Re-download!).
	mdir, _ := filepath.join({fx.konbu_home, "models", "tiny-gpt2"}, context.allocator)
	wpath, _ := filepath.join({mdir, "konbu.weights"}, context.allocator)
	defer { delete(mdir); delete(wpath) }
	testing.expect(t, model_fetch.mkdir_p(mdir), "mkdir model dir")
	buf48: [48]u8
	copy(buf48[0:8], "KNBWGHT1")
	copy(buf48[16:20], gpt2.ADAPTER_NAME)
	testing.expect(t, os.write_entire_file(wpath, buf48[:]) == nil, "write 48B truncated weights")

	testing.expect(t, app_click_control(&app, ID_TAB_SETTINGS), "switch to Settings")
	testing.expect(t, app_click_control(&app, ID_TAB_MODELS), "switch back to Models to refresh")
	testing.expect_value(t, app.models[0].install_state, model_fetch.Install_State.Invalid)
	testing.expect(t, !app.models[0].installed, "48B truncated must not be installed")
	testing.expect(t, app_has_label_containing(&app, "Invalid file"), "Invalid file badge shown")
	testing.expect(t, !app_has_label_containing(&app, "Installed"), "Installed badge must NOT be shown")
	testing.expect(t, app_has_label_containing(&app, "Download") && !app_has_label_containing(&app, "Re-download"), "Download (not Re-download) offered for invalid file")

	// 3. Real fetch installs intact weights -> Installed + Re-download.
	rf := model_fetch.fetch_model(model_fetch.Fetch_Options{
		model_name      = "tiny-gpt2",
		out_dir         = app.paths.models_dir,
		manifest_path   = fx.manifest_ok,
		base_url        = fx.base_url,
		config_override = &fx.cfg,
	})
	defer delete(rf.err_msg)
	testing.expect(t, rf.ok, rf.err_msg)

	testing.expect(t, app_click_control(&app, ID_TAB_SETTINGS), "switch to Settings")
	testing.expect(t, app_click_control(&app, ID_TAB_MODELS), "switch back to Models to refresh")
	testing.expect_value(t, app.models[0].install_state, model_fetch.Install_State.Installed)
	testing.expect(t, app.models[0].installed, "intact weights reported installed")
	testing.expect(t, app_has_label_containing(&app, "Installed"), "Installed badge shown")
	testing.expect(t, app_has_label_containing(&app, "Re-download"), "Re-download offered for intact file")
}

// 8. LP17 reproduction: at multiple window sizes (720x320, 420x260, 320x240, 720x560),
//    all controls, warning/status messages, and licence/size/source disclosures of every model
//    are reachable via scroll wheel, keyboard, and scrollbar and remain hit-testable.
@(test)
test_lp17_small_window_controls_and_disclosure_reachable :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	// Seed a broken settings.json so the warning banner is also present in height calculations.
	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)string("{broken")) == nil, "seed broken settings")

	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json"}), "app_init")
	defer app_destroy(&app)

	// Also simulate a failed download status message on model 1 so progress/error height is included.
	app.dl_snap.model_index = 1
	app.dl_snap.stage = .Failed
	err_msg := "download stalled"
	copy(app.dl_snap.error_buf[:len(err_msg)], err_msg)
	app.dl_snap.error_len = len(err_msg)

	sizes := [4][2]f64{{MIN_WIDTH, MIN_HEIGHT}, {420.0, 260.0}, {720.0, 320.0}, {720.0, 560.0}}
	for sz in sizes {
		w, h := sz[0], sz[1]
		app.width = w
		app.height = h
		app.page = .Settings
		app.scroll_y[.Settings] = 0
		testing.expect(t, app_rebuild_scene(&app), "rebuild settings")

		// Top bar tabs and scrollbar must stay strictly within window width.
		ts, has_ts := app_control_rect(&app, ID_TAB_SETTINGS)
		tm, has_tm := app_control_rect(&app, ID_TAB_MODELS)
		testing.expect(t, has_ts && has_tm, "tabs present")
		testing.expect(t, f64(ts.left + ts.width) <= w && f64(tm.left + tm.width) <= w, "LP17: tabs inside window width")
		if app_max_scroll(&app) > 0.5 {
			sb, has_sb := app_control_rect(&app, ID_SCROLLBAR_TRACK)
			testing.expect(t, has_sb && f64(sb.left + sb.width) <= w && f64(sb.top + sb.height) <= h, "LP17: scrollbar inside window bounds")
		}

		// Scroll down with real scroll-wheel events to reach Punctuation & footer status.
		for _ in 0 ..< 16 {
			app_handle_scroll(&app, window.Scroll{x = w * 0.5, y = h * 0.5, dy = -48.0, precise = true})
		}
		testing.expect(t, app.scroll_y[.Settings] == app_max_scroll(&app), "LP17: settings reaches exact max scroll")
		pr, has_p := app_control_rect(&app, ID_PUNCT_COMMA_PERIOD)
		testing.expect(t, has_p, "punctuation control reachable at small size")
		testing.expect(t, f64(pr.top) >= TOP_BAR_HEIGHT && f64(pr.top + pr.height) <= h && f64(pr.left + pr.width) <= w, "LP17: punctuation inside viewport")
		// Footer status message must be reachable inside viewport at bottom of Settings.
		saw_status := false
		for lbl in app.labels {
			if strings.contains(lbl.text, "Broken settings.json") || strings.contains(lbl.text, "Settings") || strings.contains(lbl.text, "defaults") {
				if f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= h + 0.5 {
					saw_status = true
				}
			}
		}
		testing.expect(t, saw_status, "LP17: footer status reachable inside viewport")

		// Scroll back to top via Home key and verify broken banner is visible.
		_ = app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_HOME})
		testing.expect(t, app_has_label_containing(&app, "broken"), "LP17: broken banner reachable at top")

		// Switch to Models page and verify both models' Licence, Size, Source, error message, and Download buttons are reachable.
		testing.expect(t, app_click_control(&app, ID_TAB_MODELS), "switch to Models")
		app.scroll_y[.Models] = 0
		testing.expect(t, app_rebuild_scene(&app), "rebuild models at top")

		saw_m0_size, saw_m0_base, saw_m0_lic, saw_m0_src, saw_m0_btn := false, false, false, false, false
		saw_m1_size, saw_m1_base, saw_m1_lic, saw_m1_src, saw_m1_btn, saw_m1_err := false, false, false, false, false, false

		// Scan top-to-bottom via scroll steps.
		max_sc := app_max_scroll(&app)
		steps := 16
		for step in 0 ..= steps {
			target_y := max_sc * f64(step) / f64(steps)
			app_set_scroll(&app, target_y)

			for lbl in app.labels {
				in_view := f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= h + 0.5
				if !in_view { continue }
				if strings.contains(lbl.text, "Size:") {
					if target_y <= max_sc * 0.5 { saw_m0_size = true } else { saw_m1_size = true }
					if max_sc == 0 { saw_m0_size = true; saw_m1_size = true }
				}
				if strings.contains(lbl.text, "Base model:") {
					if target_y <= max_sc * 0.5 { saw_m0_base = true } else { saw_m1_base = true }
					if max_sc == 0 { saw_m0_base = true; saw_m1_base = true }
				}
				if strings.contains(lbl.text, "Licence:") {
					if target_y <= max_sc * 0.5 { saw_m0_lic = true } else { saw_m1_lic = true }
					if max_sc == 0 { saw_m0_lic = true; saw_m1_lic = true }
				}
				if strings.contains(lbl.text, "genmai-90M") && (strings.contains(lbl.text, "Source:") || strings.contains(lbl.text, "huggingface.co") || strings.contains(lbl.text, "resolve/")) {
					saw_m0_src = true
				}
				if strings.contains(lbl.text, "huggingface.co") && target_y <= max_sc * 0.5 {
					saw_m0_src = true
				}
				if strings.contains(lbl.text, "genmai-310M") && (strings.contains(lbl.text, "Source:") || strings.contains(lbl.text, "huggingface.co") || strings.contains(lbl.text, "resolve/")) {
					saw_m1_src = true
				}
				if strings.contains(lbl.text, "huggingface.co") && (target_y > max_sc * 0.5 || max_sc == 0) {
					saw_m1_src = true
				}
				if strings.contains(lbl.text, "download stalled") {
					saw_m1_err = true
				}
			}
			if r0, ok0 := app_control_rect(&app, ID_MODEL_ACTION_BASE); ok0 && f64(r0.top) >= TOP_BAR_HEIGHT && f64(r0.top + r0.height) <= h && f64(r0.left + r0.width) <= w {
				saw_m0_btn = true
			}
			if r1, ok1 := app_control_rect(&app, ID_MODEL_ACTION_BASE + 1); ok1 && f64(r1.top) >= TOP_BAR_HEIGHT && f64(r1.top + r1.height) <= h && f64(r1.left + r1.width) <= w {
				saw_m1_btn = true
			}
		}

		testing.expect(t, saw_m0_size && saw_m0_base && saw_m0_lic && saw_m0_src && saw_m0_btn, "LP17: model 0 disclosure & button reachable")
		testing.expect(t, saw_m1_size && saw_m1_base && saw_m1_lic && saw_m1_src && saw_m1_btn && saw_m1_err, "LP17: model 1 disclosure, error & button reachable")
	}

	// Verify scene/scroll alignment even at sub-minimum synthetic sizes (720x120 and 200x320):
	// app_rebuild_scene must never clamp scroll_y short of app_max_scroll, and tabs/scrollbar stay inside bounds.
	app.width = 720.0
	app.height = 120.0
	app.page = .Settings
	testing.expect(t, app_rebuild_scene(&app), "rebuild settings 720x120")
	_ = app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_END})
	testing.expect_value(t, app.scroll_y[.Settings], app_max_scroll(&app))
	saw_120_status := false
	for lbl in app.labels {
		if strings.contains(lbl.text, "Broken settings.json") && f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= 120.5 {
			saw_120_status = true
		}
	}
	testing.expect(t, saw_120_status, "LP17: 720x120 END reaches footer status inside 120px viewport")

	app.page = .Models
	app.dl_snap.model_index = max(0, app.model_count - 1)
	testing.expect(t, app_rebuild_scene(&app), "rebuild models 720x120")
	_ = app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_END})
	testing.expect_value(t, app.scroll_y[.Models], app_max_scroll(&app))
	saw_120_err := false
	for lbl in app.labels {
		if strings.contains(lbl.text, "download stalled") && f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= 120.5 {
			saw_120_err = true
		}
	}
	testing.expect(t, saw_120_err, "LP17: 720x120 END reaches last model error inside 120px viewport")

	app.width = 200.0
	app.height = 320.0
	app.page = .Models
	testing.expect(t, app_rebuild_scene(&app), "rebuild models 200x320")
	tm200, has_tm200 := app_control_rect(&app, ID_TAB_MODELS)
	sb200, has_sb200 := app_control_rect(&app, ID_SCROLLBAR_TRACK)
	testing.expect(t, has_tm200 && f64(tm200.left + tm200.width) <= 200.0, "LP17: Models tab fits inside 200px width")
	testing.expect(t, has_sb200 && f64(sb200.left + sb200.width) <= 200.0, "LP17: scrollbar fits inside 200px width")

	// Verify clicking a scrolled-into-view Punctuation button actually saves the change at 720x320.
	app.width = 720.0
	app.height = 320.0
	app.page = .Settings
	testing.expect(t, app_rebuild_scene(&app), "rebuild settings 720x320")
	_ = app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_END})
	testing.expect(t, app_click_control(&app, ID_PUNCT_COMMA_PERIOD), "click scrolled-into-view punctuation button")
	testing.expect_value(t, app.cfg.punctuation, settings.Punctuation.Comma_Period)

	// Verify the real native NSWindow enforces MIN_WIDTH x MIN_HEIGHT via gekko/window.
	Min_Check :: struct {
		t:       ^testing.T,
		checked: bool,
		min_w:   f64,
		min_h:   f64,
		ok:      bool,
	}
	mc := Min_Check{t = t}
	min_step :: proc(a: ^App, w: ^window.Window) {
		m := (^Min_Check)(a.config.unattended_user)
		assert_unattended_inert(m.t, w)
		if !m.checked && a.draws >= 1 {
			m.min_w, m.min_h, m.ok = window.content_min_size(w)
			m.checked = true
			window.request_close(w)
		}
	}
	app_min: App
	res_min, ok_min := run_ui(&app_min, App_Config{
		initial_page    = .Settings,
		manifest_path   = fx.manifest_ok,
		unattended      = true,
		unattended_step = min_step,
		unattended_user = &mc,
	})
	defer app_destroy(&app_min)
	testing.expect(t, ok_min && window.result_ok(res_min), "min-size unattended session ok")
	testing.expect(t, mc.checked && mc.ok, "queried native contentMinSize")
	testing.expect_value(t, mc.min_w, MIN_WIDTH)
	testing.expect_value(t, mc.min_h, MIN_HEIGHT)
}

// 9. LL1 UI reproduction: application quit (Dock / logout) must cancel and join any active download.
@(test)
test_ll1_ui_quit_cancels_and_joins_active_download :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	Quit_State :: struct {
		t:           ^testing.T,
		stage:       int,
		in_download: u32, // atomic
		cancel_ptr:  ^u32,
		quit_ok:     bool,
		worker_gone: bool,
	}
	qs := Quit_State{t = t}

	quit_progress_hook :: proc(p: model_fetch.Progress, user: rawptr) {
		s := (^Quit_State)(user)
		if p.stage == .Downloading && sync.atomic_load_explicit(&s.in_download, .Acquire) == 0 {
			sync.atomic_store_explicit(&s.in_download, 1, .Release)
			start := time.tick_now()
			for s.cancel_ptr != nil && sync.atomic_load_explicit(s.cancel_ptr, .Acquire) == 0 {
				if time.tick_since(start) > 5 * time.Second {
					break
				}
				time.sleep(2 * time.Millisecond)
			}
		}
	}

	quit_step :: proc(app: ^App, w: ^window.Window) {
		s := (^Quit_State)(app.config.unattended_user)
		assert_unattended_inert(s.t, w)
		gpu := window.gpu_snapshot(w)
		if s.cancel_ptr == nil && app.downloads.shared != nil {
			s.cancel_ptr = &app.downloads.shared.cancel
		}
		switch s.stage {
		case 0:
			if app.draws >= 1 && gpu.finished >= 1 {
				testing.expect(s.t, app_click_control(app, ID_MODEL_ACTION_BASE), "start download")
				s.stage = 1
			}
		case 1:
			if sync.atomic_load_explicit(&s.in_download, .Acquire) != 0 {
				// Simulate Dock quit / logout asking applicationShouldTerminate:.
				s.quit_ok = window.window_quit_requested()
				s.worker_gone = (app.downloads.worker == nil)
				window.request_close(w)
				s.stage = 2
			}
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page    = .Models,
		manifest_path   = fx.manifest_ok,
		base_url        = fx.base_url,
		unattended      = true,
		config_override = &fx.cfg,
		progress_hook   = quit_progress_hook,
		progress_user   = &qs,
		unattended_step = quit_step,
		unattended_user = &qs,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "quit session ok")
	testing.expect(t, qs.quit_ok, "quit allowed after joining download")
	testing.expect(t, qs.worker_gone, "LL1: download worker must be cancelled and joined during application quit")
}

// 10. G3 acceptance #1 & #6: legacy settings (zenz/nagamochi) load as genmai-90M with a note in
//     the Settings window without overwriting settings.json until save, keeping other + unknown fields;
//     Models page discloses licence, base model, size, and source of both genmai models before download.
@(test)
test_g3_legacy_settings_banner_and_genmai_model_disclosures :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)

	for legacy_name in ([2]string{"zenz-v3.5-xsmall", "nagamochi-v1-stage2"}) {
		seed := strings.concatenate({
			`{"live": false, "model": "`,
			legacy_name,
			`", "context": false, "punctuation": "comma_period", "extra_keep": "yes"}`,
		})
		defer delete(seed)
		testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed) == nil, "seed legacy settings")

		app: App
		testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json"}), "app_init")
		defer app_destroy(&app)

		testing.expect_value(t, app.load_status, settings.Load_Status.Ok)
		testing.expect_value(t, app.cfg.model, settings.Model_Choice.Genmai_90M)
		testing.expect_value(t, app.cfg.live, false)
		testing.expect_value(t, app.cfg.use_context, false)
		testing.expect_value(t, app.cfg.punctuation, settings.Punctuation.Comma_Period)
		testing.expect(t, app.legacy_model != .None, "legacy_model recorded")
		testing.expect(t, app_has_label_containing(&app, legacy_name), "Settings banner names retired model")
		testing.expect(t, app_has_label_containing(&app, "genmai-90M"), "Settings banner names genmai-90M")
		testing.expect(t, app_has_label_containing(&app, "genmai-310M"), "Settings offers genmai-310M")

		// File on disk must NOT be overwritten before the user saves.
		on_disk, rerr := os.read_entire_file_from_path(sf_path, context.allocator)
		testing.expect(t, rerr == nil, "read settings.json before save")
		testing.expect_value(t, string(on_disk), seed)
		delete(on_disk)

		// Models page shows both genmai models with licence, base model, size, and source before download.
		testing.expect(t, app_click_control(&app, ID_TAB_MODELS), "switch to Models")
		testing.expect_value(t, app.model_count, 2)
		testing.expect_value(t, app.models[0].entry.name, "genmai-90M")
		testing.expect_value(t, app.models[1].entry.name, "genmai-310M")
		testing.expect(t, app_has_label_containing(&app, "genmai-90M"), "Models page shows genmai-90M")
		testing.expect(t, app_has_label_containing(&app, "zenz-v3.2-small"), "Models page shows genmai-90M base model")
		testing.expect(t, app_has_label_containing(&app, "CC BY-SA 4.0"), "Models page shows licence")
		app_set_scroll(&app, app_max_scroll(&app))
		testing.expect(t, app_has_label_containing(&app, "genmai-310M"), "Models page shows genmai-310M")
		testing.expect(t, app_has_label_containing(&app, "zenz-v2.5-medium"), "Models page shows genmai-310M base model")

		// Saving in Settings clears the banner and writes genmai-90M while preserving other + unknown fields.
		testing.expect(t, app_click_control(&app, ID_TAB_SETTINGS), "switch back to Settings")
		testing.expect(t, app_click_control(&app, ID_TOGGLE_LIVE), "toggle live to trigger save")
		testing.expect_value(t, app.legacy_model, settings.Legacy_Model.None)

		saved_raw, rerr2 := os.read_entire_file_from_path(sf_path, context.allocator)
		testing.expect(t, rerr2 == nil, "read settings.json after save")
		defer delete(saved_raw)
		saved_str := string(saved_raw)
		testing.expect(t, strings.contains(saved_str, `"genmai-90M"`), "saved model is genmai-90M")
		testing.expect(t, strings.contains(saved_str, `"extra_keep": "yes"`), "unknown field kept after save")
		testing.expect(t, strings.contains(saved_str, `"comma_period"`), "punctuation kept after save")
	}
}

@(private = "file")
count_labels_containing :: proc(app: ^App, substr: string) -> int {
	if app == nil || len(substr) == 0 {
		return 0
	}
	n := 0
	for lbl in app.labels {
		if strings.contains(lbl.text, substr) {
			n += 1
		}
	}
	return n
}

// 11. S08c acceptance #1 & #2: Settings page offers numeric context_range (1..=200) and "Whole line",
//     explains line break vs window wrap, shows a non-destructive note for invalid context_range,
//     persists changes to settings.json, and renders cleanly at narrow widths.
@(test)
test_s08c_settings_context_range_controls_and_invalid_note :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)

	// 1. Seed invalid context_range -> defaults to 40 with a single note banner; file is NOT overwritten until save.
	seed := `{"live": true, "model": "genmai-90M", "context": true, "context_range": "paragraph", "punctuation": "kuten_touten"}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed) == nil, "seed invalid context_range")

	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok}), "app_init")
	defer app_destroy(&app)

	testing.expect_value(t, app.load_status, settings.Load_Status.Ok)
	testing.expect_value(t, app.invalid_context_range, true)
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 40})
	testing.expect_value(t, count_labels_containing(&app, "Invalid context_range"), 1)
	testing.expect(t, app_has_label_containing(&app, "Context range"), "Settings shows Context range card")
	testing.expect(t, app_has_label_containing(&app, "line break"), "Settings explains line break vs window wrap")
	testing.expect(t, app_has_label_containing(&app, "window wraps"), "Settings states not where the window wraps")

	// File on disk must remain untouched before user saves.
	raw_before, rerr0 := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr0 == nil, "read settings before save")
	testing.expect_value(t, string(raw_before), seed)
	delete(raw_before)

	// 2. Click "Whole line" -> saves "line" and clears the invalid note.
	app_set_scroll(&app, app_max_scroll(&app) * 0.5)
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_LINE), "click Whole line")
	testing.expect_value(t, app.cfg.context_range, settings.context_range_line())
	testing.expect_value(t, app.invalid_context_range, false)
	raw_line, rerr1 := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr1 == nil, "read settings after Whole line")
	testing.expect(t, strings.contains(string(raw_line), `"context_range": "line"`), "settings.json wrote \"line\"")
	delete(raw_line)

	// 3. Click preset 80, then fine steppers (-1 -> 79, +10 -> 89), and verify boundary clamping (200 / 1).
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_80), "click 80 preset")
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 80})
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_DEC1), "click -1")
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 79})
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_INC10), "click +10")
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 89})
	raw_num, rerr2 := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr2 == nil, "read settings after numeric update")
	testing.expect(t, strings.contains(string(raw_num), `"context_range": 89`), "settings.json wrote 89")
	delete(raw_num)

	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_200), "click 200 preset")
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_INC10), "click +10 at 200 clamps to 200")
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 200})

	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_20), "click 20 preset")
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_DEC10), "20 -> 10")
	testing.expect(t, app_click_control(&app, ID_CTX_RANGE_DEC10), "10 -> 1 (clamped)")
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 1})

	// 4. Narrow width (320px) still lays out Whole line button within bounds.
	app.width = MIN_WIDTH
	app.height = 560.0
	testing.expect(t, app_rebuild_scene(&app), "rebuild at MIN_WIDTH")
	app_set_scroll(&app, app_max_scroll(&app) * 0.6)
	lr_btn, has_lr := app_control_rect(&app, ID_CTX_RANGE_LINE)
	testing.expect(t, has_lr && f64(lr_btn.left + lr_btn.width) <= MIN_WIDTH, "Whole line button fits in 320px width")

	// 5. Combined retired model + invalid context_range shows both banners once each without overwriting settings.json.
	both_seed := `{"live": true, "model": "zenz-v3.5-xsmall", "context": true, "context_range": "paragraph", "punctuation": "kuten_touten", "keep_both": true}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)both_seed) == nil, "seed combined retired model + invalid context_range")

	app_both: App
	testing.expect(t, app_init(&app_both, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok}), "app_init combined")
	defer app_destroy(&app_both)

	testing.expect_value(t, app_both.load_status, settings.Load_Status.Ok)
	testing.expect_value(t, app_both.legacy_model, settings.Legacy_Model.Zenz_V3_5_XSmall)
	testing.expect_value(t, app_both.invalid_context_range, true)
	testing.expect_value(t, app_both.cfg.model, settings.Model_Choice.Genmai_90M)
	testing.expect_value(t, app_both.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 40})
	testing.expect_value(t, count_labels_containing(&app_both, "zenz-v3.5-xsmall"), 1)
	testing.expect_value(t, count_labels_containing(&app_both, "Invalid context_range"), 1)

	raw_both, rerr_both := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr_both == nil, "read combined settings before save")
	testing.expect_value(t, string(raw_both), both_seed)
	delete(raw_both)

	// Saving clears both banners and persists normalized values while preserving unknown keys.
	testing.expect(t, app_click_control(&app_both, ID_TOGGLE_LIVE), "toggle live to save combined")
	testing.expect_value(t, app_both.legacy_model, settings.Legacy_Model.None)
	testing.expect_value(t, app_both.invalid_context_range, false)
	testing.expect_value(t, count_labels_containing(&app_both, "zenz-v3.5-xsmall"), 0)
	testing.expect_value(t, count_labels_containing(&app_both, "Invalid context_range"), 0)

	raw_both_saved, rerr_both_saved := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr_both_saved == nil, "read combined settings after save")
	defer delete(raw_both_saved)
	saved_both_str := string(raw_both_saved)
	testing.expect(t, strings.contains(saved_both_str, `"genmai-90M"`), "saved model is genmai-90M")
	testing.expect(t, strings.contains(saved_both_str, `"context_range": 40`), "saved context_range is 40")
	testing.expect(t, strings.contains(saved_both_str, `"keep_both": true`), "unknown key kept")
}

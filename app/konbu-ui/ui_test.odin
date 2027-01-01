#+test
#+build darwin
package konbu_ui

// Unattended gekko window tests for konbu-ui (Settings page and Models page).
// Run inline on the main thread (`-define:ODIN_TEST_INLINE=true`) with fatal bad-memory checks.
// Every test uses a temporary KONBU_HOME and local file:// URLs; never touches ~/Library.

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

import paint "gekko:scene_paint"
import gtext "gekko:text"
import ui "gekko:ui"
import window "gekko:window"

import "konbu:correct"
import "konbu:dictfile"
import "konbu:engine"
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

				app_set_scroll(app, app_max_scroll(app))
				testing.expect(s.t, app_click_control(app, ID_LATIN_KEYS_US), "click latin_keys us")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.latin_keys, settings.Latin_Keys.US)

				testing.expect(s.t, app_click_control(app, ID_LATIN_KEYS_EVENT), "click latin_keys event")
				r = settings.load(s.sf_path, context.allocator)
				testing.expect_value(s.t, r.settings.latin_keys, settings.Latin_Keys.Event)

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
			testing.expect(s.t, app_has_label_containing(app, "破損"), "warning banner shown")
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
				size_str := fmt.aprintf("%d B", g.fx.total_bytes, allocator = context.allocator)
				defer delete(size_str)
				testing.expect(g.t, app_has_label_containing(app, "CC BY-SA 4.0 test licence"), "licence shown before download")
				testing.expect(g.t, app_has_label_containing(app, size_str), "size shown before download")
				testing.expect(g.t, app_has_label_containing(app, g.fx.base_url), "source URL shown before download")
				testing.expect(g.t, app_has_label_containing(app, "example/tiny-gpt2"), "repository shown before download")
				testing.expect(g.t, app_has_label_containing(app, TEXT_BADGE_MISSING), "not installed badge shown")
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
				testing.expect(g.t, app_has_label_containing(app, TEXT_BADGE_INSTALLED), "Installed badge shown")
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
				testing.expect(s.t, app_has_label_containing(app, "エラー:"), "error prefix shown")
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
				testing.expect(s.t, app_has_label_containing(app, TEXT_CANCEL_BTN), "Cancel button shown while downloading")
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
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json", unattended = true, has_user_dict_override = true}), "app_init")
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
		testing.expect(t, app_has_label_containing(&app, "ベースモデル:"), "real manifest base model present")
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
		initial_page           = .Models,
		manifest_path          = fx.manifest_bad,
		base_url               = fx.base_url,
		unattended             = true,
		has_user_dict_override = true,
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
	testing.expect(t, app_has_label_containing(&app, TEXT_CANCEL_BTN), "Cancel button visible")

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
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok, unattended = true, has_user_dict_override = true}), "app_init")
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
	testing.expect(t, app_init(&app, App_Config{initial_page = .Models, manifest_path = fx.manifest_ok, base_url = fx.base_url, unattended = true, has_user_dict_override = true}), "app_init missing")
	defer app_destroy(&app)
	testing.expect_value(t, app.models[0].install_state, model_fetch.Install_State.Missing)
	testing.expect(t, !app.models[0].installed, "missing is not installed")
	testing.expect(t, app_has_label_containing(&app, TEXT_BADGE_MISSING), "Not installed shown")
	testing.expect(t, app_has_label_containing(&app, TEXT_BTN_DOWNLOAD) && !app_has_label_containing(&app, TEXT_BTN_REDOWNLOAD), "Download offered for missing")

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
	testing.expect(t, app_has_label_containing(&app, TEXT_BADGE_INVALID), "Invalid file badge shown")
	testing.expect(t, !app_has_label_containing(&app, TEXT_BADGE_INSTALLED), "Installed badge must NOT be shown")
	testing.expect(t, app_has_label_containing(&app, TEXT_BTN_DOWNLOAD) && !app_has_label_containing(&app, TEXT_BTN_REDOWNLOAD), "Download (not Re-download) offered for invalid file")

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
	testing.expect(t, app_has_label_containing(&app, TEXT_BADGE_INSTALLED), "Installed badge shown")
	testing.expect(t, app_has_label_containing(&app, TEXT_BTN_REDOWNLOAD), "Re-download offered for intact file")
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
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json", unattended = true, has_user_dict_override = true}), "app_init")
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

		// Scroll down with real scroll-wheel events to reach latin_keys, learn_choices & footer status.
		saw_latin := false
		for _ in 0 ..< 48 {
			app_handle_scroll(&app, window.Scroll{x = w * 0.5, y = h * 0.5, dy = -48.0, precise = true})
			if lr_btn, has_l := app_control_rect(&app, ID_LATIN_KEYS_US); has_l {
				if f64(lr_btn.top) >= TOP_BAR_HEIGHT && f64(lr_btn.top + lr_btn.height) <= h && f64(lr_btn.left + lr_btn.width) <= w {
					saw_latin = true
				}
			}
		}
		testing.expect(t, saw_latin, "LP17: latin_keys reachable inside viewport during scroll")
		testing.expect(t, app.scroll_y[.Settings] == app_max_scroll(&app), "LP17: settings reaches exact max scroll")
		lc_btn, has_lc := app_control_rect(&app, ID_TOGGLE_LEARN_CHOICES)
		testing.expect(t, has_lc, "learn_choices toggle reachable at small size")
		testing.expect(t, f64(lc_btn.top) >= TOP_BAR_HEIGHT && f64(lc_btn.top + lc_btn.height) <= h && f64(lc_btn.left + lc_btn.width) <= w, "LP17: learn_choices inside viewport")
		del_btn, has_del := app_control_rect(&app, ID_CHOICES_DELETE_ASK)
		testing.expect(t, has_del, "choices delete button reachable at small size")
		testing.expect(t, f64(del_btn.top) >= TOP_BAR_HEIGHT && f64(del_btn.top + del_btn.height) <= h && f64(del_btn.left + del_btn.width) <= w, "LP17: choices delete inside viewport")
		// Footer status message must be reachable inside viewport at bottom of Settings.
		saw_status := false
		for lbl in app.labels {
			if strings.contains(lbl.text, "settings.json が破損") || strings.contains(lbl.text, "設定") || strings.contains(lbl.text, "既定値") {
				if f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= h + 0.5 {
					saw_status = true
				}
			}
		}
		testing.expect(t, saw_status, "LP17: footer status reachable inside viewport")

		// Scroll back to top via Home key and verify broken banner is visible.
		_ = app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_HOME})
		testing.expect(t, app_has_label_containing(&app, "破損"), "LP17: broken banner reachable at top")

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
				if strings.contains(lbl.text, "サイズ:") {
					if target_y <= max_sc * 0.5 { saw_m0_size = true } else { saw_m1_size = true }
					if max_sc == 0 { saw_m0_size = true; saw_m1_size = true }
				}
				if strings.contains(lbl.text, "ベースモデル:") {
					if target_y <= max_sc * 0.5 { saw_m0_base = true } else { saw_m1_base = true }
					if max_sc == 0 { saw_m0_base = true; saw_m1_base = true }
				}
				if strings.contains(lbl.text, "ライセンス:") {
					if target_y <= max_sc * 0.5 { saw_m0_lic = true } else { saw_m1_lic = true }
					if max_sc == 0 { saw_m0_lic = true; saw_m1_lic = true }
				}
				if strings.contains(lbl.text, "genmai-90M") && (strings.contains(lbl.text, "取得元:") || strings.contains(lbl.text, "huggingface.co") || strings.contains(lbl.text, "resolve/")) {
					saw_m0_src = true
				}
				if strings.contains(lbl.text, "huggingface.co") && target_y <= max_sc * 0.5 {
					saw_m0_src = true
				}
				if strings.contains(lbl.text, "genmai-310M") && (strings.contains(lbl.text, "取得元:") || strings.contains(lbl.text, "huggingface.co") || strings.contains(lbl.text, "resolve/")) {
					saw_m1_src = true
				}
				if strings.contains(lbl.text, "huggingface.co") && (target_y > max_sc * 0.5 || max_sc == 0) {
					saw_m1_src = true
				}
				if strings.contains(lbl.text, "タイムアウト") {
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
		if strings.contains(lbl.text, "settings.json が破損") && f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= 120.5 {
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
		if strings.contains(lbl.text, "タイムアウト") && f64(lbl.clip.top) >= TOP_BAR_HEIGHT && f64(lbl.clip.top + lbl.clip.height) <= 120.5 {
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
	app.scroll_y[.Settings] = 0
	testing.expect(t, app_rebuild_scene(&app), "rebuild settings 720x320")
	// Scroll until the punctuation row is in view (it sits above Space-after-English and Latin-keys).
	for _ in 0 ..< 24 {
		if r, ok := app_control_rect(&app, ID_PUNCT_COMMA_PERIOD); ok && r.height >= 20.0 {
			break
		}
		_ = app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_DOWN})
	}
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
		testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json", unattended = true, has_user_dict_override = true}), "app_init")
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

	// 1. Seed invalid context_range -> defaults to 80 with a single note banner; file is NOT overwritten until save.
	seed := `{"live": true, "model": "genmai-90M", "context": true, "context_range": "paragraph", "punctuation": "kuten_touten"}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed) == nil, "seed invalid context_range")

	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok, unattended = true, has_user_dict_override = true}), "app_init")
	defer app_destroy(&app)

	testing.expect_value(t, app.load_status, settings.Load_Status.Ok)
	testing.expect_value(t, app.invalid_context_range, true)
	testing.expect_value(t, app.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 80})
	testing.expect_value(t, count_labels_containing(&app, "context_range が無効"), 1)
	testing.expect(t, app_has_label_containing(&app, TEXT_SETTINGS_CTX_RNG_TITLE), "Settings shows Context range card")
	testing.expect(t, app_has_label_containing(&app, "改行まで参照"), "Settings explains line break vs window wrap")
	testing.expect(t, app_has_label_containing(&app, "画面の折り返しではなく"), "Settings states not where the window wraps")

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
	testing.expect(t, scroll_to_control_visible(&app, ID_CTX_RANGE_LINE), "scroll to Whole line button at MIN_WIDTH")
	lr_btn, has_lr := app_control_rect(&app, ID_CTX_RANGE_LINE)
	testing.expect(t, has_lr && f64(lr_btn.left + lr_btn.width) <= MIN_WIDTH, "Whole line button fits in 320px width")

	// 5. Combined retired model + invalid context_range shows both banners once each without overwriting settings.json.
	both_seed := `{"live": true, "model": "zenz-v3.5-xsmall", "context": true, "context_range": "paragraph", "punctuation": "kuten_touten", "keep_both": true}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)both_seed) == nil, "seed combined retired model + invalid context_range")

	app_both: App
	testing.expect(t, app_init(&app_both, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok, unattended = true, has_user_dict_override = true}), "app_init combined")
	defer app_destroy(&app_both)

	testing.expect_value(t, app_both.load_status, settings.Load_Status.Ok)
	testing.expect_value(t, app_both.legacy_model, settings.Legacy_Model.Zenz_V3_5_XSmall)
	testing.expect_value(t, app_both.invalid_context_range, true)
	testing.expect_value(t, app_both.cfg.model, settings.Model_Choice.Genmai_90M)
	testing.expect_value(t, app_both.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 80})
	testing.expect_value(t, count_labels_containing(&app_both, "zenz-v3.5-xsmall"), 1)
	testing.expect_value(t, count_labels_containing(&app_both, "context_range が無効"), 1)

	raw_both, rerr_both := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr_both == nil, "read combined settings before save")
	testing.expect_value(t, string(raw_both), both_seed)
	delete(raw_both)

	// Saving clears both banners and persists normalized values while preserving unknown keys.
	testing.expect(t, app_click_control(&app_both, ID_TOGGLE_LIVE), "toggle live to save combined")
	testing.expect_value(t, app_both.legacy_model, settings.Legacy_Model.None)
	testing.expect_value(t, app_both.invalid_context_range, false)
	testing.expect_value(t, count_labels_containing(&app_both, "zenz-v3.5-xsmall"), 0)
	testing.expect_value(t, count_labels_containing(&app_both, "context_range が無効"), 0)

	raw_both_saved, rerr_both_saved := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect(t, rerr_both_saved == nil, "read combined settings after save")
	defer delete(raw_both_saved)
	saved_both_str := string(raw_both_saved)
	testing.expect(t, strings.contains(saved_both_str, `"genmai-90M"`), "saved model is genmai-90M")
	testing.expect(t, strings.contains(saved_both_str, `"context_range": 80`), "saved context_range is 80")
	testing.expect(t, strings.contains(saved_both_str, `"keep_both": true`), "unknown key kept")

	// 6. An explicit user-written 40 in settings.json is preserved without warning.
	seed_40 := `{"live": true, "model": "genmai-90M", "context": true, "context_range": 40, "punctuation": "kuten_touten"}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed_40) == nil, "seed explicit 40")
	app_40: App
	testing.expect(t, app_init(&app_40, App_Config{initial_page = .Settings, manifest_path = fx.manifest_ok}), "app_init explicit 40")
	defer app_destroy(&app_40)
	testing.expect_value(t, app_40.load_status, settings.Load_Status.Ok)
	testing.expect_value(t, app_40.invalid_context_range, false)
	testing.expect_value(t, app_40.cfg.context_range, settings.Context_Range{kind = .Chars, chars = 40})
}

// S14: Models page cleanup action previews the exact `model_fetch.plan_clean` list,
// asks for confirmation before deleting, leaves everything intact on Cancel, and
// deletes ONLY the listed files on Confirm (never deleting automatically).
@(test)
test_s14_models_page_clean_preview_cancel_and_delete :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	models_dir, _ := filepath.join({fx.konbu_home, "models"}, context.allocator)
	defer delete(models_dir)
	testing.expect(t, model_fetch.mkdir_p(models_dir), "mkdir models")

	// 1. Install tiny-gpt2 through fetch_model so both konbu.weights and source/* exist.
	fres := model_fetch.fetch_model(model_fetch.Fetch_Options{
		model_name    = "tiny-gpt2",
		out_dir       = models_dir,
		manifest_path = fx.manifest_ok,
		base_url      = fx.base_url,
	})
	defer delete(fres.err_msg)
	testing.expect(t, fres.ok, fres.err_msg)

	// Plant a user file inside tiny-gpt2/source/, a stale staging leftover, and a retired model with a LICENSE.
	user_file, _ := filepath.join({models_dir, "tiny-gpt2", "source", "user-keep.txt"}, context.allocator)
	stale_dir, _ := filepath.join({models_dir, "tiny-gpt2", ".staging-old-1"}, context.allocator)
	stale_file, _ := filepath.join({stale_dir, "partial.tmp"}, context.allocator)
	zenz_dir, _ := filepath.join({models_dir, "zenz-v3.5-xsmall"}, context.allocator)
	zenz_src, _ := filepath.join({zenz_dir, "source"}, context.allocator)
	zenz_w, _ := filepath.join({zenz_dir, "konbu.weights"}, context.allocator)
	zenz_lic, _ := filepath.join({zenz_src, "LICENSE"}, context.allocator)
	sf_path, _ := filepath.join({models_dir, "tiny-gpt2", "source", "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({models_dir, "tiny-gpt2", "konbu.weights"}, context.allocator)
	defer {
		delete(user_file); delete(stale_dir); delete(stale_file)
		delete(zenz_dir); delete(zenz_src); delete(zenz_w); delete(zenz_lic)
		delete(sf_path); delete(w_path)
	}
	testing.expect(t, os.write_entire_file(user_file, transmute([]u8)string("keep")) == nil, "write user file")
	testing.expect(t, model_fetch.mkdir_p(stale_dir), "mkdir stale")
	testing.expect(t, os.write_entire_file(stale_file, transmute([]u8)string("partial")) == nil, "write stale file")
	testing.expect(t, model_fetch.mkdir_p(zenz_src), "mkdir zenz src")
	testing.expect(t, os.write_entire_file(zenz_w, transmute([]u8)string("retired-weights")) == nil, "write zenz weights")
	testing.expect(t, os.write_entire_file(zenz_lic, transmute([]u8)string("Apache 2.0")) == nil, "write zenz licence")

	// Capture authoritative CLI plan to assert UI previews the EXACT same list.
	expected_plan := model_fetch.plan_clean(model_fetch.Clean_Options{
		models_dir    = models_dir,
		manifest_path = fx.manifest_ok,
		chosen_model  = "genmai-90M",
	})
	defer model_fetch.destroy_clean_plan(&expected_plan)
	testing.expect(t, expected_plan.ok && len(expected_plan.items) == 5, "3 sources + 1 stale + 1 retired")

	Step_State :: struct {
		t:             ^testing.T,
		expected_plan: ^model_fetch.Clean_Plan,
		sf_path:       string,
		w_path:        string,
		user_file:     string,
		stale_file:    string,
		zenz_w:        string,
		zenz_lic:      string,
		stage:         int,
		done:          bool,
	}
	st := Step_State{
		t             = t,
		expected_plan = &expected_plan,
		sf_path       = sf_path,
		w_path        = w_path,
		user_file     = user_file,
		stale_file    = stale_file,
		zenz_w        = zenz_w,
		zenz_lic      = zenz_lic,
	}

	step_fn :: proc(app: ^App, w: ^window.Window) {
		s := (^Step_State)(app.config.unattended_user)
		assert_unattended_inert(s.t, w)
		gpu := window.gpu_snapshot(w)
		switch s.stage {
		case 0:
			if app.draws >= 1 && gpu.finished >= 1 {
				// Nothing deleted automatically on opening Models page.
				testing.expect_value(s.t, app.clean_stage, Clean_UI_Stage.Idle)
				testing.expect(s.t, os.exists(s.sf_path) && os.exists(s.stale_file) && os.exists(s.zenz_w), "nothing deleted automatically")

				// Click the single "Clean unused files..." action at the top of the Models page.
				testing.expect(s.t, app_click_control(app, ID_MODEL_CLEAN_SCAN), "click Clean unused files")
				testing.expect_value(s.t, app.clean_stage, Clean_UI_Stage.Preview)
				testing.expect(s.t, app.clean_has_plan, "preview holds plan")
				testing.expect_value(s.t, len(app.clean_plan.items), len(s.expected_plan.items))
				for it, k in s.expected_plan.items {
					testing.expect_value(s.t, app.clean_plan.items[k].rel_path, it.rel_path)
					testing.expect_value(s.t, app.clean_plan.items[k].size, it.size)
					testing.expect_value(s.t, app.clean_plan.items[k].reason, it.reason)
				}

				// Preview shows confirmation prompt and items, and deletes NOTHING yet.
				testing.expect(s.t, app_has_label_containing(app, "未使用ファイル 5件"), "confirmation prompt shown")
				testing.expect(s.t, app_has_label_containing(app, "zenz-v3.5-xsmall/konbu.weights"), "retired model shown in preview")
				testing.expect(s.t, os.exists(s.sf_path) && os.exists(s.stale_file) && os.exists(s.zenz_w), "preview deletes nothing")

				// Clicking Cancel dismisses preview and deletes nothing.
				testing.expect(s.t, app_click_control(app, ID_MODEL_CLEAN_CANCEL), "click Cancel")
				testing.expect_value(s.t, app.clean_stage, Clean_UI_Stage.Idle)
				testing.expect(s.t, os.exists(s.sf_path) && os.exists(s.stale_file) && os.exists(s.zenz_w), "cancel deletes nothing")

				// Scan again and confirm deletion.
				testing.expect(s.t, app_click_control(app, ID_MODEL_CLEAN_SCAN), "click Clean unused files again")
				testing.expect(s.t, app_click_control(app, ID_MODEL_CLEAN_CONFIRM), "click Delete listed files")
				testing.expect_value(s.t, app.clean_stage, Clean_UI_Stage.Done)
				testing.expect_value(s.t, app.clean_is_error, false)
				testing.expect(s.t, app_has_label_containing(app, "未使用ファイル 5件"), "completion summary shown")
				testing.expect(s.t, app_has_label_containing(app, "削除しました"), "deletion confirmed")

				// Exact listed files are gone; weights, user file, and LICENSE remain intact.
				testing.expect(s.t, !os.exists(s.sf_path) && !os.exists(s.stale_file) && !os.exists(s.zenz_w), "listed files deleted")
				testing.expect(s.t, os.exists(s.w_path) && os.exists(s.user_file) && os.exists(s.zenz_lic), "protected files preserved")
				testing.expect(s.t, app.model_count == 1 && app.models[0].installed, "tiny-gpt2 still installed")

				s.done = true
				s.stage = 1
				window.request_close(w)
			}
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page    = .Models,
		manifest_path   = fx.manifest_ok,
		base_url        = fx.base_url,
		unattended      = true,
		unattended_step = step_fn,
		unattended_user = &st,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "unattended S14 UI session succeeded")
	testing.expect(t, st.done, "S14 preview/cancel/delete flow completed")
}

@(private = "file")
ui_rects_overlap :: proc(a, b: ui.Rect) -> bool {
	if a.width <= 0 || a.height <= 0 || b.width <= 0 || b.height <= 0 {
		return false
	}
	return a.left < b.left + b.width - 0.5 &&
		b.left < a.left + a.width - 0.5 &&
		a.top < b.top + b.height - 0.5 &&
		b.top < a.top + a.height - 0.5
}

@(private = "file")
verify_ui_glyphs_present :: proc(t: ^testing.T, sample: string, size_pt: f64) {
	if len(sample) == 0 {
		return
	}
	line: gtext.Line
	err := gtext.line_init(&line, sample, "", size_pt)
	testing.expectf(t, err == .None, "gtext.line_init failed for %q: %v", sample, err)
	if err != .None {
		return
	}
	defer gtext.line_destroy(&line)
	if line.ct_line == nil {
		return
	}
	runs := CT.LineGetGlyphRuns(line.ct_line)
	n_runs := CF.ArrayGetCount(runs)
	testing.expectf(t, n_runs > 0, "no CT runs for %q", sample)
	glyph_buf: [512]CG.Glyph
	for ri in 0 ..< n_runs {
		run := cast(CT.RunRef)CF.ArrayGetValueAtIndex(runs, ri)
		gc := int(CT.RunGetGlyphCount(run))
		testing.expectf(t, gc > 0 && gc <= len(glyph_buf), "unexpected glyph count %d for %q", gc, sample)
		if gc <= 0 || gc > len(glyph_buf) {
			continue
		}
		CT.RunGetGlyphs(run, CF.Range{0, CF.Index(gc)}, &glyph_buf[0])
		for gi in 0 ..< gc {
			testing.expectf(t, glyph_buf[gi] != 0, "missing glyph (.notdef) for %q", sample)
		}
	}
}

@(private = "file")
verify_scene_no_overlap_and_no_unellipsized_cut :: proc(t: ^testing.T, app: ^App, max_width: f64, label_ctx: string) {
	// Verify every control fits horizontally inside [0, max_width].
	for i in 0 ..< app.control_count {
		r := app.controls[i].rect
		testing.expectf(
			t,
			f64(r.left) >= -0.5 && f64(r.left + r.width) <= max_width + 0.5,
			"%s: control %v rect %v exceeds width %.0f",
			label_ctx, app.controls[i].id, r, max_width,
		)
	}

	// Verify no two label clips overlap and every label's CoreText advance fits inside its clip width.
	for i in 0 ..< len(app.labels) {
		a := app.labels[i]
		fnt: gtext.Font
		testing.expect_value(t, gtext.font_init(&fnt, "", a.size_pt), gtext.Error.None)
		m, merr := gtext.font_measure(&fnt, a.text)
		gtext.font_destroy(&fnt)
		testing.expect_value(t, merr, gtext.Error.None)
		right_edge := a.baseline.x + m.advance
		clip_right := f64(a.clip.left + a.clip.width)
		testing.expectf(
			t,
			right_edge <= clip_right + 0.5 && right_edge <= max_width + 0.5,
			"%s: label %q (pt=%.1f) right edge %.1f exceeds clip %.1f / width %.0f",
			label_ctx, a.text, a.size_pt, right_edge, clip_right, max_width,
		)
		for j in i + 1 ..< len(app.labels) {
			b := app.labels[j]
			testing.expectf(
				t,
				!ui_rects_overlap(a.clip, b.clip),
				"%s: label overlap between %q (%v) and %q (%v)",
				label_ctx, a.text, a.clip, b.text, b.clip,
			)
		}
	}
}

// U1: Verify konbu-ui Japanese texts at 320 px (MIN_WIDTH) and 720 px across all 3 pages,
// including 3-digit counts, long single-line truncation with ellipsis, zero overlap, and
// CoreText glyph presence for every Japanese UI string.
@(test)
test_u1_konbu_ui_320px_truncation_overlap_3digit_and_glyphs :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	// Seed combined legacy model + invalid context_range so all Settings banners render.
	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)
	seed := `{"live": true, "model": "zenz-v3.5-xsmall", "context": true, "context_range": "bad", "punctuation": "kuten_touten"}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)seed) == nil, "seed settings")

	app: App
	testing.expect(t, app_init(&app, App_Config{initial_page = .Settings, manifest_path = "models/models.json", unattended = true, has_user_dict_override = true}), "app_init")
	defer app_destroy(&app)

	// Set 3-digit context_range (200) and check Settings page at 320 px and 720 px across scroll positions.
	app.cfg.context_range = settings.Context_Range{kind = .Chars, chars = 200}
	for w in ([2]f64{MIN_WIDTH, DEFAULT_WIDTH}) {
		app.width = w
		app.height = 560.0
		app.page = .Settings
		app.scroll_y[.Settings] = 0
		testing.expect(t, app_rebuild_scene(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Settings top")
		testing.expect(t, app_has_label_containing(&app, TEXT_TAB_SETTINGS), "Settings tab untruncated")
		testing.expect(t, app_has_label_containing(&app, TEXT_TAB_KEYS), "Keys tab untruncated")
		testing.expect(t, app_has_label_containing(&app, TEXT_TAB_MODELS), "Models tab untruncated")
		testing.expect(t, app_has_label_containing(&app, TEXT_TAB_CHECK), "Check tab untruncated")
		app_set_scroll(&app, min(app_max_scroll(&app), 320.0))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Settings mid")
		testing.expect(t, app_has_label_containing(&app, "200文字/側"), "3-digit context range value untruncated")
		testing.expect(t, app_has_label_containing(&app, "-10"), "-10 button untruncated")
		testing.expect(t, app_has_label_containing(&app, "+10"), "+10 button untruncated")
		app_set_scroll(&app, app_max_scroll(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Settings bottom")

		// Also verify Keys page at 320 px and 720 px (top and bottom).
		app.page = .Keys
		app.scroll_y[.Keys] = 0
		testing.expect(t, app_rebuild_scene(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Keys top")
		app_set_scroll(&app, app_max_scroll(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Keys bottom")
	}

	// Check Models page at 320 px with 3-digit download progress, 3-digit cleanup preview (105 items),
	// and 3-digit cleanup summary.
	app.page = .Models
	app.dl_snap.active = true
	app.dl_snap.model_index = 0
	app.dl_snap.stage = .Downloading
	app.dl_snap.file_index = 122
	app.dl_snap.file_count = 456
	fname := "model.safetensors"
	copy(app.dl_snap.file_name_buf[:len(fname)], fname)
	app.dl_snap.file_name_len = len(fname)
	app.dl_snap.bytes_done = 123_400_000
	app.dl_snap.bytes_total = 456_700_000
	app.dl_snap.fraction = 0.27
	// Seed a 105-item clean preview plan to verify 3-digit item count + overflow summary + action buttons at 320 px.
	model_fetch.destroy_clean_plan(&app.clean_plan)
	app.clean_plan = model_fetch.Clean_Plan{
		allocator = app.allocator,
		items     = make([dynamic]model_fetch.Clean_Item, app.allocator),
		ok        = true,
	}
	for ci in 0 ..< 105 {
		append(&app.clean_plan.items, model_fetch.Clean_Item{
			rel_path = fmt.aprintf("genmai-90M/source/shard-%03d.safetensors", ci, allocator = app.allocator),
			size     = 1_000_000,
			reason   = .Verified_Model_Source,
		})
		app.clean_plan.total_bytes += 1_000_000
	}
	app.clean_has_plan = true
	app.clean_stage = .Preview
	for w in ([2]f64{MIN_WIDTH, DEFAULT_WIDTH}) {
		app.width = w
		app.height = 560.0
		app.scroll_y[.Models] = 0
		testing.expect(t, app_rebuild_scene(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Models preview top")
		testing.expect(t, app_has_label_containing(&app, "未使用ファイル 105件"), "3-digit clean preview count shown")
		// Scroll down so the overflow line and confirm/cancel buttons are in the viewport.
		btn_scroll := max(app_max_scroll(&app) - 420.0, 0.0)
		app_set_scroll(&app, btn_scroll)
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Models preview mid")
		// Find exact confirm button position via a full scroll scan if needed.
		app_set_scroll(&app, app_max_scroll(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Models preview bottom")
	}
	// Also verify confirm/cancel buttons and overflow label directly with a tall viewport at 320 px.
	app.width = MIN_WIDTH
	app.height = 3200.0
	app.scroll_y[.Models] = 0
	testing.expect(t, app_rebuild_scene(&app))
	verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, MIN_WIDTH, "Models preview full 320")
	testing.expect(t, app_has_label_containing(&app, "…他 41件"), "3-digit overflow count shown")
	testing.expect(t, app_has_label_containing(&app, TEXT_CLEAN_DELETE_BTN), "Delete button untruncated")
	testing.expect(t, app_has_label_containing(&app, TEXT_CANCEL_BTN), "Cancel button untruncated")
	model_fetch.destroy_clean_plan(&app.clean_plan)
	app.clean_has_plan = false
	app.clean_stage = .Done
	delete(app.clean_msg, app.allocator)
	app.clean_msg = strings.clone("未使用ファイル 128件（999.9 MB）を削除しました。", app.allocator)
	app.dl_snap.active = false
	for w in ([2]f64{MIN_WIDTH, DEFAULT_WIDTH}) {
		app.width = w
		app.height = 560.0
		app.scroll_y[.Models] = 0
		testing.expect(t, app_rebuild_scene(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Models done top")
		testing.expect(t, app_has_label_containing(&app, TEXT_BTN_DOWNLOAD), "Download button untruncated")
		app_set_scroll(&app, app_max_scroll(&app))
		verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, "Models done bottom")
	}

	// Check Check page at 320 px with 3-digit status count and a super-long candidate pill that must truncate with "…".
	app.page = .Check
	st := &app.check
	st.fix.phase = .Showing
	st.fix.count = 1
	st.fix.cursor = 0
	long_alt := "東京都千代田区丸の内一丁目一番地一号から大手町方面への非常に長い変換候補の文字列テスト"
	alts := make([]correct.Finding_Alt, 2, st.allocator)
	alts[0] = correct.Finding_Alt{surface = strings.clone(long_alt, st.allocator), gain = 40000, eligible = true}
	alts[1] = correct.Finding_Alt{surface = strings.clone("公園", st.allocator), gain = 20000, eligible = false}
	f0 := correct.Finding{
		original     = strings.clone("講演", st.allocator),
		reading      = strings.clone("こうえん", st.allocator),
		proposal     = strings.clone(long_alt, st.allocator),
		gain         = 40000,
		eligible     = true,
		alternatives = alts,
	}
	append(&st.findings, Check_Finding{finding = f0, chosen_alt = 0})
	check_set_status(st, "未完了: 128件の候補（123/456区間を確認、100区間一部、234件失敗、111区間上限超過）")

	app.width = MIN_WIDTH
	app.height = 560.0
	app.scroll_y[.Check] = 0
	testing.expect(t, app_rebuild_scene(&app))
	verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, MIN_WIDTH, "Check 320 top")
	testing.expect(t, app_has_label_containing(&app, TEXT_CHECK_APPLY_ALL_BTN), "Apply all button untruncated at 320 px")
	testing.expect(t, app_has_label_containing(&app, TEXT_CHECK_COPY_BTN), "Copy button untruncated at 320 px")
	app_set_scroll(&app, app_max_scroll(&app))
	verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, MIN_WIDTH, "Check 320 bottom")
	// Super-long single-line candidate pill at 320 px must have been truncated with an ellipsis.
	testing.expect(t, app_has_label_containing(&app, "…"), "long candidate pill truncated with ellipsis at 320 px")

	// Verify CoreText glyph presence (zero .notdef) for EVERY konbu-ui Japanese text constant and helper.
	ui_samples := [?]string{
		TEXT_WINDOW_TITLE, TEXT_TAB_SETTINGS, TEXT_TAB_MODELS, TEXT_TAB_CHECK, TEXT_TOP_DOWNLOADING,
		TEXT_SETTINGS_BROKEN_BANNER, TEXT_SETTINGS_LEGACY_FMT, TEXT_SETTINGS_BAD_CTX_BANNER,
		TEXT_SETTINGS_LIVE_TITLE, TEXT_SETTINGS_LIVE_SUB, TEXT_ON, TEXT_OFF,
		TEXT_SETTINGS_MODEL_TITLE, TEXT_SETTINGS_MODEL_SUB, TEXT_MODEL_NONE_BTN,
		TEXT_SETTINGS_CTX_TITLE, TEXT_SETTINGS_CTX_SUB,
		TEXT_SETTINGS_CTX_RNG_TITLE, TEXT_SETTINGS_CTX_RNG_SUB, TEXT_SETTINGS_CTX_RNG_LINE, TEXT_SETTINGS_CTX_RNG_FMT,
		TEXT_SETTINGS_PUNCT_TITLE,
		TEXT_STATUS_LOADED, TEXT_STATUS_LEGACY_AND_BAD, TEXT_STATUS_LEGACY, TEXT_STATUS_BAD_CTX,
		TEXT_STATUS_DEFAULTS, TEXT_STATUS_BROKEN, TEXT_STATUS_SAVED, TEXT_STATUS_SAVE_FAILED,
		TEXT_MODELS_MANIFEST_ERR,
		TEXT_CLEAN_HEADER, TEXT_CLEAN_SCAN_BTN, TEXT_CLEAN_CONFIRM_FMT, TEXT_CLEAN_MORE_FMT, TEXT_CLEAN_SKIP_FMT,
		TEXT_CLEAN_DELETE_BTN, TEXT_CANCEL_BTN, TEXT_CLEAN_SCAN_ERR, TEXT_CLEAN_NONE, TEXT_CLEAN_NONE_WITH_SKIP,
		TEXT_CLEAN_CANCELLED, TEXT_CLEAN_DELETED_FMT, TEXT_CLEAN_PARTIAL_FAIL_FMT, TEXT_CLEAN_FAILED,
		TEXT_BADGE_INSTALLED, TEXT_BADGE_INVALID, TEXT_BADGE_MISSING,
		TEXT_MODEL_SIZE_COMP_FMT, TEXT_MODEL_SIZE_RAW_FMT, TEXT_MODEL_BASE_FMT,
		TEXT_MODEL_LICENCE_FMT, TEXT_MODEL_SOURCE_FMT, TEXT_MODEL_REPO_FMT,
		TEXT_BTN_DOWNLOAD, TEXT_BTN_REDOWNLOAD, TEXT_BTN_BUSY,
		TEXT_DL_DONE_FMT, TEXT_DL_ERROR_FMT, TEXT_DL_CANCELLED, TEXT_DL_THREAD_FAILED,
		TEXT_CHECK_PASTE_BTN, TEXT_CHECK_RUN_BTN, TEXT_CHECK_CANCEL_BTN,
		TEXT_CHECK_APPLY_ALL_BTN, TEXT_CHECK_REVERT_BTN, TEXT_CHECK_COPY_BTN, TEXT_CHECK_CLEAR_BTN,
		TEXT_CHECK_PLACEHOLDER, TEXT_CHECK_EDITED, TEXT_CHECK_EMPTY_PROMPT, TEXT_CHECK_NO_MODEL,
		TEXT_CHECK_DICT_ERR_FMT, TEXT_CHECK_OOM_START, TEXT_CHECK_TOO_LONG, TEXT_CHECK_BAD_DICT,
		TEXT_CHECK_START_FAILED, TEXT_CHECK_PROGRESS_FMT, TEXT_CHECK_OOM_FINALIZE,
		TEXT_CHECK_NO_FINDINGS, TEXT_CHECK_READY,
		TEXT_CHECK_APPLY_BAD_IDX, TEXT_CHECK_VERIFY_FAILED, TEXT_CHECK_OOM_APPLY, TEXT_CHECK_POST_VERIFY_FAIL,
		TEXT_CHECK_APPLIED_ONE, TEXT_CHECK_APPLIED_ALL, TEXT_CHECK_REVERTED,
		TEXT_CHECK_COPY_EMPTY, TEXT_CHECK_CLIP_UNAVAIL, TEXT_CHECK_COPY_FAILED, TEXT_CHECK_COPIED,
		TEXT_CHECK_PASTE_FAILED, TEXT_CHECK_PASTE_EMPTY, TEXT_CHECK_PASTE_BAD,
		TEXT_CHECK_GAIN_HIGH, TEXT_CHECK_GAIN_MEDIUM, TEXT_CHECK_GAIN_LOW,
		TEXT_CHECK_BADGE_APPLIED, TEXT_CHECK_BADGE_SKIPPED, TEXT_CHECK_BADGE_AUTO, TEXT_CHECK_BADGE_SUGGEST,
		TEXT_CHECK_APPLY_BTN, TEXT_CHECK_READING_FMT, TEXT_CHECK_FINDING_HDR_FMT,
	}
	for s in ui_samples {
		verify_ui_glyphs_present(t, s, 12.5)
	}
	for st_val in model_fetch.Stage {
		verify_ui_glyphs_present(t, stage_label_ja(st_val), 12.5)
	}
	for gl in correct.Gain_Level {
		verify_ui_glyphs_present(t, gain_level_text_ja(gl), 12.5)
	}
	for cr_val in model_fetch.Clean_Reason {
		verify_ui_glyphs_present(t, clean_reason_label_ja(cr_val), 12.5)
	}
	for de in dictfile.Error {
		verify_ui_glyphs_present(t, dict_error_label_ja(de), 12.5)
	}
	for sk in ([?]string{
		"source directory is a symlink",
		"directory is a symlink",
		"download in progress",
		"model is currently open",
		"konbu.weights is a symlink; keeping sources",
		"konbu.weights missing; keeping sources",
		"konbu.weights failed verification; keeping sources",
	}) {
		verify_ui_glyphs_present(t, localize_clean_skip_reason(sk), 12.5)
	}
}

// U3 (U1 low 1 & 2): Verify all remaining model/fetch error families localize to Japanese
// while preserving paths, filenames, model names, and system error codes, and verify all
// localized outputs render with zero missing (.notdef) glyphs.
@(test)
test_u3_localize_all_model_fetch_errors_and_glyphs :: proc(t: ^testing.T) {
	Clean_Case :: struct {
		raw:      string,
		want_ja:  string,
		keep_tok: string,
	}
	clean_cases := [?]Clean_Case{
		{"invalid models directory", "モデルディレクトリ", ""},
		{"out of memory", "メモリ不足", ""},
		{"path escapes models directory", "モデルディレクトリ外", ""},
		{"invalid model name", "モデル名が無効", ""},
		{"models directory missing or symlink", "シンボリックリンク", ""},
		{"model directory missing or symlink", "シンボリックリンク", ""},
		{"parent directory missing or symlink", "親ディレクトリ", ""},
		{"download in progress", "ダウンロード中", ""},
		{"refusing to follow symlink", "シンボリックリンク", ""},
		{"file no longer exists", "存在しません", ""},
		{"expected directory", "ディレクトリではありません", ""},
		{"not a regular file", "通常ファイルではありません", ""},
		{"model is currently open", "使用中のモデル", ""},
		{"invalid clean plan", "整理計画が無効", ""},
		{"skipped because an earlier deletion for this model failed", "中断しました", ""},
		{"cannot load model manifest /tmp/models.json", "モデル一覧を読み込めません", "/tmp/models.json"},
		{"refusing to follow symlinked models directory: /tmp/models", "シンボリックリンク", "/tmp/models"},
		{"models path is not a directory: /tmp/notdir", "ディレクトリではありません", "/tmp/notdir"},
		{`invalid model name "../x"`, "モデル名が無効", `"../x"`},
		{`refusing to delete chosen model "genmai-90M"; switch model in settings first`, "選択中のモデル", `"genmai-90M"`},
		{`unknown model "foo" (not in manifest or retired list)`, "不明なモデル", `"foo"`},
		{"rmdir failed: ENOTEMPTY", "ディレクトリの削除に失敗", "ENOTEMPTY"},
		{"unlink failed: EACCES", "ファイルの削除に失敗", "EACCES"},
		{"cannot open weights for lock check: EPERM", "ロック確認に失敗", "EPERM"},
	}
	for c in clean_cases {
		got := localize_clean_error(c.raw, context.allocator)
		defer delete(got)
		testing.expectf(t, strings.contains(got, c.want_ja), "clean err %q -> %q missing %q", c.raw, got, c.want_ja)
		if len(c.keep_tok) > 0 {
			testing.expectf(t, strings.contains(got, c.keep_tok), "clean err %q -> %q lost %q", c.raw, got, c.keep_tok)
		}
		verify_ui_glyphs_present(t, got, 12.5)
	}

	Dl_Case :: struct {
		raw:      string,
		want_ja:  string,
		keep_tok: string,
	}
	dl_cases := [?]Dl_Case{
		{"", "不明なエラー", ""},
		{"cancelled", "キャンセル", ""},
		{"failed to start download thread", "スレッド", ""},
		{"out of memory allocating verified paths", "メモリ不足", ""},
		{`model "genmai-90M" not found in /tmp/models.json`, "見つかりません", "/tmp/models.json"},
		{`unsupported adapter "foo" for genmai-90M`, "未対応のアダプター", "genmai-90M"},
		{"cannot create model directory /tmp/models/genmai-90M", "モデルディレクトリを作成できません", "/tmp/models/genmai-90M"},
		{"cannot create staging dir in /tmp/models/genmai-90M", "一時作業ディレクトリを作成できません", "/tmp/models/genmai-90M"},
		{"size or SHA-256 mismatch for model.safetensors", "一致しません", "model.safetensors"},
		{"failed moving verified source tokenizer.json into place", "配置に失敗", "tokenizer.json"},
		{"failed atomically renaming konbu.weights into /tmp/models/genmai-90M/konbu.weights", "配置できませんでした", "/tmp/models/genmai-90M/konbu.weights"},
		{"download failed for model.safetensors: curl exit 22: HTTP 404", "curl がエラー終了", "exit 22"},
		{"download failed for model.safetensors: curl killed by signal 9", "シグナルで終了", "signal 9"},
		{"download failed for model.safetensors: curl start error: ENOENT", "curl を起動できませんでした", "ENOENT"},
		{"download failed for model.safetensors: curl wait error: ECHILD", "curl の待機に失敗", "ECHILD"},
		{"download failed for model.safetensors: cannot create staging file /tmp/stage/model.safetensors", "一時ファイルを作成できません", "/tmp/stage/model.safetensors"},
		{"download failed for model.safetensors: pipe error: EMFILE", "パイプの作成に失敗", "EMFILE"},
		{"download failed for model.safetensors: posix_spawn_file_actions_init failed", "起動準備に失敗", "posix_spawn_file_actions_init failed"},
		{"download failed for model.safetensors: download stalled (no data for 30000 ms) for model.safetensors", "タイムアウト", "30000 ms"},
		{"download failed for model.safetensors: poll error during download of model.safetensors", "待機エラー", "model.safetensors"},
		{"download failed for model.safetensors: read error during download of model.safetensors", "読み取りエラー", "model.safetensors"},
		{"download failed for model.safetensors: download exceeded expected size (1234 bytes) for model.safetensors", "想定を超えました", "1234 bytes"},
		{"download failed for model.safetensors: disk write failed for model.safetensors", "ディスクへの書き込みに失敗", "model.safetensors"},
		{"download failed for model.safetensors: failed closing staged file model.safetensors", "クローズに失敗", "model.safetensors"},
		{"manifest missing required model.safetensors or model-8bit.safetensors for gpt2", "必要なファイルが不足", "model.safetensors"},
		{"cannot read config.json: EACCES", "読み込めません", "EACCES"},
		{"invalid gpt2 config.json", "形式が不正", "config.json"},
		{"cannot read tokenizer.json: ENOENT", "読み込めません", "ENOENT"},
		{"failed to compile tokenizer from tokenizer.json", "コンパイルに失敗", "tokenizer.json"},
		{"converted gpt2 weights failed metadata inspection: Bad_Format", "メタデータ検証に失敗", "Bad_Format"},
		{"converted gpt2 weights failed verification open: Bad_Format", "検証オープンに失敗", "Bad_Format"},
	}
	for c in dl_cases {
		got := localize_download_error(c.raw, context.allocator)
		defer delete(got)
		testing.expectf(t, strings.contains(got, c.want_ja), "dl err %q -> %q missing %q", c.raw, got, c.want_ja)
		if len(c.keep_tok) > 0 {
			testing.expectf(t, strings.contains(got, c.keep_tok), "dl err %q -> %q lost %q", c.raw, got, c.keep_tok)
		}
		verify_ui_glyphs_present(t, got, 12.5)
	}
}

@(test)
test_waker_delivers_download_and_empty_click_is_clean :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page           = .Models,
		manifest_path          = fx.manifest_ok,
		base_url               = fx.base_url,
		unattended             = true,
		has_user_dict_override = true,
	}), "app_init")
	defer app_destroy(&app)

	// Clicking empty background space must not mark the scene dirty or rebuild.
	gen_before := app.generation
	app_handle_pointer(&app, window.Pointer{kind = .Down, x = 2, y = 2, click_count = 1})
	app_handle_pointer(&app, window.Pointer{kind = .Up, x = 2, y = 2, click_count = 1})
	testing.expect_value(t, app.generation, gen_before)
	testing.expect(t, !app.dirty)

	// Attach a real window.Waker and verify background download completion signals it
	// without any polling timer.
	Wake_State :: struct {
		wakes: int,
		app:   ^App,
	}
	ws := Wake_State{app = &app}
	on_wake :: proc(_: ^window.Waker, user: rawptr) {
		s := (^Wake_State)(user)
		s.wakes += 1
		_ = app_poll_download(s.app)
	}
	waker: window.Waker
	testing.expect_value(t, window.waker_start(&waker, on_wake, &ws, common_modes = true), window.Waker_Error.None)
	defer {
		download_set_waker(&app.downloads, nil)
		download_cancel_and_join(&app.downloads)
		testing.expect_value(t, window.waker_release(&waker), window.Waker_Error.None)
	}
	download_set_waker(&app.downloads, &waker)
	testing.expect(t, download_start(&app.downloads, Download_Request{
		model_index   = 0,
		model_name    = app.models[0].entry.name,
		out_dir       = app.paths.models_dir,
		manifest_path = fx.manifest_ok,
		base_url      = fx.base_url,
	}), "start download")

	deadline := time.tick_add(time.tick_now(), 10 * time.Second)
	for time.tick_diff(time.tick_now(), deadline) > 0 {
		_ = window.waker_poll(&waker)
		if app.dl_snap.result_ok && !app.dl_snap.active {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	testing.expect(t, ws.wakes > 0, "download worker must signal window.Waker")
	testing.expect(t, app.dl_snap.result_ok && !app.dl_snap.active, "download completed via waker")
	testing.expect(t, app.models[0].installed, "installed state refreshed on waker completion")
}

// Verify `space_after_english` toggle persists to settings.json and all 9 punctuation styles +
// 4 top-bar tabs lay out with zero overlap and zero truncation at small and normal window sizes.
@(test)
test_settings_space_after_english_and_nine_punctuation_small_windows :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page           = .Settings,
		manifest_path          = fx.manifest_ok,
		unattended             = true,
		has_user_dict_override = true,
	}))
	defer app_destroy(&app)

	scroll_to_id :: proc(a: ^App, id: ui.ID) -> bool {
		if _, ok := app_control_rect(a, id); ok do return true
		ms := app_max_scroll(a)
		for step in 0 ..= 20 {
			app_set_scroll(a, ms * f64(step) / 20.0)
			if _, ok := app_control_rect(a, id); ok do return true
		}
		return false
	}

	// Default space_after_english is true; clicking toggle saves false, clicking again saves true.
	testing.expect_value(t, app.cfg.space_after_english, true)
	testing.expect(t, scroll_to_control_visible(&app, ID_TOGGLE_SPACE_AFTER_ENGLISH))
	testing.expect(t, app_has_label_containing(&app, TEXT_SETTINGS_SPACE_EN_TITLE))
	testing.expect(t, app_click_control(&app, ID_TOGGLE_SPACE_AFTER_ENGLISH))
	testing.expect_value(t, app.cfg.space_after_english, false)
	lr := settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr.status, settings.Load_Status.Ok)
	testing.expect_value(t, lr.settings.space_after_english, false)

	testing.expect(t, app_click_control(&app, ID_TOGGLE_SPACE_AFTER_ENGLISH))
	testing.expect_value(t, app.cfg.space_after_english, true)
	lr = settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr.settings.space_after_english, true)

	// Default predict is true; clicking toggle saves false, clicking again saves true.
	testing.expect_value(t, app.cfg.predict, true)
	testing.expect(t, scroll_to_control_visible(&app, ID_TOGGLE_PREDICT))
	testing.expect(t, app_has_label_containing(&app, TEXT_SETTINGS_PREDICT_TITLE))
	testing.expect(t, app_click_control(&app, ID_TOGGLE_PREDICT))
	testing.expect_value(t, app.cfg.predict, false)
	lr = settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr.status, settings.Load_Status.Ok)
	testing.expect_value(t, lr.settings.predict, false)

	testing.expect(t, app_click_control(&app, ID_TOGGLE_PREDICT))
	testing.expect_value(t, app.cfg.predict, true)
	lr = settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr.settings.predict, true)

	// Check 4 top-bar tabs & 9 punctuation styles at small and normal window sizes.
	rects_overlap :: proc(a, b: ui.Rect) -> bool {
		return a.left < b.left + b.width && b.left < a.left + a.width &&
		       a.top < b.top + b.height && b.top < a.top + a.height
	}

	Size :: struct { w, h: f64 }
	sizes := [?]Size{{320, 240}, {420, 300}, {560, 320}, {564, 320}, {720, 560}}
	tab_ids := [?]ui.ID{ID_TAB_SETTINGS, ID_TAB_KEYS, ID_TAB_MODELS, ID_TAB_CHECK}
	for sz in sizes {
		app.width = sz.w
		app.height = sz.h
		app.scroll_y[.Settings] = 0
		testing.expect(t, app_rebuild_scene(&app))

		// Top bar: all 4 tabs visible, non-overlapping, zero truncation.
		tab_rects: [4]ui.Rect
		for tid, ti in tab_ids {
			r, ok := app_control_rect(&app, tid)
			testing.expectf(t, ok, "tab %d missing at %.0fx%.0f", ti, sz.w, sz.h)
			tab_rects[ti] = r
			testing.expectf(t, r.left >= 0 && r.left + r.width <= f32(sz.w), "tab %d out of bounds at %.0fx%.0f", ti, sz.w, sz.h)
		}
		for i in 0 ..< 4 {
			for j in i + 1 ..< 4 {
				testing.expectf(t, !rects_overlap(tab_rects[i], tab_rects[j]), "tabs %d/%d overlap at %.0fx%.0f", i, j, sz.w, sz.h)
			}
		}
		testing.expectf(t, app_has_label_containing(&app, TEXT_TAB_SETTINGS), "tab settings truncated at %.0fx%.0f", sz.w, sz.h)
		testing.expectf(t, app_has_label_containing(&app, TEXT_TAB_KEYS), "tab keys truncated at %.0fx%.0f", sz.w, sz.h)
		testing.expectf(t, app_has_label_containing(&app, TEXT_TAB_MODELS), "tab models truncated at %.0fx%.0f", sz.w, sz.h)
		testing.expectf(t, app_has_label_containing(&app, TEXT_TAB_CHECK), "tab check truncated at %.0fx%.0f", sz.w, sz.h)

		// Scroll down to punctuation card and verify all 9 buttons fit without overlap or truncation.
		app_set_scroll(&app, min(app_max_scroll(&app), 420.0))
		// Keep scrolling in steps until all 9 are visible simultaneously (or verify each).
		found_all := false
		for sc := 0.0; sc <= app_max_scroll(&app) + 1.0; sc += 40.0 {
			app_set_scroll(&app, sc)
			p_rects: [9]ui.Rect
			all_vis := true
			for pi in 0 ..< 9 {
				r, ok := app_control_rect(&app, ID_PUNCT_KUTEN_TOUTEN + ui.ID(pi))
				if !ok || r.height < 28.0 {
					all_vis = false
					break
				}
				p_rects[pi] = r
			}
			if all_vis {
				found_all = true
				for i in 0 ..< 9 {
					testing.expectf(t, p_rects[i].left >= 0 && p_rects[i].left + p_rects[i].width <= f32(sz.w), "punct %d out of bounds at %.0fx%.0f", i, sz.w, sz.h)
					lbl := settings.punctuation_label(settings.Punctuation(i))
					testing.expectf(t, app_has_label_containing(&app, lbl), "punct %q truncated at %.0fx%.0f", lbl, sz.w, sz.h)
					for j in i + 1 ..< 9 {
						testing.expectf(t, !rects_overlap(p_rects[i], p_rects[j]), "punct %d/%d overlap at %.0fx%.0f", i, j, sz.w, sz.h)
					}
				}
				break
			}
		}
		testing.expectf(t, found_all, "could not view all 9 punct buttons at %.0fx%.0f", sz.w, sz.h)
	}

	// Verify clicking all 9 punctuation styles saves each to settings.json.
	app.width = 720
	app.height = 560
	for pi in 0 ..< 9 {
		testing.expect(t, scroll_to_control_visible(&app, ID_PUNCT_KUTEN_TOUTEN + ui.ID(pi)))
		testing.expect(t, app_click_control(&app, ID_PUNCT_KUTEN_TOUTEN + ui.ID(pi)))
		loaded := settings.load(sf_path, context.allocator)
		testing.expect_value(t, loaded.settings.punctuation, settings.Punctuation(pi))
	}
}

// Verify Keys page (`キー`): all 12 actions, record/change/add/remove/reset, Konbu duplicate
// refusal, plain-typing/reserved-basic refusal, macOS 60/61 conflict warning, notes, and invalid_keys.
@(test)
test_keys_page_record_conflicts_and_invalid_banner :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)

	// 1. Test invalid_keys banner without overwriting file.
	bad_raw := `{"live": true, "keys": {"erase": ["a"], "unknown_action": ["ctrl+z"]}}`
	testing.expect(t, os.write_entire_file(sf_path, transmute([]u8)bad_raw) == nil)

	sys_hk := [2]settings.System_Hotkey{
		{id = 60, enabled = true, chord = settings.Key_Chord{keycode = settings.VK_SPACE, mods = {.Control}}},
		{id = 61, enabled = true, chord = settings.Key_Chord{keycode = settings.VK_O, mods = {.Control}}},
	}

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page                 = .Keys,
		manifest_path                = fx.manifest_ok,
		unattended                   = true,
		has_system_hotkeys_override  = true,
		system_hotkeys_override      = sys_hk,
		system_hotkey_count_override = 2,
		has_user_dict_override       = true,
	}))
	defer app_destroy(&app)

	testing.expect(t, app.invalid_keys)
	testing.expect(t, app_has_label_containing(&app, "keys に無効"))
	testing.expect(t, app_has_label_containing(&app, "Karabiner"))
	testing.expect(t, app_has_label_containing(&app, "settings.json"))
	// File untouched before any user save.
	raw_after, rerr := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect_value(t, rerr, nil)
	testing.expect_value(t, string(raw_after), bad_raw)
	delete(raw_after)

	// 2. Verify all 12 action titles appear when scrolling through the Keys page.
	for act in settings.Key_Action {
		want_lbl := key_action_label_ja(act)
		seen := false
		for sc := 0.0; sc <= app_max_scroll(&app) + 1.0; sc += 120.0 {
			app_set_scroll(&app, sc)
			if app_has_label_containing(&app, want_lbl) {
				seen = true
				break
			}
		}
		testing.expectf(t, seen, "Keys page missing action %v (%q)", act, want_lbl)
	}

	// 3. Click `変更` on Next_Candidate slot 1 (`Ctrl+N`), ignore modifier-only key,
	//    record `Ctrl+O` (which conflicts with macOS 61 override -> saves + warns!).
	scroll_to_control :: proc(a: ^App, id: ui.ID) -> bool {
		for sc := 0.0; sc <= a.content_height[a.page] + 1.0; sc += 80.0 {
			app_set_scroll(a, sc)
			if r, ok := app_control_rect(a, id); ok && r.height >= 20.0 {
				return true
			}
			if sc >= app_max_scroll(a) {
				break
			}
		}
		return false
	}

	testing.expect(t, scroll_to_control(&app, keys_change_control_id(.Next_Candidate, 1)))
	testing.expect(t, app_click_control(&app, keys_change_control_id(.Next_Candidate, 1)))
	testing.expect(t, app.keys_recording)
	// Modifier-only key must be ignored (stays recording).
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_CONTROL, modifiers = {.Control}}))
	testing.expect(t, app.keys_recording)
	// Press Ctrl+O -> saves, clears invalid_keys, warns about macOS 61 conflict!
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_O, modifiers = {.Control}}))
	testing.expect(t, !app.keys_recording)
	testing.expect(t, !app.invalid_keys)
	testing.expect_value(t, app.cfg.keys[.Next_Candidate].chords[1], settings.Key_Chord{keycode = settings.VK_O, mods = {.Control}})
	testing.expect(t, strings.contains(app.keys_msg, "競合"))
	// Inline macOS conflict badge appears on the card too.
	testing.expect(t, app_has_label_containing(&app, TEXT_KEYS_SYS_CONFLICT_61))
	// Only differing action ("next_candidate") is saved in settings.json!
	saved_bytes, serr := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect_value(t, serr, nil)
	saved_str := string(saved_bytes)
	testing.expect(t, strings.contains(saved_str, `"next_candidate"`))
	testing.expect(t, strings.contains(saved_str, `"ctrl+o"`))
	testing.expect(t, !strings.contains(saved_str, `"prev_candidate"`))
	delete(saved_bytes)

	// 4. Konbu duplicate refusal: trying to add `Ctrl+O` to Prev_Candidate is refused!
	testing.expect(t, scroll_to_control(&app, keys_add_control_id(.Prev_Candidate)))
	testing.expect(t, app_click_control(&app, keys_add_control_id(.Prev_Candidate)))
	testing.expect(t, app.keys_recording)
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_O, modifiers = {.Control}}))
	testing.expect(t, !app.keys_recording)
	testing.expect(t, app.keys_msg_is_error)
	testing.expect(t, strings.contains(app.keys_msg, "Konbu 内"))
	testing.expect_value(t, app.cfg.keys[.Prev_Candidate].count, 2)

	// 5. Plain typing refusal (`a`) and reserved basic key refusal (`space` on Prev_Candidate).
	testing.expect(t, app_click_control(&app, keys_add_control_id(.Prev_Candidate)))
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_A, modifiers = {}}))
	testing.expect(t, app.keys_msg_is_error)
	testing.expect(t, strings.contains(app.keys_msg, "修飾キーなし"))

	testing.expect(t, app_click_control(&app, keys_add_control_id(.Prev_Candidate)))
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_SPACE, modifiers = {}}))
	testing.expect(t, app.keys_msg_is_error)
	testing.expect(t, strings.contains(app.keys_msg, "基本機能"))

	// 6. Escape cancels recording cleanly.
	testing.expect(t, app_click_control(&app, keys_add_control_id(.Prev_Candidate)))
	testing.expect(t, app.keys_recording)
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_ESCAPE, modifiers = {}}))
	testing.expect(t, !app.keys_recording)
	testing.expect_value(t, app.cfg.keys[.Prev_Candidate].count, 2)

	// 7. Add `Opt+P` to Prev_Candidate, then remove it, then Reset to defaults.
	testing.expect(t, app_click_control(&app, keys_add_control_id(.Prev_Candidate)))
	testing.expect(t, app_handle_key(&app, window.Key{kind = .Down, key_code = window.KEY_P, modifiers = {.Option}}))
	testing.expect_value(t, app.cfg.keys[.Prev_Candidate].count, 3)

	testing.expect(t, scroll_to_control(&app, keys_remove_control_id(.Prev_Candidate, 2)))
	testing.expect(t, app_click_control(&app, keys_remove_control_id(.Prev_Candidate, 2)))
	testing.expect_value(t, app.cfg.keys[.Prev_Candidate].count, 2)

	app_set_scroll(&app, 0)
	testing.expect(t, app_click_control(&app, ID_KEYS_RESET))
	testing.expect_value(t, app.cfg.keys, settings.default_keys())
	reset_bytes, rrerr := os.read_entire_file_from_path(sf_path, context.allocator)
	testing.expect_value(t, rrerr, nil)
	testing.expect(t, !strings.contains(string(reset_bytes), `"keys"`))
	delete(reset_bytes)
}

@(test)
test_auto_download_toggle_external_cancel_and_model_delete :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page           = .Settings,
		manifest_path          = fx.manifest_ok,
		base_url               = fx.base_url,
		unattended             = true,
		has_user_dict_override = true,
	}))
	defer app_destroy(&app)

	scroll_to_control :: proc(a: ^App, id: ui.ID) -> bool {
		if _, ok := app_control_rect(a, id); ok {
			return true
		}
		max_s := app_max_scroll(a)
		for step in 0 ..= 20 {
			app_set_scroll(a, max_s * f64(step) / 20.0)
			if _, ok := app_control_rect(a, id); ok {
				return true
			}
		}
		return false
	}

	// 1. Toggle auto_download_model off and back on in Settings tab.
	testing.expect_value(t, app.cfg.auto_download_model, true)
	testing.expect(t, scroll_to_control(&app, ID_TOGGLE_AUTO_DOWNLOAD))
	testing.expect(t, app_click_control(&app, ID_TOGGLE_AUTO_DOWNLOAD))
	testing.expect_value(t, app.cfg.auto_download_model, false)
	lr1 := settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr1.status, settings.Load_Status.Ok)
	testing.expect_value(t, lr1.settings.auto_download_model, false)

	testing.expect(t, app_click_control(&app, ID_TOGGLE_AUTO_DOWNLOAD))
	testing.expect_value(t, app.cfg.auto_download_model, true)

	// 2. Simulate an external process (like konbu IMK -> konbu-model) running a download:
	// Settings window shows the running download and clicking Cancel stops it + sets auto_download_model=false.
	Ext_Ctx :: struct {
		opts:      model_fetch.Fetch_Options,
		entered:   u32, // atomic
		release:   u32, // atomic
		ok:        bool,
		cancelled: bool,
	}
	ectx := Ext_Ctx{
		opts = model_fetch.Fetch_Options{
			model_name    = app.models[0].entry.name,
			out_dir       = app.paths.models_dir,
			manifest_path = fx.manifest_ok,
			base_url      = fx.base_url,
		},
	}
	ectx.opts.on_progress = proc(p: model_fetch.Progress, user: rawptr) {
		c := (^Ext_Ctx)(user)
		if p.stage == .Checking && sync.atomic_load_explicit(&c.entered, .Acquire) == 0 {
			sync.atomic_store_explicit(&c.entered, 1, .Release)
			t0 := time.tick_now()
			for sync.atomic_load_explicit(&c.release, .Acquire) == 0 {
				if time.tick_since(t0) > 5 * time.Second { break }
				time.sleep(2 * time.Millisecond)
			}
		}
	}
	ectx.opts.progress_user = &ectx

	// lifetime: ectx stays on this stack frame until thread.destroy(th) joins.
	th := thread.create_and_start_with_poly_data(&ectx, proc(c: ^Ext_Ctx) {
		r := model_fetch.fetch_model(c.opts)
		c.ok = r.ok
		c.cancelled = r.cancelled
		delete(r.err_msg)
	})
	testing.expect(t, th != nil, "start external fetch thread")
	if th == nil { return }

	t0 := time.tick_now()
	for sync.atomic_load_explicit(&ectx.entered, .Acquire) == 0 && time.tick_since(t0) < 5 * time.Second {
		time.sleep(2 * time.Millisecond)
	}
	testing.expect(t, sync.atomic_load_explicit(&ectx.entered, .Acquire) != 0, "external fetch entered")

	// Switch to Models tab -> sees active external download and exposes Cancel button!
	testing.expect(t, app_click_control(&app, ID_TAB_MODELS))
	testing.expect(t, app.dl_snap.active && app.dl_snap.external, "UI sees external running download")
	testing.expect_value(t, app.dl_snap.model_index, 0)
	// Simulate stale in-memory app.cfg (false in memory while settings.json on disk is true);
	// Cancel must still persist auto_download_model = false unconditionally before cancelling.
	app.cfg.auto_download_model = false
	testing.expect(t, scroll_to_control(&app, ID_MODEL_CANCEL_BASE))
	testing.expect(t, app_click_control(&app, ID_MODEL_CANCEL_BASE))

	// Cancelling MUST set auto_download_model = false in settings.json!
	testing.expect_value(t, app.cfg.auto_download_model, false)
	lr2 := settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr2.settings.auto_download_model, false)

	// Release external fetch hook -> it observes .download.cancel and exits cancelled!
	sync.atomic_store_explicit(&ectx.release, 1, .Release)
	thread.destroy(th)
	testing.expect(t, !ectx.ok && ectx.cancelled, "external download cancelled by settings window")

	_ = app_poll_download(&app)
	testing.expect(t, !app.dl_snap.active, "UI cleared external active state after cancel")

	// 3. Install tiny-gpt2 cleanly, then delete it from Models tab -> weights removed and .user_deleted written!
	res := model_fetch.fetch_model(model_fetch.Fetch_Options{
		model_name    = app.models[0].entry.name,
		out_dir       = app.paths.models_dir,
		manifest_path = fx.manifest_ok,
		base_url      = fx.base_url,
	})
	defer delete(res.err_msg)
	testing.expectf(t, res.ok, "install fixture model failed: %s", res.err_msg)

	testing.expect(t, app_click_control(&app, ID_TAB_MODELS))
	testing.expect(t, app.models[0].installed, "model shows installed")
	testing.expect(t, scroll_to_control(&app, ID_MODEL_DELETE_BASE))
	testing.expect(t, app_click_control(&app, ID_MODEL_DELETE_BASE))
	testing.expect_value(t, app.delete_confirm_idx, 0)
	testing.expect(t, scroll_to_control(&app, ID_MODEL_DELETE_CONFIRM))
	testing.expect(t, app_click_control(&app, ID_MODEL_DELETE_CONFIRM))

	testing.expect(t, !app.models[0].installed, "model uninstalled after delete confirm")
	testing.expect(t, model_fetch.is_model_user_deleted(app.paths.models_dir, app.models[0].entry.name), "user_deleted marker persisted")
}

@(test)
test_settings_user_dict_sources_error_note_and_reveal :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-ui-ud-*", context.allocator)
	if !testing.expect(t, terr == nil) do return
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	guard := set_temp_konbu_home(tmp_dir)
	defer restore_konbu_home(&guard)

	scroll_to_control :: proc(a: ^App, id: ui.ID) -> bool {
		if _, ok := app_control_rect(a, id); ok {
			return true
		}
		max_s := app_max_scroll(a)
		for step in 0 ..= 20 {
			app_set_scroll(a, max_s * f64(step) / 20.0)
			if _, ok := app_control_rect(a, id); ok {
				return true
			}
		}
		return false
	}

	ui_test_reader :: proc(
		bytes: []u8,
		allocator: runtime.Allocator,
	) -> (
		entries: []engine.User_Dict_File_Entry,
		errors: []engine.User_Dict_File_Error,
		unknown_ignored: bool,
		alloc_err: runtime.Allocator_Error,
	) {
		ent_d, _ := make([dynamic]engine.User_Dict_File_Entry, 0, 4, allocator)
		err_d, _ := make([dynamic]engine.User_Dict_File_Error, 0, 2, allocator)
		s := string(bytes)
		lno := 0
		pos := 0
		for pos <= len(s) {
			end := pos
			for end < len(s) && s[end] != '\n' { end += 1 }
			line := s[pos:end]
			lno += 1
			if len(line) > 0 && line != "[words]" {
				if strings.has_prefix(line, "BAD") {
					_, _ = append(&err_d, engine.User_Dict_File_Error{line = lno})
				} else if eq := strings.index_byte(line, '='); eq > 0 {
					_, _ = append(&ent_d, engine.User_Dict_File_Entry{
						input  = line[:eq],
						phrase = line[eq + 1:],
						line   = lno,
					})
				}
			}
			if end >= len(s) do break
			pos = end + 1
		}
		if len(ent_d) > 0 {
			oe, _ := make([]engine.User_Dict_File_Entry, len(ent_d), allocator)
			copy(oe, ent_d[:])
			entries = oe
		}
		if len(err_d) > 0 {
			oer, _ := make([]engine.User_Dict_File_Error, len(err_d), allocator)
			copy(oer, err_d[:])
			errors = oer
		}
		delete(ent_d)
		delete(err_d)
		return entries, errors, false, .None
	}

	has_label :: proc(app: ^App, sub: string) -> bool {
		for lbl in app.labels {
			if strings.contains(lbl.text, sub) do return true
		}
		return false
	}

	// 1. Absent dictionary.toml: shows macOS count, absent file status, and NO Finder button.
	{
		app: App
		ok := app_init(&app, App_Config{
			initial_page                   = .Settings,
			manifest_path                  = "models/models.json",
			unattended                     = true,
			has_system_hotkeys_override    = true,
			has_user_dict_override         = true,
			macos_user_dict_count_override = 7,
			has_user_dict_reader_override  = true,
			user_dict_reader_override      = ui_test_reader,
		})
		if !testing.expect(t, ok) do return
		defer app_destroy(&app)

		app_set_scroll(&app, app_max_scroll(&app))
		testing.expect(t, has_label(&app, "macOS ユーザ辞書: 7件"))
		testing.expect(t, has_label(&app, "未作成"))
		testing.expect(t, !scroll_to_control(&app, ID_REVEAL_USER_DICT_FILE))
	}

	// 2. Present dictionary.toml with line-3 error: shows both counts, exact `dictionary.toml: 3行目に誤り`
	//    with NO file text, and Finder reveal button invokes hook with exact path!
	dict_path, _ := filepath.join({tmp_dir, "dictionary.toml"}, context.allocator)
	defer delete(dict_path)
	content := "[words]\nよろ=よろしくお願いいたします。\nBAD SECRET_UI_VALUE\nおせわ=お世話になっております。\n"
	testing.expect(t, os.write_entire_file(dict_path, transmute([]u8)content) == nil)

	Reveal_Cap :: struct {
		called: int,
		path:   string,
	}
	cap := Reveal_Cap{}
	reveal_cb :: proc(path: string, user: rawptr) -> bool {
		c := (^Reveal_Cap)(user)
		c.called += 1
		c.path = path
		return true
	}

	{
		app: App
		ok := app_init(&app, App_Config{
			initial_page                   = .Settings,
			manifest_path                  = "models/models.json",
			unattended                     = true,
			has_system_hotkeys_override    = true,
			has_user_dict_override         = true,
			macos_user_dict_count_override = 12,
			has_user_dict_reader_override  = true,
			user_dict_reader_override      = ui_test_reader,
			reveal_in_finder_hook          = reveal_cb,
			reveal_in_finder_user          = &cap,
		})
		if !testing.expect(t, ok) do return
		defer app_destroy(&app)

		app_set_scroll(&app, app_max_scroll(&app))
		testing.expect(t, has_label(&app, "macOS ユーザ辞書: 12件"))
		testing.expect(t, has_label(&app, "辞書ファイル: 2件"))
		testing.expect(t, has_label(&app, "dictionary.toml: 3行目に誤り"))
		testing.expect(t, !has_label(&app, "SECRET_UI_VALUE"))

		testing.expect(t, scroll_to_control(&app, ID_REVEAL_USER_DICT_FILE))
		testing.expect(t, app_click_control(&app, ID_REVEAL_USER_DICT_FILE))
		testing.expect_value(t, cap.called, 1)
		testing.expect_value(t, cap.path, dict_path)
	}

	// 3. Present dictionary.toml on disk WITHOUT a TOML reader (`reader == nil`):
	//    per TASK.md Section 2b ("Without a reader the file counts as absent"), shows 未作成 and NO Finder button!
	{
		app: App
		ok := app_init(&app, App_Config{
			initial_page                   = .Settings,
			manifest_path                  = "models/models.json",
			unattended                     = true,
			has_system_hotkeys_override    = true,
			has_user_dict_override         = true,
			macos_user_dict_count_override = 5,
			has_user_dict_reader_override  = true,
			user_dict_reader_override      = nil,
		})
		if !testing.expect(t, ok) do return
		defer app_destroy(&app)

		app_set_scroll(&app, app_max_scroll(&app))
		testing.expect(t, has_label(&app, "macOS ユーザ辞書: 5件"))
		testing.expect(t, has_label(&app, "未作成"))
		testing.expect(t, !scroll_to_control(&app, ID_REVEAL_USER_DICT_FILE))
	}
}

@(private = "file")
scroll_to_control_visible :: proc(app: ^App, id: ui.ID) -> bool {
	max_sc := app_max_scroll(app)
	for sc := 0.0; sc <= max_sc + 1.0; sc += 32.0 {
		app_set_scroll(app, min(sc, max_sc))
		if r, ok := app_control_rect(app, id); ok && r.height >= 20.0 {
			return true
		}
	}
	app_set_scroll(app, max_sc)
	if r, ok := app_control_rect(app, id); ok && r.height >= 4.0 {
		return true
	}
	return false
}

// design-docs/own-choices.md §9 & §11: Settings row for own-choice learning (`learn_choices`) and confirmed record deletion.
@(test)
test_settings_learn_choices_and_delete_record :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	sf_path, _ := filepath.join({fx.konbu_home, "settings.json"}, context.allocator)
	defer delete(sf_path)
	key_path, _ := filepath.join({fx.konbu_home, "choices.key"}, context.allocator)
	defer delete(key_path)
	bin_path, _ := filepath.join({fx.konbu_home, "choices.bin"}, context.allocator)
	defer delete(bin_path)

	// Seed a choices.key and choices.bin in temporary KONBU_HOME.
	old_key := [16]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	testing.expect(t, os.write_entire_file(key_path, old_key[:]) == nil, "seed choices.key")
	seed_bin := [8]u8{'K', 'O', 'C', '1', 0, 0, 0, 0}
	testing.expect(t, os.write_entire_file(bin_path, seed_bin[:]) == nil, "seed choices.bin")

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page  = .Settings,
		manifest_path = fx.manifest_ok,
		unattended    = true,
	}))
	defer app_destroy(&app)

	// 1. Default learn_choices is true; toggling saves false, toggling again saves true.
	testing.expect_value(t, app.cfg.learn_choices, true)
	testing.expect(t, scroll_to_control_visible(&app, ID_TOGGLE_LEARN_CHOICES))
	testing.expect(t, app_has_label_containing(&app, TEXT_SETTINGS_CHOICES_TITLE))
	testing.expect(t, app_click_control(&app, ID_TOGGLE_LEARN_CHOICES))
	testing.expect_value(t, app.cfg.learn_choices, false)
	lr := settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr.status, settings.Load_Status.Ok)
	testing.expect_value(t, lr.settings.learn_choices, false)

	testing.expect(t, app_click_control(&app, ID_TOGGLE_LEARN_CHOICES))
	testing.expect_value(t, app.cfg.learn_choices, true)
	lr = settings.load(sf_path, context.allocator)
	testing.expect_value(t, lr.status, settings.Load_Status.Ok)
	testing.expect_value(t, lr.settings.learn_choices, true)

	// 2. Ask delete -> confirmation shown, files untouched.
	testing.expect(t, scroll_to_control_visible(&app, ID_CHOICES_DELETE_ASK))
	testing.expect(t, app_click_control(&app, ID_CHOICES_DELETE_ASK))
	testing.expect(t, app.choices_delete_confirm, "confirmation dialog state active")
	testing.expect(t, os.exists(bin_path), "choices.bin untouched before confirm")

	// 3. Cancel delete -> confirmation cleared, files untouched.
	testing.expect(t, scroll_to_control_visible(&app, ID_CHOICES_DELETE_CANCEL))
	testing.expect(t, app_click_control(&app, ID_CHOICES_DELETE_CANCEL))
	testing.expect(t, !app.choices_delete_confirm, "confirmation cleared on cancel")
	testing.expect(t, os.exists(bin_path), "choices.bin still exists after cancel")
	raw_k1, kerr1 := os.read_entire_file_from_path(key_path, context.allocator)
	testing.expect(t, kerr1 == nil && len(raw_k1) == 16 && string(raw_k1) == string(old_key[:]), "choices.key unchanged after cancel")
	delete(raw_k1)

	// 4. Ask then Confirm delete -> choices.bin removed and choices.key replaced with new 16-byte random key.
	testing.expect(t, scroll_to_control_visible(&app, ID_CHOICES_DELETE_ASK))
	testing.expect(t, app_click_control(&app, ID_CHOICES_DELETE_ASK))
	testing.expect(t, scroll_to_control_visible(&app, ID_CHOICES_DELETE_CONFIRM))
	testing.expect(t, app_click_control(&app, ID_CHOICES_DELETE_CONFIRM))
	testing.expect(t, !app.choices_delete_confirm, "confirmation cleared on confirm")
	testing.expect(t, !os.exists(bin_path), "choices.bin removed after confirm")
	raw_k2, kerr2 := os.read_entire_file_from_path(key_path, context.allocator)
	testing.expect(t, kerr2 == nil && len(raw_k2) == 16, "new 16-byte choices.key written")
	testing.expect(t, string(raw_k2) != string(old_key[:]), "choices.key replaced with a new random key")
	delete(raw_k2)
}

#+test
#+build darwin
package konbu_ui

// S11 Check-page unattended tests + S11a L1/L3 regression tests.
// Uses a synthetic in-memory dictionary, deterministic scoring adapter, and an in-memory fake
// clipboard so tests never touch ~/Library, the real pasteboard, or the network.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import paint "gekko:scene_paint"
import tf "gekko:text_field"
import ui "gekko:ui"
import window "gekko:window"

import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import "konbu:settings"
import "konbu:worker"

@(private = "file")
UI_Mock_Entry :: struct {
	key:   string,
	value: string,
	lid:   u16,
	rid:   u16,
	cost:  u16,
}

@(private = "file")
UI_Mock_Dict :: struct {
	view:              dictfile.View,
	key_bytes:         [dynamic]u8,
	key_offsets:       [dynamic]u32,
	key_slots:         []u32,
	key_tokens:        [dynamic]u32,
	tokens:            [dynamic]u64,
	value_bytes:       [dynamic]u8,
	value_offsets:     [dynamic]u32,
	value_slots:       []u32,
	value_tok_offsets: []u32,
	value_tok_indices: []u32,
	connections:       []i16,
	segmenter_bits:    []u8,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rule_entries:  [dynamic]dictfile.Pos_Rule_Entry,
	pos_rule_names:    [dynamic]u8,
}

@(private = "file")
ui_mock_dict_destroy :: proc(m: ^UI_Mock_Dict) {
	delete(m.key_bytes)
	delete(m.key_offsets)
	delete(m.key_slots)
	delete(m.key_tokens)
	delete(m.tokens)
	delete(m.value_bytes)
	delete(m.value_offsets)
	delete(m.value_slots)
	delete(m.value_tok_offsets)
	delete(m.value_tok_indices)
	delete(m.connections)
	delete(m.segmenter_bits)
	delete(m.penalties)
	delete(m.pos_classes)
	delete(m.pos_rule_entries)
	delete(m.pos_rule_names)
}

@(private = "file")
ui_next_pow2 :: proc(n: int) -> int {
	p := 16
	for p < n * 2 {
		p *= 2
	}
	return p
}

@(private = "file")
build_ui_check_mock_dict :: proc() -> UI_Mock_Dict {
	entries := [?]UI_Mock_Entry{
		{"はし", "橋", 3, 3, 2000},
		{"はし", "箸", 3, 3, 2100},
		{"はし", "端", 3, 3, 2200},
		{"いし", "石", 3, 3, 2000},
		{"いし", "意思", 3, 3, 2100},
		{"いし", "医師", 3, 3, 2150},
		{"と", "と", 5, 5, 500},
		{"。", "。", 5, 5, 400},
	}
	pos_count := u32(8)
	m := UI_Mock_Dict{}
	append(&m.key_offsets, 0)
	append(&m.key_tokens, 0)
	append(&m.value_offsets, 0)

	val_map := make(map[string]u32)
	defer delete(val_map)
	for e in entries {
		if _, exists := val_map[e.value]; !exists {
			idx := u32(len(m.value_offsets) - 1)
			val_map[e.value] = idx
			append(&m.value_bytes, ..transmute([]u8)e.value)
			append(&m.value_offsets, u32(len(m.value_bytes)))
		}
	}

	key_list := make([dynamic]string)
	defer delete(key_list)
	key_seen := make(map[string]bool)
	defer delete(key_seen)
	for e in entries {
		if !key_seen[e.key] {
			key_seen[e.key] = true
			append(&key_list, e.key)
		}
	}

	for k in key_list {
		enc, _ := dictfile.encode_key_alloc(k)
		defer delete(enc)
		append(&m.key_bytes, ..enc)
		append(&m.key_offsets, u32(len(m.key_bytes)))

		ktoks := make([dynamic]UI_Mock_Entry)
		defer delete(ktoks)
		for e in entries {
			if e.key == k {
				append(&ktoks, e)
			}
		}
		slice.sort_by(ktoks[:], proc(a, b: UI_Mock_Entry) -> bool {
			return a.cost < b.cost
		})
		for e in ktoks {
			vidx := val_map[e.value]
			raw := dict.pack_token(dict.Token{
				lid       = e.lid,
				rid       = e.rid,
				cost      = e.cost,
				value_idx = vidx,
			})
			append(&m.tokens, raw)
		}
		append(&m.key_tokens, u32(len(m.tokens)))
	}

	n_keys := len(m.key_offsets) - 1
	k_cap := ui_next_pow2(n_keys + 1)
	m.key_slots = make([]u32, k_cap)
	kmask := u32(k_cap - 1)
	for ki in 0 ..< n_keys {
		kb := m.key_bytes[m.key_offsets[ki]:m.key_offsets[ki + 1]]
		pos := dict.key_hash(kb) & kmask
		for m.key_slots[pos] != 0 {
			pos = (pos + 1) & kmask
		}
		m.key_slots[pos] = u32(ki + 1)
	}

	n_vals := len(m.value_offsets) - 1
	v_cap := ui_next_pow2(n_vals + 1)
	m.value_slots = make([]u32, v_cap)
	vmask := u32(v_cap - 1)
	for vi in 0 ..< n_vals {
		vb := m.value_bytes[m.value_offsets[vi]:m.value_offsets[vi + 1]]
		pos := dict.key_hash(vb) & vmask
		for m.value_slots[pos] != 0 {
			pos = (pos + 1) & vmask
		}
		m.value_slots[pos] = u32(vi + 1)
	}

	m.value_tok_offsets = make([]u32, n_vals + 1)
	counts := make([]u32, n_vals)
	defer delete(counts)
	for raw in m.tokens {
		tok := dict.unpack_token(raw)
		counts[tok.value_idx] += 1
	}
	acc: u32 = 0
	for vi in 0 ..< n_vals {
		m.value_tok_offsets[vi] = acc
		acc += counts[vi]
	}
	m.value_tok_offsets[n_vals] = acc
	m.value_tok_indices = make([]u32, len(m.tokens))
	cursors := make([]u32, n_vals)
	defer delete(cursors)
	copy(cursors, m.value_tok_offsets[:n_vals])
	for raw, ti in m.tokens {
		tok := dict.unpack_token(raw)
		pos := cursors[tok.value_idx]
		m.value_tok_indices[pos] = u32(ti)
		cursors[tok.value_idx] = pos + 1
	}

	pos_sq := int(pos_count * pos_count)
	m.connections = make([]i16, pos_sq)
	m.segmenter_bits = make([]u8, (pos_sq + 7) / 8)
	m.penalties = make([]u16, int(pos_count) * 2)
	m.pos_classes = make([]u64, int(pos_count))

	rules := [3]struct {
		name: string,
		id:   u16,
	}{
		{"Unknown", 1},
		{"Number", 2},
		{"FirstName", 4},
	}
	for r, idx in rules {
		off := u32(len(m.pos_rule_names))
		append(&m.pos_rule_names, ..transmute([]u8)r.name)
		append(&m.pos_rule_entries, dictfile.Pos_Rule_Entry{
			name_off = u32le(off),
			name_len = u16le(len(r.name)),
			first_id = u16le(r.id),
		})
		if int(r.id) < len(m.pos_classes) {
			m.pos_classes[r.id] |= u64(1) << u64(idx)
		}
	}

	m.view = dictfile.View{
		pos_count         = pos_count,
		key_bytes         = m.key_bytes[:],
		key_offsets       = m.key_offsets[:],
		key_slots         = m.key_slots,
		key_tokens        = m.key_tokens[:],
		tokens            = m.tokens[:],
		value_bytes       = m.value_bytes[:],
		value_offsets     = m.value_offsets[:],
		value_slots       = m.value_slots,
		value_tok_offsets = m.value_tok_offsets,
		value_tok_indices = m.value_tok_indices,
		connections       = m.connections,
		segmenter_bits    = m.segmenter_bits,
		penalties         = m.penalties,
		pos_classes       = m.pos_classes,
		pos_rules         = dictfile.Pos_Rules_View{
			entries    = m.pos_rule_entries[:],
			name_bytes = m.pos_rule_names[:],
		},
	}
	return m
}

// Deterministic test adapter for Check page tests:
//   - Replacing `橋` -> `箸` gets +7.0 nats (eligible >= 6.0 nats), `端` gets +4.0 nats (suggestion)
//   - Replacing `石` -> `意思` gets +4.5 nats (suggestion only, NOT eligible), `医師` gets +3.8 nats (suggestion)
@(private = "file")
Check_Fake_Handle :: struct {
	allocator: runtime.Allocator,
}

@(private = "file")
check_fake_open :: proc(dir: string, allocator := context.allocator) -> (model.Handle, model.Error) {
	_ = dir
	h, err := new(Check_Fake_Handle, allocator)
	if err != nil {
		return nil, .Memory
	}
	h.allocator = allocator
	return model.Handle(h), .None
}

@(private = "file")
check_fake_close :: proc(h: model.Handle) {
	if h != nil {
		fh := (^Check_Fake_Handle)(h)
		free(fh, fh.allocator)
	}
}

@(private = "file")
check_fake_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "fake-check", backend = "fake", max_tokens = 256}
}

@(private = "file")
check_fake_score :: proc(h: model.Handle, req: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = h
	_ = cancel
	if len(req.candidates) == 0 || len(out) < len(req.candidates) {
		return .Failed
	}
	orig := req.candidates[0]
	out[0] = model.Score{log_prob = -10.0}
	for i in 1 ..< len(req.candidates) {
		cand := req.candidates[i]
		lp := f32(-12.0)
		if strings.contains(cand, "箸") && !strings.contains(orig, "箸") {
			lp = -3.0 // +7.0 nats -> auto-eligible
		} else if strings.contains(cand, "端") && !strings.contains(orig, "端") {
			lp = -6.0 // +4.0 nats -> suggestion
		} else if strings.contains(cand, "意思") && !strings.contains(orig, "意思") {
			lp = -5.5 // +4.5 nats -> suggestion (below 6.0 nats auto threshold)
		} else if strings.contains(cand, "医師") && !strings.contains(orig, "医師") {
			lp = -6.2 // +3.8 nats -> second alternative suggestion
		}
		out[i] = model.Score{log_prob = lp}
	}
	return .Done
}

@(private = "file")
check_fake_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name  = "fake-check",
		open  = check_fake_open,
		close = check_fake_close,
		info  = check_fake_info,
		score = check_fake_score,
	}
}

@(private = "file")
Fake_Clipboard_State :: struct {
	text:      string,
	allocator: runtime.Allocator,
	reads:     int,
	writes:    int,
}

@(private = "file")
fake_clip_set :: proc(c: ^Fake_Clipboard_State, s: string) {
	if len(c.text) > 0 {
		delete(c.text, c.allocator)
		c.text = ""
	}
	if len(s) > 0 {
		if cloned, err := strings.clone(s, c.allocator); err == nil {
			c.text = cloned
		}
	}
}

@(private = "file")
fake_clip_destroy :: proc(c: ^Fake_Clipboard_State) {
	if len(c.text) > 0 {
		delete(c.text, c.allocator)
		c.text = ""
	}
}

@(private = "file")
fake_clip_read :: proc(user: rawptr, allocator: runtime.Allocator) -> (data: []u8, present: bool, ok: bool) {
	c := (^Fake_Clipboard_State)(user)
	if c == nil {
		return nil, false, false
	}
	c.reads += 1
	if len(c.text) == 0 {
		return nil, true, true
	}
	buf, err := make([]u8, len(c.text), allocator)
	if err != nil {
		return nil, false, false
	}
	copy(buf, c.text)
	return buf, true, true
}

@(private = "file")
fake_clip_write :: proc(user: rawptr, value: string) -> bool {
	c := (^Fake_Clipboard_State)(user)
	if c == nil {
		return false
	}
	c.writes += 1
	fake_clip_set(c, value)
	return true
}

// S11 Acceptance #3: Check page finds errors in pasted text, applies them one by one,
// lets the user choose another candidate for each place, applies all eligible ones together,
// and copies the result — all in gekko's unattended mode without showing a window.
@(test)
test_s11_check_page_four_actions_unattended :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-s11-check-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	guard := set_temp_konbu_home(tmp)
	defer restore_konbu_home(&guard)

	md := build_ui_check_mock_dict()
	defer ui_mock_dict_destroy(&md)

	clip := Fake_Clipboard_State{allocator = context.allocator}
	defer fake_clip_destroy(&clip)
	fake_clip_set(&clip, "橋と石。橋。")

	Check_Test_State :: struct {
		t:               ^testing.T,
		clip:            ^Fake_Clipboard_State,
		stage:           int,
		ticks:           int,
		found_count:     int,
		after_alt_apply: string,
		after_all_apply: string,
		copied_text:     string,
		after_revert:    string,
	}
	ts := Check_Test_State{t = t, clip = &clip}
	defer {
		delete(ts.after_alt_apply)
		delete(ts.after_all_apply)
		delete(ts.copied_text)
		delete(ts.after_revert)
	}

	step :: proc(app: ^App, w: ^window.Window) {
		s := (^Check_Test_State)(app.config.unattended_user)
		s.ticks += 1
		if s.ticks > 800 {
			testing.expect(s.t, false, "timed out in unattended check page test")
			window.request_close(w)
			return
		}
		switch s.stage {
		case 0:
			if app.draws >= 1 {
				assert_unattended_inert(s.t, w)
				testing.expect(s.t, app.check_slot_ready, "gekko text_field slot bound")
				// Paste via explicit user action (Paste button).
				testing.expect(s.t, app_click_control(app, ID_CHECK_PASTE), "click Paste")
				testing.expect_value(s.t, tf.text(&app.check_field), "橋と石。橋。")
				// Click Check.
				testing.expect(s.t, app_click_control(app, ID_CHECK_RUN), "click Check")
				s.stage = 1
			}
		case 1:
			if app.check.fix.phase == .Showing && app.check.checks_completed >= 1 {
				s.found_count = len(app.check.findings)
				testing.expect_value(s.t, s.found_count, 3)
				// Finding 0: 橋 -> 箸 (eligible), Finding 1: 石 -> [意思, 医師] (non-eligible), Finding 2: 橋 -> 箸 (eligible).
				testing.expect(s.t, app.check.findings[0].finding.eligible, "finding 0 eligible")
				testing.expect(s.t, !app.check.findings[1].finding.eligible, "finding 1 suggestion only")
				testing.expect(s.t, app.check.findings[2].finding.eligible, "finding 2 eligible")
				testing.expect(s.t, len(app.check.findings[1].finding.alternatives) >= 2, "finding 1 has >=2 alternatives")

				// Scroll finding 1 into view if needed, choose 2nd candidate ("医師"), and apply one by one.
				app_set_scroll(app, app_max_scroll(app) * 0.4)
				alt_id := check_alt_control_id(1, 1)
				if _, ok_r := app_control_rect(app, alt_id); !ok_r {
					app_set_scroll(app, app_max_scroll(app))
				}
				testing.expect(s.t, app_click_control(app, alt_id), "choose 2nd candidate for finding 1")
				testing.expect_value(s.t, app.check.findings[1].chosen_alt, 1)
				testing.expect_value(s.t, finding_selected_surface(&app.check.findings[1]), "医師")

				apply1_id := check_apply_one_control_id(1)
				if _, ok_a := app_control_rect(app, apply1_id); !ok_a {
					app_set_scroll(app, app_max_scroll(app))
				}
				testing.expect(s.t, app_click_control(app, apply1_id), "apply finding 1 with chosen candidate")
				s.after_alt_apply = strings.clone(tf.text(&app.check_field))
				testing.expect_value(s.t, s.after_alt_apply, "橋と医師。橋。")

				// Scroll back to top bar buttons, apply all eligible together (findings 0 and 2).
				app_set_scroll(app, 0)
				testing.expect(s.t, app_click_control(app, ID_CHECK_APPLY_ALL), "apply all eligible")
				s.after_all_apply = strings.clone(tf.text(&app.check_field))
				testing.expect_value(s.t, s.after_all_apply, "箸と医師。箸。")

				// Copy result to clipboard.
				testing.expect(s.t, app_click_control(app, ID_CHECK_COPY), "copy result")
				s.copied_text = strings.clone(s.clip.text)
				testing.expect_value(s.t, s.copied_text, "箸と医師。箸。")

				// Also verify Revert restores exact original text.
				testing.expect(s.t, app_click_control(app, ID_CHECK_REVERT), "revert applied")
				s.after_revert = strings.clone(tf.text(&app.check_field))
				testing.expect_value(s.t, s.after_revert, "橋と石。橋。")

				s.stage = 2
			}
		case 2:
			if window.gpu_snapshot(w).finished >= 2 {
				window.request_close(w)
				s.stage = 3
			}
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page       = .Check,
		manifest_path      = "models/models.json",
		unattended         = true,
		has_clipboard      = true,
		clipboard          = tf.Clipboard{user = &clip, read = fake_clip_read, write = fake_clip_write},
		has_dict_override  = true,
		dict_view_override = md.view,
		has_check_adapter  = true,
		check_adapter      = check_fake_adapter(),
		check_model_dir    = "fake-dir",
		unattended_step    = step,
		unattended_user    = &ts,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "unattended check window succeeded")
	testing.expect(t, res.gpu.completed >= 2 && res.gpu.failed == 0, "Metal frames completed cleanly")
	testing.expect_value(t, ts.stage, 3)
	testing.expect_value(t, ts.found_count, 3)
	testing.expect_value(t, ts.after_alt_apply, "橋と医師。橋。")
	testing.expect_value(t, ts.after_all_apply, "箸と医師。箸。")
	testing.expect_value(t, ts.copied_text, "箸と医師。箸。")
	testing.expect_value(t, ts.after_revert, "橋と石。橋。")
	testing.expect_value(t, clip.reads, 1)
	testing.expect_value(t, clip.writes, 1)
}

// Verify Check page reports no-model cleanly (design 10.2) and renders via offscreen capture at 1x and 2x.
@(test)
test_s11_check_page_no_model_and_offscreen_capture :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-s11-nomodel-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	guard := set_temp_konbu_home(tmp)
	defer restore_konbu_home(&guard)

	// Configure settings.json with model="none".
	cfg_path, _ := filepath.join({tmp, "settings.json"}, context.allocator)
	defer delete(cfg_path)
	s0 := settings.defaults()
	s0.model = .None
	_, serr := settings.save_fields(cfg_path, s0, settings.ALL_FIELDS, context.allocator)
	testing.expect_value(t, serr, settings.Error.None)

	clip := Fake_Clipboard_State{allocator = context.allocator}
	defer fake_clip_destroy(&clip)
	fake_clip_set(&clip, "橋を渡る。")

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page  = .Check,
		manifest_path = "models/models.json",
		unattended    = true,
		has_clipboard = true,
		clipboard     = tf.Clipboard{user = &clip, read = fake_clip_read, write = fake_clip_write},
	}))
	defer app_destroy(&app)

	testing.expect(t, app_click_control(&app, ID_CHECK_PASTE))
	testing.expect(t, app_click_control(&app, ID_CHECK_RUN))
	testing.expect_value(t, len(app.check.findings), 0)
	testing.expect(t, app.check.last_stats.no_model, "no_model recorded")
	testing.expect(t, app_has_label_containing(&app, "No model available"), "no-model status shown")

	painter: paint.Painter
	testing.expect_value(t, paint.init(&painter, {max_quads = MAX_SCENE_QUADS, max_labels = MAX_SCENE_LABELS}), paint.Error.None)
	defer paint.destroy(&painter)

	for scale in ([2]f64{1.0, 2.0}) {
		app.scale = scale
		testing.expect(t, app_rebuild_scene(&app))
		sc := paint.Scene{
			scene      = &app.scene,
			generation = app.generation,
			width      = app.width,
			height     = app.height,
			scale      = scale,
			clear      = {0.96, 0.96, 0.97, 1.0},
			labels     = app.labels[:],
		}
		px, cerr := paint.capture(&painter, sc)
		testing.expect_value(t, cerr, paint.Error.None)
		testing.expect(t, len(px.data) > 0, "check page capture non-empty")
		paint.release(&px)
	}
}

// S11a Review L1 regression: fast local download with NO progress barrier updates Installed badge
// and never exposes a torn terminal snapshot.
@(test)
test_s11a_l1_fast_download_without_barrier_updates_installed :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)

	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)

	Fast_State :: struct {
		t:     ^testing.T,
		stage: int,
		ticks: int,
	}
	fs := Fast_State{t = t}

	step :: proc(app: ^App, w: ^window.Window) {
		s := (^Fast_State)(app.config.unattended_user)
		s.ticks += 1
		if s.ticks > 600 {
			testing.expect(s.t, false, "fast download timed out")
			window.request_close(w)
			return
		}
		// Never observe a torn terminal stage while active == true.
		if app.dl_snap.active {
			testing.expect(s.t, app.dl_snap.stage != .Done && app.dl_snap.stage != .Failed && app.dl_snap.stage != .Cancelled, "L1: no torn terminal stage while active")
		}
		switch s.stage {
		case 0:
			if app.draws >= 1 {
				testing.expect(s.t, !app.models[0].installed)
				testing.expect(s.t, app_click_control(app, ID_MODEL_ACTION_BASE))
				s.stage = 1
			}
		case 1:
			if !app.dl_snap.active && app.dl_snap.stage == .Done {
				testing.expect(s.t, app.models[0].installed, "L1: installed flag updated even without barrier")
				testing.expect(s.t, app_has_label_containing(app, "Re-download"), "L1: Re-download button shown")
				window.request_close(w)
				s.stage = 2
			}
		}
	}

	app: App
	res, ok := run_ui(&app, App_Config{
		initial_page         = .Models,
		manifest_path        = fx.manifest_ok,
		base_url             = fx.base_url,
		unattended           = true,
		config_override = &fx.cfg,
		progress_hook        = nil, // explicitly NO barrier
		unattended_step      = step,
		unattended_user      = &fs,
	})
	defer app_destroy(&app)

	testing.expect(t, ok && window.result_ok(res), "fast download unattended session ok")
	testing.expect_value(t, fs.stage, 2)
}

// S11a Review L3 regression: moving pointer to background or sending .Leave clears hover_id
// and rebuilds the scene + requests display.
@(test)
test_s11a_l3_pointer_leave_and_background_clears_hover_and_redraws :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-s11a-l3-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	guard := set_temp_konbu_home(tmp)
	defer restore_konbu_home(&guard)

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page  = .Settings,
		manifest_path = "models/models.json",
		unattended    = true,
	}))
	defer app_destroy(&app)

	r, ok_r := app_control_rect(&app, ID_TOGGLE_LIVE)
	testing.expect(t, ok_r)
	cx := f64(r.left) + f64(r.width) * 0.5
	cy := f64(r.top) + f64(r.height) * 0.5

	// Hover over button.
	app_handle_pointer(&app, window.Pointer{kind = .Move, x = cx, y = cy})
	testing.expect_value(t, app.hover_id, ID_TOGGLE_LIVE)
	gen1 := app.generation

	// Move onto background (top-right corner of background area).
	app_handle_pointer(&app, window.Pointer{kind = .Move, x = 5.0, y = 550.0})
	testing.expect_value(t, app.hover_id, ui.NO_ID)
	testing.expect(t, app.generation > gen1, "L3: background move rebuilds scene")

	// Hover again, then send .Leave -> must clear hover_id and rebuild scene immediately.
	app_handle_pointer(&app, window.Pointer{kind = .Move, x = cx, y = cy})
	testing.expect_value(t, app.hover_id, ID_TOGGLE_LIVE)
	gen2 := app.generation

	app_handle_pointer(&app, window.Pointer{kind = .Leave, x = cx, y = cy})
	testing.expect_value(t, app.hover_id, ui.NO_ID)
	testing.expect(t, !app.dirty, "L3: .Leave rebuilt scene instead of returning early")
	testing.expect(t, app.generation > gen2, "L3: .Leave incremented scene generation")
}

// G3 / H2 regression: Check page discovers and opens an installed `genmai-90M` model under
// KONBU_HOME/models using `gpt2.ADAPTER_NAME` without `has_check_adapter` or `check_model_dir`.
@(test)
test_s11_check_page_discovers_installed_genmai_without_overrides :: proc(t: ^testing.T) {
	tmp_root, terr := os.make_directory_temp("", "konbu-g3-check-discover-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp_root)
		delete(tmp_root)
	}
	konbu_home, _ := filepath.join({tmp_root, "konbu_home"}, context.allocator)
	repo_dir, _ := filepath.join({tmp_root, "repo"}, context.allocator)
	models_dir, _ := filepath.join({konbu_home, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp_root, "manifest_genmai.json"}, context.allocator)
	sf_path, _ := filepath.join({repo_dir, "model.safetensors"}, context.allocator)
	cfg_path, _ := filepath.join({repo_dir, "config.json"}, context.allocator)
	tok_path, _ := filepath.join({repo_dir, "tokenizer.json"}, context.allocator)
	defer {
		delete(konbu_home); delete(repo_dir); delete(models_dir); delete(manifest_path)
		delete(sf_path); delete(cfg_path); delete(tok_path)
	}
	testing.expect_value(t, os.make_directory(konbu_home), os.ERROR_NONE)
	testing.expect_value(t, os.make_directory(repo_dir), os.ERROR_NONE)
	testing.expect_value(t, os.make_directory(models_dir), os.ERROR_NONE)

	guard := set_temp_konbu_home(konbu_home)
	defer restore_konbu_home(&guard)

	// Tiny synthetic GPT-2 safetensors + config + tokenizer for offline genmai-90M installation.
	cfg_json := `{"vocab_size":8,"n_embd":64,"n_inner":128,"n_layer":1,"n_head":2,"n_positions":64,"layer_norm_epsilon":1e-5}`
	testing.expect_value(t, os.write_entire_file(cfg_path, transmute([]u8)cfg_json), os.ERROR_NONE)
	tok_json := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"a":4,"b":5,"c":6,"d":7},"merges":[]}}`
	testing.expect_value(t, os.write_entire_file(tok_path, transmute([]u8)tok_json), os.ERROR_NONE)

	C := u64(64)
	I := u64(128)
	V := u64(8)
	M := u64(64)
	Sf_Spec :: struct { name: string, numel: u64 }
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
		blen := sp.numel * 2
		fmt.sbprintf(&hdr_b, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, sp.name, sp.numel, cursor, cursor + blen)
		cursor += blen
	}
	strings.write_byte(&hdr_b, '}')
	hdr_str := strings.to_string(hdr_b)
	sf_buf := make([]u8, 8 + len(hdr_str) + int(cursor))
	defer delete(sf_buf)
	(^u64)(raw_data(sf_buf))^ = u64(len(hdr_str))
	copy(sf_buf[8:8 + len(hdr_str)], transmute([]u8)hdr_str)
	testing.expect_value(t, os.write_entire_file(sf_path, sf_buf), os.ERROR_NONE)

	sf_sha := sha256_hex(sf_buf)
	cfg_sha := sha256_hex(transmute([]u8)cfg_json)
	tok_sha := sha256_hex(transmute([]u8)tok_json)
	defer { delete(sf_sha); delete(cfg_sha); delete(tok_sha) }

	manifest_str := fmt.aprintf(
		`{{"models":[{{"name":"genmai-90M","adapter":"gpt2","repository":"example/genmai-90M","revision":"rev1","base_model":"example/base","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}]}}`,
		len(sf_buf), sf_sha, len(cfg_json), cfg_sha, len(tok_json), tok_sha,
	)
	defer delete(manifest_str)
	testing.expect_value(t, os.write_entire_file(manifest_path, transmute([]u8)manifest_str), os.ERROR_NONE)

	encoded_repo, was_alloc := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if was_alloc { delete(encoded_repo) }
	base_url := fmt.aprintf("file://%s", encoded_repo)
	defer delete(base_url)

	rf := model_fetch.fetch_model(model_fetch.Fetch_Options{
		manifest_path = manifest_path,
		model_name    = "genmai-90M",
		out_dir       = models_dir,
		base_url      = base_url,
	})
	defer delete(rf.err_msg)
	testing.expect(t, rf.ok, rf.err_msg)

	inst, ierr := model_fetch.inspect_model(models_dir, "genmai-90M", gpt2.ADAPTER_NAME, context.allocator)
	testing.expect_value(t, inst, model_fetch.Install_State.Installed)
	testing.expect_value(t, ierr, model.Error.None)

	md := build_ui_check_mock_dict()
	defer ui_mock_dict_destroy(&md)

	clip := Fake_Clipboard_State{allocator = context.allocator}
	defer fake_clip_destroy(&clip)
	fake_clip_set(&clip, "橋と石。")

	// Default settings select genmai-90M; NO has_check_adapter and NO check_model_dir.
	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page       = .Check,
		manifest_path      = manifest_path,
		unattended         = true,
		has_clipboard      = true,
		clipboard          = tf.Clipboard{user = &clip, read = fake_clip_read, write = fake_clip_write},
		has_dict_override  = true,
		dict_view_override = md.view,
	}))
	defer app_destroy(&app)

	testing.expect_value(t, app.cfg.model, settings.Model_Choice.Genmai_90M)
	testing.expect(t, app_click_control(&app, ID_CHECK_PASTE))
	testing.expect(t, app_click_control(&app, ID_CHECK_RUN))
	testing.expect(t, app.check.worker != nil, "H2: Check page resolved and started real genmai worker")
	testing.expect(t, !app.check.last_stats.no_model, "H2: must not fail with no_model")

	completed := false
	for _ in 0 ..< 400 {
		_ = app_poll_check(&app)
		if app.check.checks_completed >= 1 {
			completed = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, completed, "H2: Check completed using discovered genmai-90M model")
	snap := worker.snapshot(app.check.worker)
	testing.expect(t, snap.model_state == .Ready, "H2: worker model_state == .Ready")
	testing.expect(t, app.check.last_stats.batches_done >= 1, "H2: real gpt2 adapter scored at least one batch")
	testing.expect(t, !app.check.last_stats.no_model, "H2: stats.no_model remains false")
	testing.expect(t, !app_has_label_containing(&app, "No model available"), "H2: no 'No model available' error shown")
}

// M1 regression: offscreen capture of the Check page while findings are shown verifies
// that finding card borders/backgrounds are painted BEFORE candidate pills and Apply buttons
// (not an opaque border rectangle covering the buttons).
@(test)
test_s11_check_page_findings_offscreen_capture_buttons_visible :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-s11-m1-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	guard := set_temp_konbu_home(tmp)
	defer restore_konbu_home(&guard)

	md := build_ui_check_mock_dict()
	defer ui_mock_dict_destroy(&md)

	clip := Fake_Clipboard_State{allocator = context.allocator}
	defer fake_clip_destroy(&clip)
	fake_clip_set(&clip, "橋と石。")

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page       = .Check,
		manifest_path      = "models/models.json",
		unattended         = true,
		has_clipboard      = true,
		clipboard          = tf.Clipboard{user = &clip, read = fake_clip_read, write = fake_clip_write},
		has_dict_override  = true,
		dict_view_override = md.view,
		has_check_adapter  = true,
		check_adapter      = check_fake_adapter(),
		check_model_dir    = "fake-dir",
	}))
	defer app_destroy(&app)

	testing.expect(t, app_click_control(&app, ID_CHECK_PASTE))
	testing.expect(t, app_click_control(&app, ID_CHECK_RUN))
	ready := false
	for _ in 0 ..< 400 {
		_ = app_poll_check(&app)
		if app.check.fix.phase == .Showing && len(app.check.findings) >= 2 {
			ready = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, ready, "M1: findings ready for offscreen capture")

	sample_bgra :: proc(px: paint.Pixels, x, y: int) -> (r, g, b: f32) {
		cx := clamp(x, 0, px.width - 1)
		cy := clamp(y, 0, px.height - 1)
		off := (cy * px.width + cx) * 4
		b = f32(px.data[off + 0]) / 255.0
		g = f32(px.data[off + 1]) / 255.0
		r = f32(px.data[off + 2]) / 255.0
		return
	}
	color_close :: proc(r, g, b: f32, want: ui.Color) -> bool {
		tol := f32(0.08)
		return abs(r - want.r) <= tol && abs(g - want.g) <= tol && abs(b - want.b) <= tol
	}

	painter: paint.Painter
	testing.expect_value(t, paint.init(&painter, {max_quads = MAX_SCENE_QUADS, max_labels = MAX_SCENE_LABELS}), paint.Error.None)
	defer paint.destroy(&painter)

	for scale in ([2]f64{1.0, 2.0}) {
		app.scale = scale
		testing.expect(t, app_rebuild_scene(&app))

		sel_alt_r, ok_sel := app_control_rect(&app, check_alt_control_id(0, 0))
		unsel_alt_r, ok_unsel := app_control_rect(&app, check_alt_control_id(0, 1))
		apply_r, ok_apply := app_control_rect(&app, check_apply_one_control_id(0))
		testing.expect(t, ok_sel && ok_unsel && ok_apply, "M1: finding 0 controls visible in viewport")

		px, cerr := paint.capture(&painter, paint.Scene{
			scene      = &app.scene,
			generation = app.generation,
			width      = app.width,
			height     = app.height,
			scale      = scale,
			clear      = COLOR_BG,
			labels     = app.labels[:],
		})
		testing.expect_value(t, cerr, paint.Error.None)
		defer paint.release(&px)

		// Sample top-left interior padding (away from text glyph pixels) of each button and the card body.
		sr, sg, sb := sample_bgra(px, int(f64(sel_alt_r.left + 3) * scale), int(f64(sel_alt_r.top + 3) * scale))
		testing.expect(t, color_close(sr, sg, sb, COLOR_ACCENT), fmt.tprintf("M1: selected alt pill covered (got %.2f,%.2f,%.2f)", sr, sg, sb))

		ur, ug, ub := sample_bgra(px, int(f64(unsel_alt_r.left + 3) * scale), int(f64(unsel_alt_r.top + 3) * scale))
		testing.expect(t, color_close(ur, ug, ub, COLOR_BTN), fmt.tprintf("M1: unselected alt pill covered (got %.2f,%.2f,%.2f)", ur, ug, ub))

		ar, ag, ab := sample_bgra(px, int(f64(apply_r.left + 3) * scale), int(f64(apply_r.top + 3) * scale))
		testing.expect(t, color_close(ar, ag, ab, COLOR_ACCENT), fmt.tprintf("M1: Apply button covered (got %.2f,%.2f,%.2f)", ar, ag, ab))

		cr, cg, cb := sample_bgra(px, int(f64(apply_r.left + apply_r.width + 24) * scale), int(f64(apply_r.top + 12) * scale))
		testing.expect(t, color_close(cr, cg, cb, COLOR_CARD), fmt.tprintf("M1: finding card background not COLOR_CARD (got %.2f,%.2f,%.2f)", cr, cg, cb))
	}
}

// M2 regression: Check_Handoff preserves worker's gated_on_result so core/request.deliver
// runs on the main thread inside app_poll_check. A batch whose deadline expires while queued
// must be converted to .Deadline instead of accepted as .Scores.
@(test)
test_s11_check_page_handoff_runs_request_deliver_gate :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-s11-m2-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	guard := set_temp_konbu_home(tmp)
	defer restore_konbu_home(&guard)

	md := build_ui_check_mock_dict()
	defer ui_mock_dict_destroy(&md)

	clip := Fake_Clipboard_State{allocator = context.allocator}
	defer fake_clip_destroy(&clip)
	fake_clip_set(&clip, "橋。")

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page       = .Check,
		manifest_path      = "models/models.json",
		unattended         = true,
		has_clipboard      = true,
		clipboard          = tf.Clipboard{user = &clip, read = fake_clip_read, write = fake_clip_write},
		has_dict_override  = true,
		dict_view_override = md.view,
		has_check_adapter  = true,
		check_adapter      = check_fake_adapter(),
		check_model_dir    = "fake-dir",
	}))
	defer app_destroy(&app)

	testing.expect(t, app_click_control(&app, ID_CHECK_PASTE))
	testing.expect(t, app_click_control(&app, ID_CHECK_RUN))

	// Wait until the worker enqueues the scored result into Check_Handoff without polling yet.
	h := app.check.handoff
	queued := false
	for _ in 0 ..< 400 {
		sync.mutex_lock(&h.mutex)
		if len(h.queue) >= 1 {
			item := &h.queue[0]
			testing.expect(t, item.on_result != nil, "M2: handoff preserves worker gated_on_result")
			if item.res != nil && item.res.job != nil {
				// Simulate BATCH_DEADLINE_MS expiring while waiting in the main-thread queue.
				item.res.job.deadline = time.tick_add(time.tick_now(), -10 * time.Millisecond)
			}
			queued = true
		}
		sync.mutex_unlock(&h.mutex)
		if queued {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, queued, "M2: worker enqueued result")

	// Drain on main thread: gated_on_result -> core/request.deliver must convert .Scores to .Deadline.
	testing.expect(t, app_poll_check(&app))
	testing.expect(t, app.check.fix.phase == .Idle, "M2: 0 findings transitions fix.phase to .Idle")
	testing.expect(t, app.check.checks_completed >= 1, "M2: check finalized after gated deadline")
	testing.expect_value(t, len(app.check.findings), 0)
	testing.expect_value(t, app.check.last_stats.batches_done, u32(0))
	testing.expect(t, app.check.last_stats.batches_failed >= 1, "M2: expired queued batch converted to .Deadline by request.deliver gate")
}

// G4a L2 regression: Check page surfaces dictfile.error_message(derr) on open failure
// (e.g. old v1/v2 dictionary file) instead of hiding the reason behind a generic message.
@(test)
test_g4a_check_page_reports_old_dictionary_error_message :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-g4a-l2-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	guard := set_temp_konbu_home(tmp)
	defer restore_konbu_home(&guard)

	old_dict_path, jerr := filepath.join({tmp, "old-v1.dict"}, context.allocator)
	testing.expect_value(t, jerr, mem.Allocator_Error.None)
	defer delete(old_dict_path)

	buf := make([]u8, int(dictfile.PAGE_SIZE))
	defer delete(buf)
	magic := dictfile.MAGIC
	copy(buf[:8], magic[:])
	v1 := u32le(dictfile.VERSION_V1)
	mem.copy(&buf[8], &v1, 4)
	testing.expect_value(t, os.write_entire_file(old_dict_path, buf), os.ERROR_NONE)

	clip := Fake_Clipboard_State{allocator = context.allocator}
	defer fake_clip_destroy(&clip)
	fake_clip_set(&clip, "橋。")

	app: App
	testing.expect(t, app_init(&app, App_Config{
		initial_page      = .Check,
		manifest_path     = "models/models.json",
		unattended        = true,
		has_clipboard     = true,
		clipboard         = tf.Clipboard{user = &clip, read = fake_clip_read, write = fake_clip_write},
		dict_path         = old_dict_path,
		has_check_adapter = true,
		check_adapter     = check_fake_adapter(),
		check_model_dir   = "fake-dir",
	}))
	defer app_destroy(&app)

	testing.expect(t, app_click_control(&app, ID_CHECK_PASTE))
	testing.expect(t, app_click_control(&app, ID_CHECK_RUN))

	testing.expect(t, app.check.status_is_error, "L2: old dictionary open failure sets error status")
	testing.expect(
		t,
		strings.contains(app.check.status_msg, dictfile.error_message(.Old_Version)),
		fmt.tprintf("L2: status should surface dictfile.error_message(.Old_Version), got: %q", app.check.status_msg),
	)
}

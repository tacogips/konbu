package konbu_ui

// Keys configuration page (`キー`) and read-only macOS input-source shortcut conflict detection.
// Portable package: zero Apple framework imports; reads `com.apple.symbolichotkeys.plist`
// strictly read-only via `/usr/bin/plutil -convert json -o -` on macOS (skipped in unattended tests).

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

import ui "gekko:ui"
import window "gekko:window"

import "konbu:settings"

@(private = "file")
MAX_SYMBOLIC_HOTKEYS_BYTES :: 256 * 1024

when ODIN_OS == .Darwin {
	@(private = "file")
	posix_spawn_file_actions_t :: distinct rawptr
	@(private = "file")
	posix_spawnattr_t :: distinct rawptr
	@(private = "file")
	POSIX_SPAWN_CLOEXEC_DEFAULT :: c.short(0x4000)

	foreign import libc "system:System"

	@(private = "file")
	@(default_calling_convention = "c")
	foreign libc {
		posix_spawn_file_actions_init    :: proc(actions: ^posix_spawn_file_actions_t) -> c.int ---
		posix_spawn_file_actions_destroy :: proc(actions: ^posix_spawn_file_actions_t) -> c.int ---
		posix_spawn_file_actions_adddup2 :: proc(actions: ^posix_spawn_file_actions_t, fd: posix.FD, newfd: posix.FD) -> c.int ---
		posix_spawnattr_init             :: proc(attr: ^posix_spawnattr_t) -> c.int ---
		posix_spawnattr_destroy          :: proc(attr: ^posix_spawnattr_t) -> c.int ---
		posix_spawnattr_setflags         :: proc(attr: ^posix_spawnattr_t, flags: c.short) -> c.int ---
	}
}

// Read-only loader for macOS `com.apple.symbolichotkeys` input source switch shortcuts (60 & 61).
// Never writes to ~/Library; never reads any third-party app files (window managers, Karabiner).
@(private)
load_macos_input_source_hotkeys :: proc(allocator: runtime.Allocator) -> (hotkeys: [2]settings.System_Hotkey, count: int) {
	when ODIN_OS != .Darwin {
		return {}, 0
	} else {
		home, has_home := os.lookup_env("HOME", allocator)
		if !has_home || len(home) == 0 {
			if has_home {
				delete(home, allocator)
			}
			return {}, 0
		}
		defer delete(home, allocator)

		plist_path, jerr := filepath.join({home, "Library", "Preferences", "com.apple.symbolichotkeys.plist"}, allocator)
		if jerr != nil {
			return {}, 0
		}
		defer delete(plist_path, allocator)
		if !os.exists(plist_path) {
			return {}, 0
		}

		// Spawn `/usr/bin/plutil -convert json -o - <plist_path>` with a pipe for stdout (read-only).
		fds: [2]posix.FD
		if posix.pipe(&fds) != .OK {
			return {}, 0
		}
		read_fd := fds[0]
		write_fd := fds[1]
		read_closed := false
		write_closed := false
		defer if !read_closed {
			_ = posix.close(read_fd)
		}
		defer if !write_closed {
			_ = posix.close(write_fd)
		}

		actions: posix_spawn_file_actions_t
		if posix_spawn_file_actions_init(&actions) != 0 {
			return {}, 0
		}
		defer _ = posix_spawn_file_actions_destroy(&actions)

		dev_null := posix.open("/dev/null", {})
		defer if dev_null >= 0 {
			_ = posix.close(dev_null)
		}
		if dev_null >= 0 {
			_ = posix_spawn_file_actions_adddup2(&actions, dev_null, posix.STDIN_FILENO)
			_ = posix_spawn_file_actions_adddup2(&actions, dev_null, posix.STDERR_FILENO)
		}
		if posix_spawn_file_actions_adddup2(&actions, write_fd, posix.STDOUT_FILENO) != 0 {
			return {}, 0
		}

		attr: posix_spawnattr_t
		if posix_spawnattr_init(&attr) != 0 {
			return {}, 0
		}
		defer _ = posix_spawnattr_destroy(&attr)
		if posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) != 0 {
			return {}, 0
		}

		c_path, cerr := strings.clone_to_cstring(plist_path, allocator)
		if cerr != nil {
			return {}, 0
		}
		defer delete(c_path, allocator)

		cargv := [?]cstring{
			"/usr/bin/plutil",
			"-convert",
			"json",
			"-o",
			"-",
			c_path,
			nil,
		}
		pid: posix.pid_t
		rc := posix.posix_spawn(&pid, cargv[0], &actions, &attr, raw_data(cargv[:]), posix.environ)
		_ = posix.close(write_fd)
		write_closed = true
		if rc != .NONE {
			return {}, 0
		}

		out_buf, berr := make([dynamic]u8, 0, 8192, allocator)
		if berr != nil {
			status: c.int
			_ = posix.waitpid(pid, &status, {})
			return {}, 0
		}
		defer delete(out_buf)

		chunk: [4096]u8
		for len(out_buf) < MAX_SYMBOLIC_HOTKEYS_BYTES {
			n := posix.read(read_fd, raw_data(chunk[:]), len(chunk))
			if n <= 0 {
				break
			}
			rem := MAX_SYMBOLIC_HOTKEYS_BYTES - len(out_buf)
			take := min(int(n), rem)
			if _, aerr := append(&out_buf, ..chunk[:take]); aerr != nil {
				break
			}
		}
		_ = posix.close(read_fd)
		read_closed = true

		status: c.int
		_ = posix.waitpid(pid, &status, {})

		if len(out_buf) == 0 {
			return {}, 0
		}
		return settings.parse_symbolic_hotkeys_json(out_buf[:], allocator)
	}
}

@(private)
set_keys_msg :: proc(app: ^App, msg: string, is_error := false) {
	if len(app.keys_msg) > 0 {
		delete(app.keys_msg, app.allocator)
		app.keys_msg = ""
	}
	app.keys_msg_is_error = is_error
	if len(msg) > 0 {
		if cloned, cerr := strings.clone(msg, app.allocator); cerr == nil {
			app.keys_msg = cloned
		}
	}
}

@(private)
keys_cancel_recording :: proc(app: ^App, show_note := false) {
	if !app.keys_recording {
		return
	}
	app.keys_recording = false
	app.keys_recording_add = false
	if show_note {
		set_keys_msg(app, TEXT_KEYS_RECORD_CANCELLED, is_error = false)
	}
	app.dirty = true
}

@(private)
keys_start_change :: proc(app: ^App, act: settings.Key_Action, slot: int) {
	if slot < 0 || slot >= int(app.cfg.keys[act].count) {
		return
	}
	app.keys_recording = true
	app.keys_recording_action = act
	app.keys_recording_slot = slot
	app.keys_recording_add = false
	set_keys_msg(app, "", is_error = false)
	app.dirty = true
}

@(private)
keys_start_add :: proc(app: ^App, act: settings.Key_Action) {
	if int(app.cfg.keys[act].count) >= settings.MAX_CHORDS_PER_ACTION {
		set_keys_msg(app, TEXT_KEYS_ERR_FULL, is_error = true)
		app.dirty = true
		return
	}
	app.keys_recording = true
	app.keys_recording_action = act
	app.keys_recording_slot = int(app.cfg.keys[act].count)
	app.keys_recording_add = true
	set_keys_msg(app, "", is_error = false)
	app.dirty = true
}

@(private)
keys_remove_chord :: proc(app: ^App, act: settings.Key_Action, slot: int) {
	keys_cancel_recording(app, show_note = false)
	b := app.cfg.keys[act]
	if slot < 0 || slot >= int(b.count) {
		return
	}
	want := app.cfg
	nb := &want.keys[act]
	n := int(nb.count)
	for i := slot; i + 1 < n; i += 1 {
		nb.chords[i] = nb.chords[i + 1]
	}
	nb.chords[n - 1] = {}
	nb.count -= 1
	save_settings(app, want, {.Keys})
	if app.save_error == .None {
		set_keys_msg(app, TEXT_KEYS_REMOVED, is_error = false)
	} else {
		set_keys_msg(app, TEXT_STATUS_SAVE_FAILED, is_error = true)
	}
	app.dirty = true
}

@(private)
keys_reset_defaults :: proc(app: ^App) {
	keys_cancel_recording(app, show_note = false)
	want := app.cfg
	want.keys = settings.default_keys()
	save_settings(app, want, {.Keys})
	if app.save_error == .None {
		set_keys_msg(app, TEXT_KEYS_RESET_DONE, is_error = false)
	} else {
		set_keys_msg(app, TEXT_STATUS_SAVE_FAILED, is_error = true)
	}
	app.dirty = true
}

@(private = "file")
is_modifier_only_keycode :: proc "contextless" (kc: u16) -> bool {
	switch kc {
	case window.KEY_SHIFT, window.KEY_RIGHT_SHIFT,
	     window.KEY_CONTROL, window.KEY_RIGHT_CONTROL,
	     window.KEY_OPTION, window.KEY_RIGHT_OPTION,
	     window.KEY_COMMAND, window.KEY_RIGHT_COMMAND,
	     window.KEY_CAPS_LOCK, window.KEY_FUNCTION:
		return true
	}
	return false
}

@(private = "file")
chord_from_window_key :: proc "contextless" (e: window.Key) -> settings.Key_Chord {
	smods: settings.Key_Mods
	if .Control in e.modifiers { smods += {.Control} }
	if .Option  in e.modifiers { smods += {.Option}  }
	if .Command in e.modifiers { smods += {.Command} }
	if .Shift   in e.modifiers { smods += {.Shift}   }
	kc := settings.VK_RETURN if e.key_code == window.KEY_KEYPAD_ENTER else e.key_code
	return settings.Key_Chord{keycode = kc, mods = smods}
}

@(private)
system_conflict_label_ja :: proc "contextless" (sys_id: int) -> string {
	switch sys_id {
	case 60: return TEXT_KEYS_SYS_CONFLICT_60
	case 61: return TEXT_KEYS_SYS_CONFLICT_61
	}
	return ""
}

// Record the next pressed key chord while on the `キー` page.
@(private)
keys_handle_key :: proc(app: ^App, e: window.Key) -> bool {
	if app == nil || app.page != .Keys || !app.keys_recording || e.kind != .Down {
		return false
	}
	if is_modifier_only_keycode(e.key_code) {
		return true
	}
	chord := chord_from_window_key(e)
	// Plain Escape cancels recording without changing any binding.
	if chord.keycode == settings.VK_ESCAPE && chord.mods == {} {
		keys_cancel_recording(app, show_note = true)
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
		return true
	}

	act := app.keys_recording_action
	replace_idx := -1 if app.keys_recording_add else app.keys_recording_slot
	verr, conflict_act := settings.validate_chord_for_action(app.cfg.keys, act, replace_idx, chord)
	if verr != .None {
		switch verr {
		case .Plain_Typing:
			set_keys_msg(app, TEXT_KEYS_ERR_PLAIN, is_error = true)
		case .Reserved_Basic:
			set_keys_msg(app, TEXT_KEYS_ERR_RESERVED, is_error = true)
		case .Duplicate_In_Action, .Duplicate_In_Konbu:
			disp_buf: [64]u8
			disp, _ := settings.format_chord_display(chord, disp_buf[:])
			msg := fmt.aprintf(TEXT_KEYS_DUP_KONBU_FMT, disp, key_action_label_ja(conflict_act), allocator = app.allocator)
			set_keys_msg(app, msg, is_error = true)
			delete(msg, app.allocator)
		case .Unreadable, .None:
			set_keys_msg(app, TEXT_KEYS_ERR_UNSUPPORTED, is_error = true)
		}
		app.keys_recording = false
		app.keys_recording_add = false
		app.dirty = true
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
		return true
	}

	want := app.cfg
	nb := &want.keys[act]
	if app.keys_recording_add {
		if int(nb.count) >= settings.MAX_CHORDS_PER_ACTION {
			set_keys_msg(app, TEXT_KEYS_ERR_FULL, is_error = true)
			app.keys_recording = false
			app.keys_recording_add = false
			app.dirty = true
			_ = app_rebuild_scene(app)
			if app.win != nil {
				window.request_display(app.win)
			}
			return true
		}
		nb.chords[int(nb.count)] = chord
		nb.count += 1
	} else if app.keys_recording_slot >= 0 && app.keys_recording_slot < int(nb.count) {
		nb.chords[app.keys_recording_slot] = chord
	}
	app.keys_recording = false
	app.keys_recording_add = false

	save_settings(app, want, {.Keys})
	if app.save_error == .None {
		if sys_id, has_sys := settings.find_system_hotkey_conflict(app.system_hotkeys[:app.system_hotkey_count], chord); has_sys {
			disp_buf: [64]u8
			disp, _ := settings.format_chord_display(chord, disp_buf[:])
			msg := fmt.aprintf(TEXT_KEYS_SYS_CONFLICT_SAVED_FMT, disp, system_conflict_label_ja(sys_id), allocator = app.allocator)
			set_keys_msg(app, msg, is_error = false)
			delete(msg, app.allocator)
		} else {
			set_keys_msg(app, TEXT_STATUS_SAVED, is_error = false)
		}
	} else {
		set_keys_msg(app, TEXT_STATUS_SAVE_FAILED, is_error = true)
	}
	app.dirty = true
	_ = app_rebuild_scene(app)
	if app.win != nil {
		window.request_display(app.win)
	}
	return true
}

keys_add_control_id :: proc "contextless" (act: settings.Key_Action) -> ui.ID {
	return ui.ID(u64(ID_KEYS_ADD_BASE) + u64(act))
}

keys_change_control_id :: proc "contextless" (act: settings.Key_Action, slot: int) -> ui.ID {
	return ui.ID(u64(ID_KEYS_CHANGE_BASE) + u64(act) * u64(settings.MAX_CHORDS_PER_ACTION) + u64(slot))
}

keys_remove_control_id :: proc "contextless" (act: settings.Key_Action, slot: int) -> ui.ID {
	return ui.ID(u64(ID_KEYS_REMOVE_BASE) + u64(act) * u64(settings.MAX_CHORDS_PER_ACTION) + u64(slot))
}

@(private)
is_keys_add_id :: proc "contextless" (id: ui.ID) -> (settings.Key_Action, bool) {
	raw := u64(id)
	base := u64(ID_KEYS_ADD_BASE)
	if raw >= base && raw < base + u64(settings.KEY_ACTION_COUNT) {
		return settings.Key_Action(raw - base), true
	}
	return .Next_Candidate, false
}

@(private)
is_keys_change_id :: proc "contextless" (id: ui.ID) -> (act: settings.Key_Action, slot: int, ok: bool) {
	raw := u64(id)
	base := u64(ID_KEYS_CHANGE_BASE)
	span := u64(settings.KEY_ACTION_COUNT * settings.MAX_CHORDS_PER_ACTION)
	if raw >= base && raw < base + span {
		off := int(raw - base)
		return settings.Key_Action(off / settings.MAX_CHORDS_PER_ACTION), off % settings.MAX_CHORDS_PER_ACTION, true
	}
	return .Next_Candidate, 0, false
}

@(private)
is_keys_remove_id :: proc "contextless" (id: ui.ID) -> (act: settings.Key_Action, slot: int, ok: bool) {
	raw := u64(id)
	base := u64(ID_KEYS_REMOVE_BASE)
	span := u64(settings.KEY_ACTION_COUNT * settings.MAX_CHORDS_PER_ACTION)
	if raw >= base && raw < base + span {
		off := int(raw - base)
		return settings.Key_Action(off / settings.MAX_CHORDS_PER_ACTION), off % settings.MAX_CHORDS_PER_ACTION, true
	}
	return .Next_Candidate, 0, false
}

@(private)
build_keys_page :: proc(app: ^App, w, h: f32, scroll: f32) -> f64 {
	y := f32(TOP_BAR_HEIGHT) + 16
	pad := f32(20)
	right_gutter := f32(24)
	card_w := max(w - pad - right_gutter, 64)
	scroll_f := f64(scroll)
	h_f := f64(h)

	if app.load_status == .Broken {
		text_h := push_wrapped_content_text(app, TEXT_SETTINGS_BROKEN_BANNER, 11.5, COLOR_WARN_TEXT, f64(pad) + 12, f64(y) + 8, f64(card_w) - 24, 18.0, scroll_f, h_f)
		bh := max(text_h + 14, 34)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, COLOR_WARN_BG, scroll, h)
		y += bh + 10
	} else if app.invalid_keys {
		text_h := push_wrapped_content_text(app, TEXT_SETTINGS_BAD_KEYS_BANNER, 11.5, COLOR_WARN_TEXT, f64(pad) + 12, f64(y) + 8, f64(card_w) - 24, 18.0, scroll_f, h_f)
		bh := max(text_h + 14, 34)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, COLOR_WARN_BG, scroll, h)
		y += bh + 10
	}

	// Active recording prompt banner
	if app.keys_recording {
		prompt := fmt.aprintf(TEXT_KEYS_RECORD_PROMPT_FMT, key_action_label_ja(app.keys_recording_action), allocator = app.allocator)
		cancel_w := min(f32(96), card_w - 24)
		text_w := max(f64(card_w) - f64(cancel_w) - 36, 48)
		th := push_wrapped_content_text(app, prompt, 12.0, COLOR_ACCENT, f64(pad) + 12, f64(y) + 10, text_w, 19.0, scroll_f, h_f)
		delete(prompt, app.allocator)
		bh := max(th + 18, f32(44))
		add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, bh + 2}, COLOR_ACCENT, scroll, h)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, COLOR_CARD, scroll, h)
		draw_content_button(app, ID_KEYS_RECORD_CANCEL, ui.Rect{pad + card_w - cancel_w - 10, y + 7, cancel_w, 28}, TEXT_KEYS_CANCEL_REC_BTN, false, scroll, h)
		y += bh + 10
	}

	// Status / conflict / error message banner
	if len(app.keys_msg) > 0 {
		tint := COLOR_ERR_TEXT if app.keys_msg_is_error else COLOR_OK_TEXT
		bg := COLOR_WARN_BG if app.keys_msg_is_error else COLOR_OK_BG
		if !app.keys_msg_is_error && strings.contains(app.keys_msg, "競合") {
			tint = COLOR_WARN_TEXT
			bg = COLOR_WARN_BG
		}
		th := push_wrapped_content_text(app, app.keys_msg, 11.5, tint, f64(pad) + 12, f64(y) + 8, f64(card_w) - 24, 18.0, scroll_f, h_f)
		bh := max(th + 14, 34)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, bg, scroll, h)
		y += bh + 10
	}

	// Header card: Reset to defaults + plain notes about basic keys, other apps, and settings.json
	{
		cy := y + 12
		reset_w := min(f32(132), card_w - 32)
		reset_rect := ui.Rect{pad + 16, cy, reset_w, 30}
		cy += 38
		cy += push_wrapped_content_text(app, TEXT_KEYS_NOTE_BASIC, 11.0, COLOR_MUTED, f64(pad) + 16, f64(cy), f64(card_w) - 32, 17.0, scroll_f, h_f) + 4
		cy += push_wrapped_content_text(app, TEXT_KEYS_NOTE_OTHER_APPS, 11.0, COLOR_MUTED, f64(pad) + 16, f64(cy), f64(card_w) - 32, 17.0, scroll_f, h_f) + 10
		hdr_h := cy - y
		add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, hdr_h + 2}, COLOR_BORDER, scroll, h)
		add_content_decoration(app, ui.Rect{pad, y, card_w, hdr_h}, COLOR_CARD, scroll, h)
		draw_content_button(app, ID_KEYS_RESET, reset_rect, TEXT_KEYS_RESET_BTN, false, scroll, h)
		y += hdr_h + 12
	}

	// 12 action cards
	narrow := card_w < 380
	for act in settings.Key_Action {
		b := app.cfg.keys[act]
		n := int(b.count)
		desc := key_action_desc_ja(act)

		// Pass 1: emit labels & compute exact card height so background fills draw before buttons.
		cy := y + 12
		add_w := f32(56)
		add_rect := ui.Rect{pad + card_w - add_w - 14, cy - 2, add_w, 26}
		title_w := max(f64(card_w) - f64(add_w) - 38, 48)
		push_content_label(app, key_action_label_ja(act), 13.5, COLOR_TEXT, f64(pad) + 14, f64(cy), title_w, 20, scroll_f, h_f)
		cy += 24
		if len(desc) > 0 {
			cy += push_wrapped_content_text(app, desc, 11.0, COLOR_MUTED, f64(pad) + 14, f64(cy), f64(card_w) - 28, 16.0, scroll_f, h_f) + 4
		}

		Row_Layout :: struct {
			change_r: ui.Rect,
			remove_r: ui.Rect,
			has_sys:  bool,
			sys_bg:   ui.Rect,
		}
		rows: [settings.MAX_CHORDS_PER_ACTION]Row_Layout
		if n == 0 {
			push_content_label(app, TEXT_KEYS_UNBOUND, 11.5, COLOR_MUTED, f64(pad) + 14, f64(cy) + 4, f64(card_w) - 28, 18, scroll_f, h_f)
			cy += 28
		} else {
			btn_w := f32(54)
			for slot in 0 ..< n {
				chord := b.chords[slot]
				disp_buf: [64]u8
				disp, _ := settings.format_chord_display(chord, disp_buf[:])
				sys_id, has_sys := settings.find_system_hotkey_conflict(app.system_hotkeys[:app.system_hotkey_count], chord)
				is_rec_slot := app.keys_recording && !app.keys_recording_add && app.keys_recording_action == act && app.keys_recording_slot == slot

				if narrow {
					push_content_label(app, disp, 12.5, COLOR_ACCENT if is_rec_slot else COLOR_TEXT, f64(pad) + 14, f64(cy) + 4, f64(card_w) - 28, 20, scroll_f, h_f)
					cy += 24
					rows[slot].change_r = ui.Rect{pad + 14, cy, btn_w, 26}
					rows[slot].remove_r = ui.Rect{pad + 20 + btn_w, cy, btn_w, 26}
					cy += 32
				} else {
					rows[slot].remove_r = ui.Rect{pad + card_w - btn_w - 14, cy, btn_w, 26}
					rows[slot].change_r = ui.Rect{pad + card_w - btn_w * 2 - 20, cy, btn_w, 26}
					lbl_w := max(f64(card_w) - f64(btn_w) * 2 - 44, 48)
					push_content_label(app, disp, 12.5, COLOR_ACCENT if is_rec_slot else COLOR_TEXT, f64(pad) + 14, f64(cy) + 4, lbl_w, 20, scroll_f, h_f)
					cy += 32
				}
				if has_sys {
					warn_txt := system_conflict_label_ja(sys_id)
					wh := push_wrapped_content_text(app, warn_txt, 11.0, COLOR_WARN_TEXT, f64(pad) + 20, f64(cy) + 3, f64(card_w) - 40, 16.0, scroll_f, h_f)
					rows[slot].has_sys = true
					rows[slot].sys_bg = ui.Rect{pad + 14, cy, card_w - 28, max(wh + 6, 22)}
					cy += rows[slot].sys_bg.height + 6
				}
			}
		}
		card_h := (cy - y) + 6

		// Pass 2: draw card border/background first, then warning badges and action buttons on top.
		is_rec_card := app.keys_recording && app.keys_recording_action == act
		add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, card_h + 2}, COLOR_ACCENT if is_rec_card else COLOR_BORDER, scroll, h)
		add_content_decoration(app, ui.Rect{pad, y, card_w, card_h}, COLOR_CARD, scroll, h)
		draw_content_button(app, keys_add_control_id(act), add_rect, TEXT_KEYS_ADD_BTN, false, scroll, h, disabled = n >= settings.MAX_CHORDS_PER_ACTION)
		for slot in 0 ..< n {
			is_rec_slot := app.keys_recording && !app.keys_recording_add && app.keys_recording_action == act && app.keys_recording_slot == slot
			if rows[slot].has_sys {
				add_content_decoration(app, rows[slot].sys_bg, COLOR_WARN_BG, scroll, h)
			}
			draw_content_button(app, keys_change_control_id(act, slot), rows[slot].change_r, TEXT_KEYS_CHANGE_BTN, is_rec_slot, scroll, h)
			draw_content_button(app, keys_remove_control_id(act, slot), rows[slot].remove_r, TEXT_KEYS_REMOVE_BTN, false, scroll, h)
		}

		y += card_h + 10
	}

	return f64(y + 12) - TOP_BAR_HEIGHT
}

package konbu_ui

// Layout of the セットアップ page: Konbu itself, the two input sources and the model, each with
// its present state and a button only where something is left to do.

import "core:fmt"

import ui "gekko:ui"

import "konbu:settings"
import "konbu:setup"

// Draws one card's content from `y` on and returns its bottom. With `view_h` 0 everything is
// clipped away, so the same procedure also measures.
@(private = "file")
Setup_Section :: #type proc(app: ^App, x, y, w, scroll, view_h: f32) -> f32

@(private = "file")
setup_card :: proc(app: ^App, x, y, w, scroll, view_h: f32, section: Setup_Section) -> f32 {
	bottom := section(app, x, y, w, scroll, 0)
	add_content_decoration(app, ui.Rect{x - 1, y - 1, w + 2, bottom - y + 2}, COLOR_BORDER, scroll, view_h)
	add_content_decoration(app, ui.Rect{x, y, w, bottom - y}, COLOR_CARD, scroll, view_h)
	_ = section(app, x, y, w, scroll, view_h)
	return bottom + 12
}

@(private = "file")
Row_Button :: struct {
	id:       ui.ID, // NO_ID: nothing left to do
	label:    string,
	disabled: bool,
}

// While an action is under way every action button is off, but only the pressed one says so.
@(private = "file")
action_button :: proc(app: ^App, id: ui.ID, label: string, action: Setup_Action) -> Row_Button {
	busy := setup_busy_action(app)
	return {id, TEXT_BTN_BUSY if busy == action else label, busy != .None}
}

@(private = "file")
SETUP_BTN_W :: f32(116)

// Name, state below it, and the button at the right.
@(private = "file")
setup_row :: proc(
	app: ^App, name: string, name_pt: f64, state: string, tint: ui.Color, btn: Row_Button,
	x, y, w, scroll, view_h: f32,
) -> f32 {
	has_btn := btn.id != ui.NO_ID
	text_w := f64(w) - 32 - (f64(SETUP_BTN_W) + 12 if has_btn else 0)
	cy := y
	cy += push_wrapped_content_text(app, name, name_pt, COLOR_TEXT, f64(x) + 16, f64(cy), text_w, 21, f64(scroll), f64(view_h))
	cy += push_wrapped_content_text(app, state, 12.0, tint, f64(x) + 16, f64(cy), text_w, 19, f64(scroll), f64(view_h))
	if has_btn {
		draw_content_button(app, btn.id, ui.Rect{x + w - SETUP_BTN_W - 16, y + 4, SETUP_BTN_W, 30}, btn.label, true, scroll, view_h, disabled = btn.disabled)
		cy = max(cy, y + 36)
	}
	return cy
}

@(private = "file")
setup_note :: proc(app: ^App, text: string, tint: ui.Color, x, y, w, scroll, view_h: f32) -> f32 {
	if len(text) == 0 {
		return y
	}
	return y + 2 + push_wrapped_content_text(app, text, 11.5, tint, f64(x) + 16, f64(y) + 2, f64(w) - 32, 18, f64(scroll), f64(view_h))
}

@(private = "file")
setup_message :: proc(app: ^App, row: Setup_Row, x, y, w, scroll, view_h: f32) -> f32 {
	return setup_note(app, app.setup.message[row], COLOR_ERR_TEXT if app.setup.message_error[row] else COLOR_WARN_TEXT, x, y, w, scroll, view_h)
}

@(private = "file")
section_app :: proc(app: ^App, x, y, w, scroll, view_h: f32) -> f32 {
	st := &app.setup
	state := TEXT_SETUP_READING
	tint := COLOR_MUTED
	btn: Row_Button
	if !st.available {
		state = TEXT_SETUP_UNKNOWN
	} else if st.have_state {
		switch setup.decide_app_launch(st.runner.shared.identity.bundle_path, st.state.running) {
		case .No_Bundle:
			state, tint = TEXT_SETUP_APP_NO_BUNDLE, COLOR_ERR_TEXT
		case .Already_Running:
			state, tint = TEXT_SETUP_APP_RUNNING, COLOR_OK_TEXT
		case .Start_With_Open:
			state, tint = TEXT_SETUP_APP_STOPPED, COLOR_WARN_TEXT
			btn = action_button(app, ID_SETUP_START_APP, TEXT_SETUP_START_BTN, .Start_App)
		}
	}
	cy := setup_row(app, TEXT_SETUP_APP_TITLE, 14.0, state, tint, btn, x, y + 12, w, scroll, view_h)
	if btn.id != ui.NO_ID {
		cy = setup_note(app, TEXT_SETUP_APP_NOTE, COLOR_MUTED, x, cy, w, scroll, view_h)
	}
	cy = setup_message(app, .App, x, cy, w, scroll, view_h)
	if len(st.state.shadow_path) > 0 {
		text := fmt.aprintf(TEXT_SETUP_SHADOW_FMT, st.state.shadow_path, allocator = app.allocator)
		cy = setup_note(app, text, COLOR_WARN_TEXT, x, cy, w, scroll, view_h)
		delete(text, app.allocator)
	}
	return cy + 12
}

@(private = "file")
section_sources :: proc(app: ^App, x, y, w, scroll, view_h: f32) -> f32 {
	st := &app.setup
	cy := y + 12
	cy += push_wrapped_content_text(app, TEXT_SETUP_SOURCES_TITLE, 14.0, COLOR_TEXT, f64(x) + 16, f64(cy), f64(w) - 32, 21, f64(scroll), f64(view_h))
	cy = setup_note(app, TEXT_SETUP_SOURCES_SUB, COLOR_MUTED, x, cy, w, scroll, view_h) + 8

	for kind in setup.Source_Kind {
		romaji := kind == .Romaji
		state := TEXT_SETUP_READING
		tint := COLOR_MUTED
		btn: Row_Button
		if !st.available {
			state = TEXT_SETUP_UNKNOWN
		} else if st.have_state {
			switch st.state.sources[kind] {
			case .Not_Listed: state, tint = TEXT_SETUP_SOURCE_NOT_LISTED, COLOR_WARN_TEXT
			case .Disabled:   state, tint = TEXT_SETUP_SOURCE_DISABLED, COLOR_WARN_TEXT
			case .Enabled:    state, tint = TEXT_SETUP_SOURCE_ENABLED, COLOR_OK_TEXT
			case .Unknown:    state, tint = TEXT_SETUP_UNKNOWN, COLOR_ERR_TEXT
			}
			// Without a bundle there is nothing that macOS could register.
			if st.state.has_bundle && st.state.sources[kind] != .Enabled {
				btn = action_button(app, ID_SETUP_ADD_ROMAJI if romaji else ID_SETUP_ADD_KANA, TEXT_SETUP_ADD_BTN, .Add_Romaji if romaji else .Add_Kana)
			}
		}
		cy = setup_row(app, TEXT_SETUP_ROMAJI if romaji else TEXT_SETUP_KANA, 13.0, state, tint, btn, x, cy, w, scroll, view_h)
		if st.have_state && st.state.sources[kind] == .Unknown {
			cy = setup_note(app, TEXT_SETUP_SOURCE_UNKNOWN_NEXT, COLOR_ERR_TEXT, x, cy, w, scroll, view_h)
		}
		cy = setup_message(app, .Romaji if romaji else .Kana, x, cy, w, scroll, view_h) + 10
	}

	add_content_decoration(app, ui.Rect{x + 16, cy, w - 32, 1}, COLOR_BORDER, scroll, view_h)
	cy += 8
	for text in ([?]string{TEXT_SETUP_MENU_NOTE, TEXT_SETUP_MENU_STEP_1, TEXT_SETUP_MENU_STEP_2, TEXT_SETUP_MENU_STEP_3}) {
		cy = setup_note(app, text, COLOR_MUTED, x, cy, w, scroll, view_h)
	}
	cy += 10
	open_btn := action_button(app, ID_SETUP_OPEN_SETTINGS, TEXT_SETUP_OPEN_BTN, .Open_Settings)
	draw_content_button(app, open_btn.id, ui.Rect{x + 16, cy, 176, 30}, open_btn.label, false, scroll, view_h, disabled = open_btn.disabled || !st.available)
	cy += 34
	cy = setup_message(app, .System_Settings, x, cy, w, scroll, view_h)
	return cy + 12
}

@(private = "file")
section_model :: proc(app: ^App, x, y, w, scroll, view_h: f32) -> f32 {
	if app.cfg.model == .None {
		cy := setup_row(app, TEXT_SETUP_MODEL_NONE, 14.0, TEXT_SETUP_MODEL_NONE_STATE, COLOR_OK_TEXT, {}, x, y + 12, w, scroll, view_h)
		return cy + 12
	}
	name := settings.model_name(app.cfg.model)
	title := fmt.aprintf(TEXT_SETUP_MODEL_FMT, name, allocator = app.allocator)
	defer delete(title, app.allocator)

	idx := find_model_index_by_name(app, name)
	if idx < 0 {
		cy := setup_row(app, title, 14.0, TEXT_SETUP_MODEL_UNKNOWN, COLOR_ERR_TEXT, {}, x, y + 12, w, scroll, view_h)
		return cy + 12
	}

	snap := &app.dl_snap
	state := TEXT_BADGE_MISSING
	tint := COLOR_WARN_TEXT
	btn: Row_Button
	switch app.models[idx].install_state {
	case .Installed: state, tint = TEXT_BADGE_INSTALLED, COLOR_OK_TEXT
	case .Invalid:   state = TEXT_BADGE_INVALID
	case .Missing:
	}
	this_runs := snap.active && snap.model_index == idx
	if !app.models[idx].installed && !this_runs {
		// The button of the モデル page: same control, same download, same progress.
		btn = {ui.ID(u64(ID_MODEL_ACTION_BASE) + u64(idx)), TEXT_BTN_DOWNLOAD, snap.active}
	}
	cy := setup_row(app, title, 14.0, state, tint, btn, x, y + 12, w, scroll, view_h)
	if !app.models[idx].installed {
		cy = setup_note(app, TEXT_SETUP_MODEL_NOTE, COLOR_MUTED, x, cy, w, scroll, view_h)
	}
	if snap.active && !this_runs {
		cy = setup_note(app, TEXT_SETUP_MODEL_OTHER, COLOR_WARN_TEXT, x, cy, w, scroll, view_h)
	}
	if this_runs {
		cy += 8
		draw_content_button(app, ui.ID(u64(ID_MODEL_CANCEL_BASE) + u64(idx)), ui.Rect{x + 16, cy, SETUP_BTN_W, 30}, TEXT_CANCEL_BTN, false, scroll, view_h, danger = true)
		cy += 36
	}
	failed := snap.stage == .Failed && snap.model_index == idx
	if failed && app.models[idx].installed {
		// Downloading again on the モデル page failed, but the model is there: nothing left to do here.
		return cy + 12
	}
	cy = draw_download_progress(app, idx, x, cy + 4, w, scroll, view_h)
	if failed {
		cy = setup_note(app, setup_download_next_step_ja(snapshot_error(snap)), COLOR_ERR_TEXT, x, cy, w, scroll, view_h)
	}
	return cy + 12
}

@(private)
build_setup_page :: proc(app: ^App, w, h: f32, scroll: f32) -> f64 {
	pad := f32(20)
	card_w := max(w - pad - 24, 64)
	y := f32(TOP_BAR_HEIGHT) + 16
	y = setup_card(app, pad, y, card_w, scroll, h, section_app)
	y = setup_card(app, pad, y, card_w, scroll, h, section_sources)
	y = setup_card(app, pad, y, card_w, scroll, h, section_model)
	return f64(y) - TOP_BAR_HEIGHT
}

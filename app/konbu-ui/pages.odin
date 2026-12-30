package konbu_ui

// Settings and Models page layouts with viewport clipping, line wrapping, and scrollbar
// drawing for `konbu-ui`.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

import paint "gekko:scene_paint"
import tf "gekko:text_field"
import ui "gekko:ui"

import "konbu:correct"
import model_fetch "konbu:model/fetch"
import "konbu:settings"

// Color palette (light macOS-inspired neutral surfaces, straight RGBA).
@(private) COLOR_BG        :: ui.Color{0.96, 0.96, 0.97, 1.0}
@(private) COLOR_BAR       :: ui.Color{0.91, 0.92, 0.94, 1.0}
@(private) COLOR_CARD      :: ui.Color{1.00, 1.00, 1.00, 1.0}
@(private) COLOR_BORDER    :: ui.Color{0.82, 0.84, 0.88, 1.0}
@(private) COLOR_ACCENT    :: ui.Color{0.15, 0.45, 0.88, 1.0}
@(private) COLOR_BTN       :: ui.Color{0.93, 0.94, 0.96, 1.0}
@(private) COLOR_BTN_HOVER :: ui.Color{0.87, 0.89, 0.93, 1.0}
@(private) COLOR_DANGER    :: ui.Color{0.80, 0.22, 0.20, 1.0}
@(private) COLOR_OK_BG     :: ui.Color{0.88, 0.96, 0.90, 1.0}
@(private) COLOR_WARN_BG   :: ui.Color{0.99, 0.94, 0.82, 1.0}
@(private) COLOR_TEXT      :: ui.Color{0.11, 0.12, 0.15, 1.0}
@(private) COLOR_MUTED     :: ui.Color{0.40, 0.43, 0.48, 1.0}
@(private) COLOR_WHITE     :: ui.Color{1.00, 1.00, 1.00, 1.0}
@(private) COLOR_OK_TEXT   :: ui.Color{0.12, 0.48, 0.22, 1.0}
@(private) COLOR_WARN_TEXT :: ui.Color{0.55, 0.34, 0.04, 1.0}
@(private) COLOR_ERR_TEXT  :: ui.Color{0.72, 0.14, 0.14, 1.0}
@(private) COLOR_TRACK     :: ui.Color{0.88, 0.90, 0.93, 1.0}
@(private) COLOR_THUMB     :: ui.Color{0.62, 0.65, 0.70, 1.0}

@(private = "file")
is_hard_break :: proc "contextless" (r: rune) -> bool {
	return r == '\n' || r == '\r' || r == '\v' || r == '\f' || r == 0x0085 || r == 0x2028 || r == 0x2029
}

@(private = "file")
sanitize_label_text :: proc(s: string, allocator: runtime.Allocator) -> (string, bool) {
	b := strings.builder_make(0, len(s), allocator)
	defer strings.builder_destroy(&b)
	rem := s
	for len(rem) > 0 {
		r, w := utf8.decode_rune_in_string(rem)
		if r == utf8.RUNE_ERROR && w == 1 {
			strings.write_byte(&b, ' ')
			rem = rem[1:]
			continue
		}
		if is_hard_break(r) {
			strings.write_byte(&b, ' ')
		} else {
			strings.write_rune(&b, r)
		}
		rem = rem[w:]
	}
	out, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", false
	}
	return out, true
}

@(private)
push_label_clipped :: proc(app: ^App, text: string, size_pt: f64, tint: ui.Color, x, y, max_w, max_h, clip_top, clip_bottom: f64) {
	if len(app.labels) >= MAX_SCENE_LABELS || len(text) == 0 {
		return
	}
	top := max(y, clip_top)
	bot := min(y + max_h, clip_bottom)
	if bot - top < 1.0 {
		return
	}
	owned, ok := sanitize_label_text(text, app.allocator)
	if !ok {
		return
	}
	if _, err := append(&app.label_strings, owned); err != nil {
		delete(owned, app.allocator)
		return
	}
	lbl := paint.Label{
		text     = owned,
		family   = "",
		size_pt  = size_pt,
		tint     = tint,
		baseline = {x, y + size_pt * 0.85},
		clip     = ui.Rect{f32(x), f32(top), f32(max(max_w, 1.0)), f32(bot - top)},
	}
	_, _ = append(&app.labels, lbl)
}

@(private)
push_label :: proc(app: ^App, text: string, size_pt: f64, tint: ui.Color, x, y, max_w, max_h: f64) {
	push_label_clipped(app, text, size_pt, tint, x, y, max_w, max_h, 0.0, max(app.height, 1.0))
}

@(private)
push_content_label :: proc(app: ^App, text: string, size_pt: f64, tint: ui.Color, x, y_content, max_w, max_h, scroll, view_h: f64) {
	push_label_clipped(app, text, size_pt, tint, x, y_content - scroll, max_w, max_h, TOP_BAR_HEIGHT, view_h)
}

@(private = "file")
push_wrapped_content_text :: proc(
	app: ^App,
	text: string,
	size_pt: f64,
	tint: ui.Color,
	x, y_content, max_w, line_h, scroll, view_h: f64,
) -> f32 {
	if len(text) == 0 {
		return f32(line_h)
	}
	char_w := max(size_pt * 0.48, 5.0)
	max_units := max(int(max_w / char_w), 16)

	cur_y := y_content
	rem := text
	lines := 0
	for len(rem) > 0 {
		units := 0
		split_at := 0
		last_break := -1
		pos := 0
		for pos < len(rem) {
			r, rw := utf8.decode_rune_in_string(rem[pos:])
			if rw <= 0 {
				rw = 1
			}
			u := 1 if r < 0x80 else 2
			if units + u > max_units && pos > 0 {
				break
			}
			units += u
			pos += rw
			split_at = pos
			if r == ' ' || r == '/' || r == '-' || r == ',' {
				last_break = pos
			}
		}
		if split_at == 0 {
			_, rw := utf8.decode_rune_in_string(rem)
			split_at = max(rw, 1)
		} else if split_at < len(rem) && last_break > split_at / 2 {
			split_at = last_break
		}
		chunk := strings.trim_right(rem[:split_at], " ")
		if len(chunk) > 0 {
			push_content_label(app, chunk, size_pt, tint, x, cur_y, max_w, line_h, scroll, view_h)
		}
		rem = strings.trim_left(rem[split_at:], " ")
		cur_y += line_h
		lines += 1
	}
	return f32(max(lines, 1)) * f32(line_h)
}

@(private = "file")
format_bytes :: proc(n: u64, allocator: runtime.Allocator) -> string {
	if n >= 1_000_000 {
		mb := f64(n) / 1_000_000.0
		return fmt.aprintf("%.1f MB", mb, allocator = allocator)
	}
	if n >= 1_000 {
		kb := f64(n) / 1_000.0
		return fmt.aprintf("%.1f KB", kb, allocator = allocator)
	}
	return fmt.aprintf("%d B", n, allocator = allocator)
}

@(private = "file")
clip_rect_y :: proc "contextless" (r: ui.Rect, min_y, max_y: f32) -> (ui.Rect, bool) {
	top := max(r.top, min_y)
	bot := min(r.top + r.height, max_y)
	if bot - top < 1.0 {
		return {}, false
	}
	return ui.Rect{r.left, top, r.width, bot - top}, true
}

@(private = "file")
add_content_decoration :: proc(app: ^App, r_content: ui.Rect, color: ui.Color, scroll, view_h: f32) {
	shifted := ui.Rect{r_content.left, r_content.top - scroll, r_content.width, r_content.height}
	if clipped, ok := clip_rect_y(shifted, f32(TOP_BAR_HEIGHT), view_h); ok {
		_ = ui.add_decoration(&app.scene, clipped, .Ordinary, color)
	}
}

@(private)
draw_bar_button :: proc(app: ^App, id: ui.ID, r: ui.Rect, label: string, active: bool) {
	bg := COLOR_ACCENT if active else (COLOR_BTN_HOVER if app.hover_id == id else COLOR_BTN)
	fg := COLOR_WHITE if active else COLOR_TEXT
	_ = ui.add_decoration(&app.scene, ui.Rect{r.left - 1, r.top - 1, r.width + 2, r.height + 2}, .Ordinary, COLOR_BORDER)
	_ = ui.add_target(&app.scene, id, r, .Ordinary, true, bg)
	record_control(app, id, r)
	pad_x := 10.0
	pad_y := max((f64(r.height) - 16.0) * 0.5, 2.0)
	push_label(app, label, 12.5, fg, f64(r.left) + pad_x, f64(r.top) + pad_y, f64(r.width) - pad_x * 2, f64(r.height) - 4)
}

@(private = "file")
draw_content_button :: proc(
	app: ^App,
	id: ui.ID,
	r_content: ui.Rect,
	label: string,
	active: bool,
	scroll, view_h: f32,
	danger := false,
	disabled := false,
) {
	bg := COLOR_BTN
	fg := COLOR_TEXT
	if disabled {
		bg = COLOR_BAR
		fg = COLOR_MUTED
	} else if danger {
		bg = COLOR_DANGER
		fg = COLOR_WHITE
	} else if active {
		bg = COLOR_ACCENT
		fg = COLOR_WHITE
	} else if app.hover_id == id {
		bg = COLOR_BTN_HOVER
	}

	border_r := ui.Rect{r_content.left - 1, r_content.top - 1 - scroll, r_content.width + 2, r_content.height + 2}
	if bclip, ok := clip_rect_y(border_r, f32(TOP_BAR_HEIGHT), view_h); ok {
		_ = ui.add_decoration(&app.scene, bclip, .Ordinary, COLOR_BORDER)
	}

	shifted := ui.Rect{r_content.left, r_content.top - scroll, r_content.width, r_content.height}
	clipped, visible := clip_rect_y(shifted, f32(TOP_BAR_HEIGHT), view_h)
	if !visible {
		return
	}
	if disabled || clipped.height < 4.0 {
		_ = ui.add_decoration(&app.scene, clipped, .Ordinary, bg)
	} else {
		_ = ui.add_target(&app.scene, id, clipped, .Ordinary, true, bg)
		record_control(app, id, clipped)
	}
	pad_x := 10.0
	pad_y := max((f64(r_content.height) - 16.0) * 0.5, 2.0)
	push_label_clipped(
		app, label, 12.5, fg,
		f64(shifted.left) + pad_x, f64(shifted.top) + pad_y,
		f64(shifted.width) - pad_x * 2, f64(shifted.height) - 4,
		f64(clipped.top), f64(clipped.top + clipped.height),
	)
}

@(private)
next_context_range_for_control :: proc "contextless" (cur: settings.Context_Range, id: ui.ID) -> settings.Context_Range {
	base := int(cur.chars) if cur.kind == .Chars else int(settings.DEFAULT_CONTEXT_RANGE)
	make_chars :: proc "contextless" (n: int) -> settings.Context_Range {
		cr, _ := settings.context_range_chars(clamp(n, int(settings.MIN_CONTEXT_RANGE), int(settings.MAX_CONTEXT_RANGE)))
		return cr
	}
	switch id {
	case ID_CTX_RANGE_20:    return make_chars(20)
	case ID_CTX_RANGE_40:    return make_chars(40)
	case ID_CTX_RANGE_80:    return make_chars(80)
	case ID_CTX_RANGE_200:   return make_chars(200)
	case ID_CTX_RANGE_LINE:  return settings.context_range_line()
	case ID_CTX_RANGE_DEC10: return make_chars(base - 10)
	case ID_CTX_RANGE_DEC1:  return make_chars(base - 1)
	case ID_CTX_RANGE_INC1:  return make_chars(base + 1)
	case ID_CTX_RANGE_INC10: return make_chars(base + 10)
	}
	return cur
}

@(private)
build_settings_page :: proc(app: ^App, w, h: f32, scroll: f32) -> f64 {
	y := f32(TOP_BAR_HEIGHT) + 16
	pad := f32(20)
	right_gutter := f32(24)
	card_w := max(w - pad - right_gutter, 64)
	scroll_f := f64(scroll)
	h_f := f64(h)

	if app.load_status == .Broken {
		banner_text := "Settings file is broken: showing defaults (file not overwritten until changed)."
		text_h := push_wrapped_content_text(app, banner_text, 11.5, COLOR_WARN_TEXT, f64(pad) + 12, f64(y) + 8, f64(card_w) - 24, 18.0, scroll_f, h_f)
		bh := max(text_h + 14, 34)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, COLOR_WARN_BG, scroll, h)
		y += bh + 10
	}
	if app.load_status != .Broken && app.legacy_model != .None {
		old_name := settings.legacy_model_name(app.legacy_model)
		banner_text := fmt.aprintf(
			"Previous model %s is retired: loaded as genmai-90M (file not overwritten until saved).",
			old_name,
			allocator = app.allocator,
		)
		text_h := push_wrapped_content_text(app, banner_text, 11.5, COLOR_WARN_TEXT, f64(pad) + 12, f64(y) + 8, f64(card_w) - 24, 18.0, scroll_f, h_f)
		delete(banner_text, app.allocator)
		bh := max(text_h + 14, 34)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, COLOR_WARN_BG, scroll, h)
		y += bh + 10
	}
	if app.load_status != .Broken && app.invalid_context_range {
		banner_text := "Invalid context_range in settings.json: using default 40 (file not overwritten until saved)."
		text_h := push_wrapped_content_text(app, banner_text, 11.5, COLOR_WARN_TEXT, f64(pad) + 12, f64(y) + 8, f64(card_w) - 24, 18.0, scroll_f, h_f)
		bh := max(text_h + 14, 34)
		add_content_decoration(app, ui.Rect{pad, y, card_w, bh}, COLOR_WARN_BG, scroll, h)
		y += bh + 10
	}

	// Row 1: Live conversion
	r1_text_w := max(f64(card_w) - 116, 48)
	r1_sub_h := push_wrapped_content_text(app, "Convert hiragana automatically while typing (default: On)", 11.5, COLOR_MUTED, f64(pad) + 16, f64(y) + 38, r1_text_w, 18.0, scroll_f, h_f)
	r1_h := max(38 + r1_sub_h + 12, f32(72))
	add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, r1_h + 2}, COLOR_BORDER, scroll, h)
	add_content_decoration(app, ui.Rect{pad, y, card_w, r1_h}, COLOR_CARD, scroll, h)
	push_content_label(app, "Live conversion", 14.0, COLOR_TEXT, f64(pad) + 16, f64(y) + 14, r1_text_w, 22, scroll_f, h_f)
	live_btn := ui.Rect{pad + card_w - 92, y + 20, 76, 32}
	draw_content_button(app, ID_TOGGLE_LIVE, live_btn, "On" if app.cfg.live else "Off", app.cfg.live, scroll, h)
	y += r1_h + 12

	// Row 2: Model
	stacked_models := card_w < 460
	r2_sub_h := push_wrapped_content_text(
		app,
		"genmai-90M (default); genmai-310M (more accurate, more memory); none",
		11.5, COLOR_MUTED, f64(pad) + 16, f64(y) + 34, f64(card_w) - 32, 18.0, scroll_f, h_f,
	)
	btn_y := y + 36 + r2_sub_h + 6
	r2_h := (btn_y - y) + f32(114 if stacked_models else 42)
	add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, r2_h + 2}, COLOR_BORDER, scroll, h)
	add_content_decoration(app, ui.Rect{pad, y, card_w, r2_h}, COLOR_CARD, scroll, h)
	push_content_label(app, "Model", 14.0, COLOR_TEXT, f64(pad) + 16, f64(y) + 12, f64(card_w) - 32, 22, scroll_f, h_f)
	if stacked_models {
		bw := card_w - 32
		draw_content_button(app, ID_MODEL_GENMAI_90M, ui.Rect{pad + 16, btn_y, bw, 30}, "genmai-90M", app.cfg.model == .Genmai_90M, scroll, h)
		draw_content_button(app, ID_MODEL_GENMAI_310M, ui.Rect{pad + 16, btn_y + 36, bw, 30}, "genmai-310M", app.cfg.model == .Genmai_310M, scroll, h)
		draw_content_button(app, ID_MODEL_NONE, ui.Rect{pad + 16, btn_y + 72, bw, 30}, "none", app.cfg.model == .None, scroll, h)
	} else {
		bw := (card_w - 48) / 3
		draw_content_button(app, ID_MODEL_GENMAI_90M, ui.Rect{pad + 16, btn_y, bw, 30}, "genmai-90M", app.cfg.model == .Genmai_90M, scroll, h)
		draw_content_button(app, ID_MODEL_GENMAI_310M, ui.Rect{pad + 24 + bw, btn_y, bw, 30}, "genmai-310M", app.cfg.model == .Genmai_310M, scroll, h)
		draw_content_button(app, ID_MODEL_NONE, ui.Rect{pad + 32 + bw * 2, btn_y, bw, 30}, "none", app.cfg.model == .None, scroll, h)
	}
	y += r2_h + 12

	// Row 3: Context
	r3_text_w := max(f64(card_w) - 116, 48)
	r3_sub_h := push_wrapped_content_text(app, "Use surrounding text before and after the cursor", 11.5, COLOR_MUTED, f64(pad) + 16, f64(y) + 38, r3_text_w, 18.0, scroll_f, h_f)
	r3_h := max(38 + r3_sub_h + 12, f32(72))
	add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, r3_h + 2}, COLOR_BORDER, scroll, h)
	add_content_decoration(app, ui.Rect{pad, y, card_w, r3_h}, COLOR_CARD, scroll, h)
	push_content_label(app, "Context", 14.0, COLOR_TEXT, f64(pad) + 16, f64(y) + 14, r3_text_w, 22, scroll_f, h_f)
	ctx_btn := ui.Rect{pad + card_w - 92, y + 20, 76, 32}
	draw_content_button(app, ID_TOGGLE_CONTEXT, ctx_btn, "On" if app.cfg.use_context else "Off", app.cfg.use_context, scroll, h)
	y += r3_h + 12

	// Row 3b: Context range (1..=200 chars per side or Whole line)
	cr := app.cfg.context_range
	is_line := cr.kind == .Line
	cr_val_buf: [48]u8
	cr_val_str := "Whole line" if is_line else fmt.bprintf(cr_val_buf[:], "%d chars/side", cr.chars)
	r3b_sub_h := push_wrapped_content_text(
		app,
		"Characters per side (1-200, default 40) or Whole line. A number reads before the cursor in the paragraph and after to sentence end. Whole line reads to the line break on both sides, not where the window wraps.",
		11.0, COLOR_MUTED, f64(pad) + 16, f64(y) + 34, f64(card_w) - 32, 17.0, scroll_f, h_f,
	)
	narrow_cr := card_w < 460
	preset_y := y + 36 + r3b_sub_h + 6
	step_y := preset_y + (f32(72) if narrow_cr else f32(38))
	r3b_h := (step_y - y) + 42
	add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, r3b_h + 2}, COLOR_BORDER, scroll, h)
	add_content_decoration(app, ui.Rect{pad, y, card_w, r3b_h}, COLOR_CARD, scroll, h)
	push_content_label(app, "Context range", 14.0, COLOR_TEXT, f64(pad) + 16, f64(y) + 12, max(f64(card_w) - 160, 48), 22, scroll_f, h_f)
	push_content_label(app, cr_val_str, 12.0, COLOR_ACCENT if app.cfg.use_context else COLOR_MUTED, f64(pad + card_w) - 132, f64(y) + 14, 116, 20, scroll_f, h_f)
	if narrow_cr {
		nw := (card_w - 56) / 4
		draw_content_button(app, ID_CTX_RANGE_20, ui.Rect{pad + 16, preset_y, nw, 30}, "20", !is_line && cr.chars == 20, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_40, ui.Rect{pad + 24 + nw, preset_y, nw, 30}, "40", !is_line && cr.chars == 40, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_80, ui.Rect{pad + 32 + nw * 2, preset_y, nw, 30}, "80", !is_line && cr.chars == 80, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_200, ui.Rect{pad + 40 + nw * 3, preset_y, nw, 30}, "200", !is_line && cr.chars == 200, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_LINE, ui.Rect{pad + 16, preset_y + 36, card_w - 32, 30}, "Whole line", is_line, scroll, h)
	} else {
		line_w := f32(116)
		nw := (card_w - 64 - line_w) / 4
		draw_content_button(app, ID_CTX_RANGE_20, ui.Rect{pad + 16, preset_y, nw, 30}, "20", !is_line && cr.chars == 20, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_40, ui.Rect{pad + 24 + nw, preset_y, nw, 30}, "40", !is_line && cr.chars == 40, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_80, ui.Rect{pad + 32 + nw * 2, preset_y, nw, 30}, "80", !is_line && cr.chars == 80, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_200, ui.Rect{pad + 40 + nw * 3, preset_y, nw, 30}, "200", !is_line && cr.chars == 200, scroll, h)
		draw_content_button(app, ID_CTX_RANGE_LINE, ui.Rect{pad + 48 + nw * 4, preset_y, line_w, 30}, "Whole line", is_line, scroll, h)
	}
	step_bw := min(f32(54), max((card_w - 136) / 4, 34))
	draw_content_button(app, ID_CTX_RANGE_DEC10, ui.Rect{pad + 16, step_y, step_bw, 28}, "-10", false, scroll, h)
	draw_content_button(app, ID_CTX_RANGE_DEC1, ui.Rect{pad + 22 + step_bw, step_y, step_bw, 28}, "-1", false, scroll, h)
	mid_x := pad + 28 + step_bw * 2
	mid_w := max(card_w - 56 - step_bw * 4, 60)
	push_content_label(app, cr_val_str, 12.0, COLOR_TEXT, f64(mid_x) + 6, f64(step_y) + 6, f64(mid_w) - 12, 20, scroll_f, h_f)
	draw_content_button(app, ID_CTX_RANGE_INC1, ui.Rect{mid_x + mid_w + 6, step_y, step_bw, 28}, "+1", false, scroll, h)
	draw_content_button(app, ID_CTX_RANGE_INC10, ui.Rect{mid_x + mid_w + 12 + step_bw, step_y, step_bw, 28}, "+10", false, scroll, h)
	y += r3b_h + 12

	// Row 4: Punctuation
	r4_h := f32(86)
	add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, r4_h + 2}, COLOR_BORDER, scroll, h)
	add_content_decoration(app, ui.Rect{pad, y, card_w, r4_h}, COLOR_CARD, scroll, h)
	push_content_label(app, "Punctuation", 14.0, COLOR_TEXT, f64(pad) + 16, f64(y) + 12, f64(card_w) - 32, 22, scroll_f, h_f)
	pw := (card_w - 56) / 4
	draw_content_button(app, ID_PUNCT_KUTEN_TOUTEN, ui.Rect{pad + 16, y + 42, pw, 30}, "、。", app.cfg.punctuation == .Kuten_Touten, scroll, h)
	draw_content_button(app, ID_PUNCT_COMMA_PERIOD, ui.Rect{pad + 24 + pw, y + 42, pw, 30}, "，．", app.cfg.punctuation == .Comma_Period, scroll, h)
	draw_content_button(app, ID_PUNCT_KUTEN_PERIOD, ui.Rect{pad + 32 + pw * 2, y + 42, pw, 30}, "、．", app.cfg.punctuation == .Kuten_Period, scroll, h)
	draw_content_button(app, ID_PUNCT_COMMA_TOUTEN, ui.Rect{pad + 40 + pw * 3, y + 42, pw, 30}, "，。", app.cfg.punctuation == .Comma_Touten, scroll, h)
	y += r4_h + 12

	// Footer status
	if len(app.status_msg) > 0 {
		tint := COLOR_ERR_TEXT if app.save_error != .None else COLOR_MUTED
		sh := push_wrapped_content_text(app, app.status_msg, 11.5, tint, f64(pad) + 4, f64(y) + 2, f64(card_w) - 8, 20.0, scroll_f, h_f)
		y += sh + 8
	}

	return f64(y + 12) - TOP_BAR_HEIGHT
}

@(private = "file")
stage_label :: proc "contextless" (st: model_fetch.Stage) -> string {
	switch st {
	case .Idle:        return "Idle"
	case .Checking:    return "Checking"
	case .Downloading: return "Downloading"
	case .Verifying:   return "Verifying SHA-256"
	case .Converting:  return "Converting weights"
	case .Installing:  return "Installing"
	case .Done:        return "Done"
	case .Cancelled:   return "Cancelled"
	case .Failed:      return "Failed"
	}
	return "Idle"
}

@(private)
build_models_page :: proc(app: ^App, w, h: f32, scroll: f32) -> f64 {
	y := f32(TOP_BAR_HEIGHT) + 16
	pad := f32(20)
	right_gutter := f32(24)
	card_w := max(w - pad - right_gutter, 64)
	scroll_f := f64(scroll)
	h_f := f64(h)

	if app.manifest_error || app.model_count == 0 {
		push_content_label(app, "Could not load models manifest.", 13.0, COLOR_ERR_TEXT, f64(pad), f64(y) + 12, f64(card_w), 24, scroll_f, h_f)
		return 64.0
	}

	snap := &app.dl_snap
	for i in 0 ..< app.model_count {
		mv := &app.models[i]
		is_this_dl := snap.active && snap.model_index == i
		has_status := (snap.model_index == i && snap.stage != .Idle)
		cy := y + 12

		narrow_hdr := card_w < 360
		if narrow_hdr {
			push_content_label(app, mv.entry.name, 14.5, COLOR_TEXT, f64(pad) + 16, f64(cy), f64(card_w) - 32, 22, scroll_f, h_f)
			cy += 26
			switch mv.install_state {
			case .Installed:
				add_content_decoration(app, ui.Rect{pad + 16, cy, 84, 22}, COLOR_OK_BG, scroll, h)
				push_content_label(app, "Installed", 11.5, COLOR_OK_TEXT, f64(pad) + 28, f64(cy) + 3, 70, 18, scroll_f, h_f)
			case .Invalid:
				add_content_decoration(app, ui.Rect{pad + 16, cy, 94, 22}, COLOR_WARN_BG, scroll, h)
				push_content_label(app, "Invalid file", 11.5, COLOR_WARN_TEXT, f64(pad) + 24, f64(cy) + 3, 82, 18, scroll_f, h_f)
			case .Missing:
				push_content_label(app, "Not installed", 11.5, COLOR_MUTED, f64(pad) + 16, f64(cy) + 3, 96, 18, scroll_f, h_f)
			}
			cy += 28
		} else {
			push_content_label(app, mv.entry.name, 14.5, COLOR_TEXT, f64(pad) + 16, f64(cy), f64(card_w) - 140, 22, scroll_f, h_f)
			badge_x := pad + card_w - 114
			switch mv.install_state {
			case .Installed:
				add_content_decoration(app, ui.Rect{badge_x, cy, 98, 24}, COLOR_OK_BG, scroll, h)
				push_content_label(app, "Installed", 11.5, COLOR_OK_TEXT, f64(badge_x) + 14, f64(cy) + 4, 80, 18, scroll_f, h_f)
			case .Invalid:
				add_content_decoration(app, ui.Rect{badge_x, cy, 98, 24}, COLOR_WARN_BG, scroll, h)
				push_content_label(app, "Invalid file", 11.5, COLOR_WARN_TEXT, f64(badge_x) + 10, f64(cy) + 4, 84, 18, scroll_f, h_f)
			case .Missing:
				push_content_label(app, "Not installed", 11.5, COLOR_MUTED, f64(badge_x) + 4, f64(cy) + 4, 94, 18, scroll_f, h_f)
			}
			cy += 32
		}

		// Pre-download disclosure: Size (download + installed), Base model, Licence, Source, Repository placed BEFORE the action button.
		text_w := f64(card_w) - 32
		sz_fmt := format_bytes(mv.size, app.allocator)
		size_line: string
		if mv.entry.compiled_bytes > 0 {
			comp_fmt := format_bytes(mv.entry.compiled_bytes, app.allocator)
			size_line = fmt.aprintf("Size: %s download (%d files), %s installed", sz_fmt, len(mv.entry.files), comp_fmt, allocator = app.allocator)
			delete(comp_fmt, app.allocator)
		} else {
			size_line = fmt.aprintf("Size: %s (%d bytes, %d files)", sz_fmt, mv.size, len(mv.entry.files), allocator = app.allocator)
		}
		delete(sz_fmt, app.allocator)
		cy += push_wrapped_content_text(app, size_line, 11.5, COLOR_TEXT, f64(pad) + 16, f64(cy), text_w, 20.0, scroll_f, h_f) + 2
		delete(size_line, app.allocator)

		if len(mv.entry.base_model) > 0 {
			bm_line := fmt.aprintf("Base model: %s", mv.entry.base_model, allocator = app.allocator)
			cy += push_wrapped_content_text(app, bm_line, 11.5, COLOR_TEXT, f64(pad) + 16, f64(cy), text_w, 20.0, scroll_f, h_f) + 2
			delete(bm_line, app.allocator)
		}

		lic_line := fmt.aprintf("Licence: %s", mv.entry.licence, allocator = app.allocator)
		cy += push_wrapped_content_text(app, lic_line, 11.5, COLOR_TEXT, f64(pad) + 16, f64(cy), text_w, 20.0, scroll_f, h_f) + 2
		delete(lic_line, app.allocator)

		src_line := fmt.aprintf("Source: %s", mv.url, allocator = app.allocator)
		cy += push_wrapped_content_text(app, src_line, 11.0, COLOR_MUTED, f64(pad) + 16, f64(cy), text_w, 19.0, scroll_f, h_f) + 2
		delete(src_line, app.allocator)

		rev_line := fmt.aprintf("Repository: %s @ %s", mv.entry.repository, mv.entry.revision, allocator = app.allocator)
		cy += push_wrapped_content_text(app, rev_line, 11.0, COLOR_MUTED, f64(pad) + 16, f64(cy), text_w, 19.0, scroll_f, h_f) + 6
		delete(rev_line, app.allocator)

		btn_w := min(f32(116), card_w - 32)
		btn_rect := ui.Rect{pad + 16, cy, btn_w, 30}
		dl_id := ui.ID(u64(ID_MODEL_ACTION_BASE) + u64(i))
		cancel_id := ui.ID(u64(ID_MODEL_CANCEL_BASE) + u64(i))
		if is_this_dl {
			draw_content_button(app, cancel_id, btn_rect, "Cancel", false, scroll, h, danger = true)
		} else if snap.active {
			draw_content_button(app, dl_id, btn_rect, "Busy", false, scroll, h, disabled = true)
		} else {
			draw_content_button(app, dl_id, btn_rect, "Re-download" if mv.installed else "Download", true, scroll, h)
		}
		cy += 38

		if has_status {
			track := ui.Rect{pad + 16, cy, card_w - 32, 10}
			add_content_decoration(app, track, COLOR_TRACK, scroll, h)
			frac := clamp(snap.fraction, 0.0, 1.0)
			if frac > 0.0 {
				fill_color := COLOR_DANGER if snap.stage == .Failed else COLOR_ACCENT
				if snap.stage == .Done {
					fill_color = COLOR_OK_TEXT
				}
				fill_w := max(f32(f64(track.width) * frac), 2.0)
				add_content_decoration(app, ui.Rect{track.left, track.top, fill_w, track.height}, fill_color, scroll, h)
			}
			cy += 16

			msg: string
			msg_owned := false
			tint := COLOR_TEXT
			switch snap.stage {
			case .Idle:
				msg = ""
			case .Done:
				tint = COLOR_OK_TEXT
				msg = fmt.aprintf("Installed (%d bytes, %d tensors)", snap.stats.file_bytes, snap.stats.total_tensors, allocator = app.allocator)
				msg_owned = true
			case .Failed:
				tint = COLOR_ERR_TEXT
				err_txt := snapshot_error(snap)
				msg = fmt.aprintf("Error: %s", err_txt, allocator = app.allocator)
				msg_owned = true
			case .Cancelled:
				tint = COLOR_WARN_TEXT
				msg = "Cancelled"
			case .Checking, .Downloading, .Verifying, .Converting, .Installing:
				pct := int(clamp(snap.fraction, 0.0, 1.0) * 100.0 + 0.5)
				done_s := format_bytes(snap.bytes_done, app.allocator)
				tot_s := format_bytes(snap.bytes_total, app.allocator)
				fname := snapshot_file_name(snap)
				if len(fname) > 0 && snap.file_count > 0 {
					idx_1 := min(snap.file_index + 1, snap.file_count)
					msg = fmt.aprintf("%s %s (%d/%d) — %s / %s (%d%%)", stage_label(snap.stage), fname, idx_1, snap.file_count, done_s, tot_s, pct, allocator = app.allocator)
				} else {
					msg = fmt.aprintf("%s (%d%%)", stage_label(snap.stage), pct, allocator = app.allocator)
				}
				msg_owned = true
				delete(done_s, app.allocator)
				delete(tot_s, app.allocator)
			}
			cy += push_wrapped_content_text(app, msg, 11.5, tint, f64(pad) + 16, f64(cy), text_w, 19.0, scroll_f, h_f)
			if msg_owned {
				delete(msg, app.allocator)
			}
		}

		add_content_decoration(app, ui.Rect{pad, cy + 6, card_w, 1}, COLOR_BORDER, scroll, h)
		y = cy + 16
	}

	return f64(y + 8) - TOP_BAR_HEIGHT
}

@(private = "file")
gain_level_text :: proc "contextless" (lvl: correct.Gain_Level) -> string {
	switch lvl {
	case .High:   return "High"
	case .Medium: return "Medium"
	case .Low:    return "Low"
	}
	return "Low"
}

@(private)
build_check_page :: proc(app: ^App, w, h: f32, scroll: f32) -> f64 {
	y := f32(TOP_BAR_HEIGHT) + 16
	pad := f32(20)
	right_gutter := f32(24)
	card_w := max(w - pad - right_gutter, 64)
	scroll_f := f64(scroll)
	h_f := f64(h)

	st := &app.check
	is_checking := st.fix.phase == .Checking
	has_text := app.check_field_ready && len(tf.text(&app.check_field)) > 0
	has_pending_eligible := st.fix.phase == .Showing && st.fix.pending != 0
	has_applied := st.fix.phase == .Showing && st.fix.applied != 0

	// Action buttons (wrap cleanly into rows on narrow viewports).
	Action_Btn :: struct {
		id:       ui.ID,
		label:    string,
		w:        f32,
		active:   bool,
		danger:   bool,
		disabled: bool,
	}
	actions := [6]Action_Btn{
		{ID_CHECK_PASTE, "Paste", 74, false, false, is_checking},
		{ID_CHECK_CANCEL if is_checking else ID_CHECK_RUN, "Cancel" if is_checking else "Check", 84, !is_checking, is_checking, !is_checking && !has_text},
		{ID_CHECK_APPLY_ALL, "Apply All Eligible", 142, false, false, !has_pending_eligible},
		{ID_CHECK_REVERT, "Revert", 74, false, false, !has_applied},
		{ID_CHECK_COPY, "Copy Result", 112, false, false, !has_text},
		{ID_CHECK_CLEAR, "Clear", 68, false, false, !has_text && st.fix.phase == .Idle},
	}
	bx := pad
	by := y
	for act in actions {
		bw := min(act.w, card_w)
		if bx > pad && bx + bw > pad + card_w {
			bx = pad
			by += 36
		}
		draw_content_button(app, act.id, ui.Rect{bx, by, bw, 30}, act.label, act.active, scroll, h, danger = act.danger, disabled = act.disabled)
		bx += bw + 8
	}
	y = by + 40

	// Editable gekko:text_field area (design 10.5, 11.2).
	field_h := f32(124)
	field_content_rect := ui.Rect{pad, y, card_w, field_h}
	add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, field_h + 2}, COLOR_ACCENT if app.check_field_drag else COLOR_BORDER, scroll, h)
	shifted_field := ui.Rect{field_content_rect.left, field_content_rect.top - scroll, field_content_rect.width, field_content_rect.height}
	if fclip, fvis := clip_rect_y(shifted_field, f32(TOP_BAR_HEIGHT), h); fvis {
		_ = ui.add_target(&app.scene, ID_CHECK_FIELD, fclip, .Ordinary, true, COLOR_CARD)
		record_control(app, ID_CHECK_FIELD, fclip)
		app.check_field_rect = fclip

		inner_x := f64(shifted_field.left) + 10.0
		inner_y := f64(shifted_field.top) + 8.0
		inner_w := max(f64(shifted_field.width) - 20.0, 20.0)
		inner_h := max(f64(shifted_field.height) - 16.0, 20.0)
		clip_top := max(f64(fclip.top), TOP_BAR_HEIGHT)
		clip_bot := min(f64(fclip.top + fclip.height), h_f)

		if app.check_field_ready {
			spec := tf.Layout_Spec{
				box         = {inner_x, inner_y, inner_w, inner_h},
				size        = 13.0,
				line_height = 20.0,
			}
			_ = tf.layout(&app.check_field, spec)
			cur_text := tf.text(&app.check_field)

			// Selection highlight (when anchor != caret).
			anc, car := tf.selection(&app.check_field)
			if anc != car {
				lo := min(anc, car)
				hi := max(anc, car)
				// Draw selection spans through gekko text_field.span_rects.
				rects: [8]type_of(spec.box)
				nr := tf.span_rects(&app.check_field, lo, hi, rects[:])
				for k in 0 ..< nr {
					sr := ui.Rect{f32(rects[k].x), f32(rects[k].y), f32(rects[k].w), f32(rects[k].h)}
					if sclip, sv := clip_rect_y(sr, f32(clip_top), f32(clip_bot)); sv {
						_ = ui.add_decoration(&app.scene, sclip, .Ordinary, ui.Color{0.78, 0.88, 1.0, 1.0})
					}
				}
			}

			if len(cur_text) == 0 {
				push_label_clipped(app, "Paste or type Japanese text here, then click Check.", 12.5, COLOR_MUTED, inner_x, inner_y, inner_w, 20.0, clip_top, clip_bot)
			} else {
				for row in tf.rows(&app.check_field) {
					if row.hi > row.lo && row.hi <= len(cur_text) {
						push_label_clipped(app, cur_text[row.lo:row.hi], 13.0, COLOR_TEXT, row.x, row.top, inner_w, 20.0, clip_top, clip_bot)
					}
				}
			}

			if cr, cok := tf.caret_rect(&app.check_field); cok {
				caret_r := ui.Rect{f32(cr.x), f32(cr.y), max(f32(cr.w), 1.5), f32(cr.h)}
				if cclip, cv := clip_rect_y(caret_r, f32(clip_top), f32(clip_bot)); cv {
					_ = ui.add_decoration(&app.scene, cclip, .Ordinary, COLOR_ACCENT)
				}
			}
		}
	} else {
		app.check_field_rect = {}
	}
	y += field_h + 12

	// Status line
	if len(st.status_msg) > 0 {
		tint := COLOR_ERR_TEXT if st.status_is_error else COLOR_MUTED
		sh := push_wrapped_content_text(app, st.status_msg, 12.0, tint, f64(pad) + 2, f64(y), f64(card_w) - 4, 19.0, scroll_f, h_f)
		y += sh + 10
	}

	// Findings cards (offer (a) list, (b) eligible, (c) choose another candidate per place).
	for &cf, i in st.findings {
		applied := check_is_finding_applied(st, i)
		skipped := check_is_finding_skipped(st, i)
		focused := st.fix.phase == .Showing && int(st.fix.cursor) == i

		cy := y + 10
		text_w := f64(card_w) - 32
		chosen := finding_selected_surface(&cf)
		gl := gain_level_text(correct.gain_level(cf.finding.gain))
		nats := correct.gain_nats(cf.finding.gain)
		badge := "Applied" if applied else ("Skipped" if skipped else ("Auto-eligible" if cf.finding.eligible else "Suggestion"))

		hdr := fmt.aprintf("#%d  %s → %s  (%s, +%.2f nats, %s)", i + 1, cf.finding.original, chosen, gl, nats, badge, allocator = app.allocator)
		hdr_h := push_wrapped_content_text(app, hdr, 13.0, COLOR_OK_TEXT if applied else COLOR_TEXT, f64(pad) + 14, f64(cy), text_w, 20.0, scroll_f, h_f)
		delete(hdr, app.allocator)
		cy += hdr_h + 4

		if len(cf.finding.reading) > 0 {
			rd_line := fmt.aprintf("Reading: %s", cf.finding.reading, allocator = app.allocator)
			cy += push_wrapped_content_text(app, rd_line, 11.0, COLOR_MUTED, f64(pad) + 14, f64(cy), text_w, 17.0, scroll_f, h_f) + 6
			delete(rd_line, app.allocator)
		}

		// Precompute candidate pill and Apply button layout so the card's border
		// and background are emitted BEFORE its buttons (scene_paint renders fills
		// in submission order before labels).
		n_alts := min(len(cf.finding.alternatives), MAX_CHECK_ALTS_PER_FINDING)
		alt_rects: [MAX_CHECK_ALTS_PER_FINDING]ui.Rect
		ax := pad + 14
		ay := cy
		for k in 0 ..< n_alts {
			alt := cf.finding.alternatives[k]
			est_w := clamp(f32(len(alt.surface)) * 5.5 + 32.0, 64.0, max(card_w - 28.0, 64.0))
			if ax > pad + 14 && ax + est_w > pad + card_w - 14 {
				ax = pad + 14
				ay += 34
			}
			alt_rects[k] = ui.Rect{ax, ay, est_w, 28}
			ax += est_w + 8
		}
		if n_alts > 0 {
			cy = ay + 36
		}

		apply_rect := ui.Rect{pad + 14, cy, min(f32(96), card_w - 28), 28}
		cy += 36

		card_h := cy - y + 4
		border_c := COLOR_ACCENT if focused else COLOR_BORDER
		add_content_decoration(app, ui.Rect{pad - 1, y - 1, card_w + 2, card_h + 2}, border_c, scroll, h)
		add_content_decoration(app, ui.Rect{pad, y, card_w, card_h}, COLOR_CARD, scroll, h)

		// Candidate pills (choose another candidate for this place).
		for k in 0 ..< n_alts {
			alt := cf.finding.alternatives[k]
			alt_id := check_alt_control_id(i, k)
			draw_content_button(app, alt_id, alt_rects[k], alt.surface, cf.chosen_alt == k, scroll, h, disabled = applied || skipped)
		}

		// Per-finding Apply button (offer (a)/(c)).
		apply_id := check_apply_one_control_id(i)
		apply_lbl := "Applied" if applied else ("Skipped" if skipped else "Apply")
		draw_content_button(app, apply_id, apply_rect, apply_lbl, !applied && !skipped, scroll, h, disabled = applied || skipped || is_checking)

		y = cy + 12
	}

	return f64(y + 12) - TOP_BAR_HEIGHT
}

@(private)
draw_scrollbar :: proc(app: ^App, w, h: f32, content_h: f64) {
	view_h := max(f64(h) - TOP_BAR_HEIGHT, 1.0)
	if content_h <= view_h + 0.5 {
		app.scrollbar_rect = {}
		return
	}
	track := ui.Rect{w - 14, f32(TOP_BAR_HEIGHT) + 4, 10, max(h - f32(TOP_BAR_HEIGHT) - 8, 12)}
	app.scrollbar_rect = track
	_ = ui.add_target(&app.scene, ID_SCROLLBAR_TRACK, track, .Ordinary, true, COLOR_TRACK)
	record_control(app, ID_SCROLLBAR_TRACK, track)

	max_sc := content_h - view_h
	ratio := clamp(view_h / content_h, 0.1, 1.0)
	thumb_h := max(f32(f64(track.height) * ratio), 20.0)
	thumb_h = min(thumb_h, track.height)
	travel := max(track.height - thumb_h, 0.0)
	frac := clamp(app.scroll_y[app.page] / max(max_sc, 1.0), 0.0, 1.0)
	thumb_y := track.top + f32(f64(travel) * frac)
	_ = ui.add_decoration(&app.scene, ui.Rect{track.left + 1, thumb_y, track.width - 2, thumb_h}, .Ordinary, COLOR_THUMB)
}

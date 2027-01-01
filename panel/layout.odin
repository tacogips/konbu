// Portable candidate and findings panel layout, pagination, and multi-screen placement.
// Coordinates are logical points with top-left origin, y downwards.
package panel

import "core:math"
import "core:unicode/utf8"
import overlay "gekko:overlay"
import popup "gekko:popup"
import ui "gekko:ui"

MAX_VISIBLE_ROWS :: 9

ROW_HEIGHT :: 28.0
LIST_PAD_Y :: 4.0
FOOTER_HEIGHT :: 22.0
HINT_HEIGHT :: 20.0
BORDER_WIDTH :: 1.0
PAD_X :: 8.0
NUM_COL_WIDTH :: 22.0
NUM_GAP :: 6.0
ANNO_GAP :: 10.0
PAGE_MARK_WIDTH :: 64.0
MIN_PANEL_WIDTH :: 220.0
MAX_PANEL_WIDTH :: 440.0
MAX_WIDE_PANEL_WIDTH :: 960.0

NUM_FONT_PT :: 12.0
TEXT_FONT_PT :: 15.0
ANNO_FONT_PT :: 11.0
FOOTER_FONT_PT :: 11.0
HINT_FONT_PT :: 10.5

PLACEMENT_GAP :: 4.0
PLACEMENT_INSET :: 8.0

// High-contrast light palette with an unmistakable focused row fill and clear page mark.
COLOR_BG :: ui.Color{0.97, 0.97, 0.98, 1.0}
COLOR_BORDER :: ui.Color{0.72, 0.75, 0.80, 1.0}
COLOR_DIVIDER :: ui.Color{0.84, 0.86, 0.90, 1.0}
COLOR_FOCUS_BG :: ui.Color{0.14, 0.45, 0.88, 1.0}
COLOR_TEXT :: ui.Color{0.10, 0.11, 0.14, 1.0}
COLOR_FOCUS_TEXT :: ui.Color{1.00, 1.00, 1.00, 1.0}
COLOR_DISABLED_TEXT :: ui.Color{0.58, 0.60, 0.65, 1.0}
COLOR_NUM :: ui.Color{0.40, 0.43, 0.49, 1.0}
COLOR_FOCUS_NUM :: ui.Color{0.86, 0.94, 1.00, 1.0}
COLOR_ANNO :: ui.Color{0.38, 0.42, 0.48, 1.0}
COLOR_FOCUS_ANNO :: ui.Color{0.88, 0.95, 1.00, 1.0}
COLOR_FOOTER_BG :: ui.Color{0.92, 0.93, 0.96, 1.0}
COLOR_FOOTER_TEXT :: ui.Color{0.28, 0.31, 0.37, 1.0}
COLOR_HINT_TEXT :: ui.Color{0.34, 0.37, 0.43, 1.0}
COLOR_PREDICT_ROW_BG :: ui.Color{0.93, 0.94, 0.97, 1.0}
COLOR_PREDICT_ADDED_TEXT :: ui.Color{0.36, 0.38, 0.43, 1.0}
COLOR_PREDICT_DOT :: ui.Color{0.42, 0.45, 0.50, 0.95}

Move :: popup.Move
Rect :: overlay.Rect
Screen :: overlay.Screen

Row :: struct {
	text:           string,
	annotation:     string,
	disabled:       bool,
	predict_styled: bool, // render `text[predict_prefix:]` light grey with dotted underline
	predict_prefix: int,  // UTF-8 byte offset in `text` where predicted part begins (0 = whole word)
	show_whole:     bool, // allow panel to widen beyond MAX_PANEL_WIDTH (up to screen width) to show long phrases whole
}

Page_Info :: struct {
	page:          int, // 1-based page number, 0 when empty
	total_pages:   int, // total pages of MAX_VISIBLE_ROWS, 0 when empty
	first_visible: int, // index of first visible row in the viewport
	visible_count: int, // number of rows visible in the viewport (0..=MAX_VISIBLE_ROWS)
	total_rows:    int,
	cursor:        int,
}

Layout :: struct {
	width:          f64,
	height:         f64,
	list_box:       popup.Rect,
	footer_rect:    ui.Rect,
	page_mark_rect: ui.Rect,
	status_rect:    ui.Rect,
	hint_bg_rect:   ui.Rect,
	hint_rect:      ui.Rect,
	row_rects:      [MAX_VISIBLE_ROWS]ui.Rect,
	row_tops:       [MAX_VISIBLE_ROWS]f32,
	focus_rects:    [MAX_VISIBLE_ROWS]ui.Rect,
	num_rects:      [MAX_VISIBLE_ROWS]ui.Rect,
	text_rects:     [MAX_VISIBLE_ROWS]ui.Rect,
	anno_rects:     [MAX_VISIBLE_ROWS]ui.Rect,
	row_indices:    [MAX_VISIBLE_ROWS]int,
	visible_count:  int,
}

Place_Result :: struct {
	frame:  overlay.Rect,
	screen: overlay.Screen,
	side:   popup.Side,
	fit:    popup.Fit,
}

Error :: enum u8 {
	None,
	Nil_Panel,
	Already_Initialized,
	Not_Initialized,
	Invalid_Argument,
	Empty,
	Out_Of_Memory,
	Placement_Failed,
	Render_Failed,
	Overlay_Failed,
}

list_spec :: proc "contextless" () -> popup.List_Spec {
	return popup.List_Spec{
		row_height = ROW_HEIGHT,
		pad        = LIST_PAD_Y,
		wrap       = true,
	}
}

// Rough logical-point width estimate for panel sizing without touching CoreText.
// Full-width CJK / Hiragana / Katakana / Fullwidth runes count as ~1.0 em; narrow runes ~0.62 em.
estimate_text_width :: proc "contextless" (s: string, font_pt: f64) -> f64 {
	if len(s) == 0 || !(font_pt > 0) {
		return 0
	}
	em := 0.0
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if w <= 0 {
			break
		}
		i += w
		if is_wide_rune(r) {
			em += 1.02
		} else {
			em += 0.62
		}
	}
	return em * font_pt
}

@(private)
is_wide_rune :: proc "contextless" (r: rune) -> bool {
	if r < 0x1100 {
		return false
	}
	return (r >= 0x1100 && r <= 0x115F) ||
		(r >= 0x2E80 && r <= 0xA4CF) ||
		(r >= 0xAC00 && r <= 0xD7A3) ||
		(r >= 0xF900 && r <= 0xFAFF) ||
		(r >= 0xFE10 && r <= 0xFE6F) ||
		(r >= 0xFF00 && r <= 0xFF60) ||
		(r >= 0xFFE0 && r <= 0xFFE6) ||
		(r >= 0x20000 && r <= 0x3FFFD)
}

measure_size :: proc "contextless" (rows: []Row, status: string = "", hint: string = "") -> [2]f64 {
	if len(rows) == 0 && len(status) == 0 && len(hint) == 0 {
		return {0, 0}
	}
	need_w := MIN_PANEL_WIDTH
	want_wide := false
	for r in rows {
		if r.show_whole {
			want_wide = true
		}
		w := PAD_X + NUM_COL_WIDTH + NUM_GAP + estimate_text_width(r.text, TEXT_FONT_PT) + PAD_X + 12.0
		if len(r.annotation) > 0 {
			w += ANNO_GAP + estimate_text_width(r.annotation, ANNO_FONT_PT) + 8.0
		}
		if w > need_w {
			need_w = w
		}
	}
	if len(status) > 0 {
		sw := PAD_X + estimate_text_width(status, FOOTER_FONT_PT) + ANNO_GAP + PAGE_MARK_WIDTH + PAD_X
		if sw > need_w {
			need_w = sw
		}
	}
	if len(hint) > 0 {
		hw := PAD_X + estimate_text_width(hint, HINT_FONT_PT) + PAD_X + 8.0
		if hw > need_w {
			need_w = hw
		}
	}
	max_w := MAX_WIDE_PANEL_WIDTH if want_wide else MAX_PANEL_WIDTH
	width := math.ceil(clamp(need_w, MIN_PANEL_WIDTH, max_w))
	hint_h := HINT_HEIGHT if len(hint) > 0 else 0.0
	if len(rows) == 0 {
		return {width, FOOTER_HEIGHT + 2 * LIST_PAD_Y + hint_h}
	}
	visible := min(len(rows), MAX_VISIBLE_ROWS)
	height := popup.list_height(list_spec(), visible) + FOOTER_HEIGHT + hint_h
	return {width, height}
}

compute_layout :: proc "contextless" (list: popup.List, rows: []Row, width: f64, status: string = "", hint: string = "") -> Layout {
	lay: Layout
	if (len(rows) == 0 && len(status) == 0 && len(hint) == 0) || !(width > 0) || math.is_nan(width) || math.is_inf(width) {
		return lay
	}
	lay.width = width
	has_hint := len(hint) > 0
	hint_h := HINT_HEIGHT if has_hint else 0.0
	if len(rows) == 0 {
		status_h := FOOTER_HEIGHT + 2 * LIST_PAD_Y
		lay.height = status_h + hint_h
		lay.footer_rect = ui.Rect{
			left   = f32(BORDER_WIDTH),
			top    = f32(BORDER_WIDTH),
			width  = f32(max(width - 2 * BORDER_WIDTH, 0)),
			height = f32(max(status_h - (BORDER_WIDTH if has_hint else 2 * BORDER_WIDTH), 0)),
		}
		lay.status_rect = ui.Rect{
			left   = f32(PAD_X),
			top    = f32(LIST_PAD_Y),
			width  = f32(max(width - 2 * PAD_X, 0)),
			height = f32(FOOTER_HEIGHT),
		}
		if has_hint {
			lay.hint_bg_rect = ui.Rect{
				left   = f32(BORDER_WIDTH),
				top    = f32(status_h),
				width  = f32(max(width - 2 * BORDER_WIDTH, 0)),
				height = f32(max(HINT_HEIGHT - BORDER_WIDTH, 0)),
			}
			lay.hint_rect = ui.Rect{
				left   = f32(PAD_X),
				top    = f32(status_h),
				width  = f32(max(width - 2 * PAD_X, 0)),
				height = f32(HINT_HEIGHT),
			}
		}
		return lay
	}

	spec := list_spec()
	visible_cap := min(len(rows), MAX_VISIBLE_ROWS)
	list_h := popup.list_height(spec, visible_cap)
	lay.height = list_h + FOOTER_HEIGHT + hint_h
	lay.list_box = popup.Rect{0, 0, width, list_h}

	count := min(list.count, len(rows))
	slot := 0
	for i in 0 ..< count {
		if slot >= MAX_VISIBLE_ROWS {
			break
		}
		row, vis, ok := popup.list_row(list, spec, lay.list_box, i)
		if !ok {
			continue
		}
		lay.row_indices[slot] = i
		lay.row_tops[slot] = f32(row.y)
		lay.row_rects[slot] = ui.Rect{
			left   = f32(vis.x),
			top    = f32(vis.y),
			width  = f32(vis.w),
			height = f32(vis.h),
		}
		lay.focus_rects[slot] = ui.Rect{
			left   = f32(BORDER_WIDTH + 2.0),
			top    = f32(vis.y + 1.0),
			width  = f32(max(width - 2.0 * (BORDER_WIDTH + 2.0), 0)),
			height = f32(max(vis.h - 2.0, 0)),
		}
		lay.num_rects[slot] = ui.Rect{
			left   = f32(PAD_X),
			top    = f32(vis.y),
			width  = f32(NUM_COL_WIDTH),
			height = f32(vis.h),
		}
		text_x := PAD_X + NUM_COL_WIDTH + NUM_GAP
		text_right := width - PAD_X
		if len(rows[i].annotation) > 0 {
			anno_w := clamp(estimate_text_width(rows[i].annotation, ANNO_FONT_PT) + 8.0, 36.0, width * 0.38)
			anno_x := max(text_x + 40.0, width - PAD_X - anno_w)
			actual_anno_w := max(width - PAD_X - anno_x, 0)
			lay.anno_rects[slot] = ui.Rect{
				left   = f32(anno_x),
				top    = f32(vis.y),
				width  = f32(actual_anno_w),
				height = f32(vis.h),
			}
			text_right = max(text_x, anno_x - ANNO_GAP)
		}
		lay.text_rects[slot] = ui.Rect{
			left   = f32(text_x),
			top    = f32(vis.y),
			width  = f32(max(text_right - text_x, 0)),
			height = f32(vis.h),
		}
		slot += 1
	}
	lay.visible_count = slot

	lay.footer_rect = ui.Rect{
		left   = f32(BORDER_WIDTH),
		top    = f32(list_h),
		width  = f32(max(width - 2.0 * BORDER_WIDTH, 0)),
		height = f32(max(FOOTER_HEIGHT - (0.0 if has_hint else BORDER_WIDTH), 0)),
	}
	pm_w := min(PAGE_MARK_WIDTH, max(width - 2.0 * PAD_X, 0))
	pm_x := max(PAD_X, width - PAD_X - pm_w)
	lay.page_mark_rect = ui.Rect{
		left   = f32(pm_x),
		top    = f32(list_h),
		width  = f32(pm_w),
		height = f32(FOOTER_HEIGHT),
	}
	status_w := max(pm_x - ANNO_GAP - PAD_X, 0)
	lay.status_rect = ui.Rect{
		left   = f32(PAD_X),
		top    = f32(list_h),
		width  = f32(status_w),
		height = f32(FOOTER_HEIGHT),
	}
	if has_hint {
		hint_top := list_h + FOOTER_HEIGHT
		lay.hint_bg_rect = ui.Rect{
			left   = f32(BORDER_WIDTH),
			top    = f32(hint_top),
			width  = f32(max(width - 2.0 * BORDER_WIDTH, 0)),
			height = f32(max(HINT_HEIGHT - BORDER_WIDTH, 0)),
		}
		lay.hint_rect = ui.Rect{
			left   = f32(PAD_X),
			top    = f32(hint_top),
			width  = f32(max(width - 2.0 * PAD_X, 0)),
			height = f32(HINT_HEIGHT),
		}
	}
	return lay
}

page_info :: proc "contextless" (list: popup.List, rows_count: int) -> Page_Info {
	n := min(max(list.count, 0), max(rows_count, 0))
	if n == 0 {
		return Page_Info{cursor = -1}
	}
	total_pages := (n + MAX_VISIBLE_ROWS - 1) / MAX_VISIBLE_ROWS
	first_vis := int(math.floor(max(list.scroll, 0) / ROW_HEIGHT + 1e-6))
	first_vis = clamp(first_vis, 0, max(n - 1, 0))
	vis_count := min(MAX_VISIBLE_ROWS, n - first_vis)
	cursor := clamp(list.cursor, -1, n - 1)
	page := 1
	if first_vis == 0 {
		page = 1
	} else if first_vis + vis_count >= n {
		page = total_pages
	} else {
		page = clamp((first_vis + MAX_VISIBLE_ROWS / 2) / MAX_VISIBLE_ROWS + 1, 1, total_pages)
	}
	return Page_Info{
		page          = page,
		total_pages   = total_pages,
		first_visible = first_vis,
		visible_count = vis_count,
		total_rows    = n,
		cursor        = cursor,
	}
}

@(private)
write_uint :: proc "contextless" (buf: []u8, pos: int, v: int) -> (int, bool) {
	if v < 0 {
		return pos, false
	}
	tmp: [24]u8
	k := 0
	x := v
	if x == 0 {
		tmp[0] = '0'
		k = 1
	} else {
		for x > 0 && k < len(tmp) {
			tmp[k] = u8('0' + (x % 10))
			x /= 10
			k += 1
		}
	}
	if pos + k > len(buf) {
		return pos, false
	}
	for i in 0 ..< k {
		buf[pos + i] = tmp[k - 1 - i]
	}
	return pos + k, true
}

// Formats "p/n" into `buf` with zero allocations. Returns "" when empty or buffer too small.
format_page_mark :: proc "contextless" (buf: []u8, info: Page_Info) -> string {
	if info.total_pages <= 0 || info.page <= 0 {
		return ""
	}
	pos, ok1 := write_uint(buf, 0, info.page)
	if !ok1 || pos >= len(buf) {
		return ""
	}
	buf[pos] = '/'
	pos += 1
	end, ok2 := write_uint(buf, pos, info.total_pages)
	if !ok2 {
		return ""
	}
	return string(buf[:end])
}

// Places a panel of `size` points near `anchor` inside `screen.visible` using `popup.place`.
// Prefers below the caret, flips above when below does not fit, and clamps inside the visible frame.
place_on_screen :: proc "contextless" (anchor: overlay.Rect, size: [2]f64, screen: overlay.Screen) -> (res: Place_Result, ok: bool) {
	if !(size.x > 0 && size.y > 0) {
		return {}, false
	}
	sanitized := screen
	if !(sanitized.scale >= 0.25 && sanitized.scale <= 16.0) || math.is_nan(sanitized.scale) || math.is_inf(sanitized.scale) {
		sanitized.scale = 1.0
	}
	p_anchor := popup.Rect{anchor.x, anchor.y, anchor.w, anchor.h}
	p_safe := popup.Rect{sanitized.visible.x, sanitized.visible.y, sanitized.visible.w, sanitized.visible.h}
	spec := popup.Placement{
		side     = .Below,
		align    = .Start,
		flip     = .To_Fit,
		gap      = PLACEMENT_GAP,
		inset    = PLACEMENT_INSET,
		min_room = {1, 1},
		scale    = sanitized.scale,
	}
	placed, placed_ok := popup.place(p_anchor, size, p_safe, spec)
	if !placed_ok {
		spec.inset = 0
		placed, placed_ok = popup.place(p_anchor, size, p_safe, spec)
		if !placed_ok {
			return {}, false
		}
	}
	return Place_Result{
		frame  = overlay.Rect{placed.rect.x, placed.rect.y, placed.rect.w, placed.rect.h},
		screen = sanitized,
		side   = placed.side,
		fit    = placed.fit,
	}, true
}

// Chooses the display for `anchor` among `screens` (primary top-left coordinates, supporting
// negative coordinates for displays above or left of primary) and places the panel inside its visible frame.
place_among_screens :: proc "contextless" (anchor: overlay.Rect, size: [2]f64, screens: []overlay.Screen) -> (res: Place_Result, ok: bool) {
	if math.is_nan(anchor.x) || math.is_nan(anchor.y) || math.is_nan(anchor.w) || math.is_nan(anchor.h) {
		return {}, false
	}
	px := anchor.x + anchor.w * 0.5
	py := anchor.y + anchor.h * 0.5
	screen, found := overlay.screen_for_point(screens, px, py)
	if !found {
		return {}, false
	}
	return place_on_screen(anchor, size, screen)
}

// Converts a Cocoa-coordinate caret rectangle (bottom-left of primary screen, y up) into
// primary top-left coordinates and places the panel on the matching screen.
place_from_cocoa :: proc "contextless" (cocoa_anchor: overlay.Rect, size: [2]f64, primary_height: f64, screens: []overlay.Screen) -> (res: Place_Result, ok: bool) {
	if math.is_nan(primary_height) || math.is_inf(primary_height) || !(primary_height > 0) {
		return {}, false
	}
	anchor := overlay.from_cocoa(cocoa_anchor, primary_height)
	return place_among_screens(anchor, size, screens)
}

// ---- Multi-line selection placement (range check panel) -------------------------------

MIN_PLAUSIBLE_CHAR_HEIGHT :: 1.0
MAX_PLAUSIBLE_CHAR_HEIGHT :: 500.0
MAX_PLAUSIBLE_CHAR_WIDTH  :: 4096.0

// Inputs for placing the range-check panel relative to a text selection (top-left primary coords).
// `prev_frame` is always in top-left primary coordinates (as returned by `panel.last_frame`).
Selection_Placement :: struct {
	first:          overlay.Rect,
	last:           overlay.Rect,
	has_last:       bool,
	focus:          overlay.Rect,
	has_focus:      bool,
	prev_frame:     overlay.Rect,
	has_prev_frame: bool,
}

@(private = "file")
sel_finite :: proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v, 0) && v >= -1e6 && v <= 1e6
}

@(private)
sel_rect_finite :: proc "contextless" (r: overlay.Rect) -> bool {
	return sel_finite(r.x) && sel_finite(r.y) && sel_finite(r.w) && sel_finite(r.h)
}

@(private = "file")
sel_snap_dn :: proc "contextless" (v, scale: f64) -> f64 {
	return v if scale <= 0 else math.floor(v * scale + 1e-6) / scale
}

@(private = "file")
sel_snap_up :: proc "contextless" (v, scale: f64) -> f64 {
	return v if scale <= 0 else math.ceil(v * scale - 1e-6) / scale
}

@(private = "file")
sel_sanitize_scale :: proc "contextless" (scale: f64) -> f64 {
	if !(scale >= 0.25 && scale <= 16.0) || math.is_nan(scale) || math.is_inf(scale, 0) {
		return 1.0
	}
	return scale
}

// True iff `a` (panel frame) overlaps `b` (selection box or character/finding rect).
// Treats zero-width carets (`b.w == 0`) as 1pt wide so a caret inside the panel counts as covered.
rect_overlaps_target :: proc "contextless" (a, b: overlay.Rect) -> bool {
	if !sel_rect_finite(a) || !sel_rect_finite(b) || a.w <= 0 || a.h <= 0 || b.h <= 0 {
		return false
	}
	bw := b.w if b.w > 0 else 1.0
	eps :: 1e-6
	return a.x < b.x + bw - eps &&
		b.x < a.x + a.w - eps &&
		a.y < b.y + b.h - eps &&
		b.y < a.y + a.h - eps
}

@(private = "file")
rect_overlap_area :: proc "contextless" (a, b: overlay.Rect) -> f64 {
	if !rect_overlaps_target(a, b) {
		return 0
	}
	bw := b.w if b.w > 0 else 1.0
	ox := min(a.x + a.w, b.x + bw) - max(a.x, b.x)
	oy := min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
	return max(ox, 0) * max(oy, 0)
}

@(private = "file")
rect_union :: proc "contextless" (a, b: overlay.Rect) -> overlay.Rect {
	x0 := min(a.x, b.x)
	y0 := min(a.y, b.y)
	x1 := max(a.x + max(a.w, 0), b.x + max(b.w, 0))
	y1 := max(a.y + max(a.h, 0), b.y + max(b.h, 0))
	return overlay.Rect{x = x0, y = y0, w = max(x1 - x0, 0), h = max(y1 - y0, 0)}
}

// Plausibility check for a single character or finding rect against one display.
rect_plausible_on_screen :: proc "contextless" (r: overlay.Rect, scr: overlay.Screen) -> bool {
	if !sel_rect_finite(r) || !sel_rect_finite(scr.frame) || scr.frame.w <= 0 || scr.frame.h <= 0 {
		return false
	}
	if r.w < 0 || r.w > MAX_PLAUSIBLE_CHAR_WIDTH || r.h < MIN_PLAUSIBLE_CHAR_HEIGHT || r.h > MAX_PLAUSIBLE_CHAR_HEIGHT {
		return false
	}
	f := scr.frame
	tol :: 1.0
	// Center inside screen frame (with 1pt edge tolerance) OR rect intersects screen frame.
	cx := r.x + r.w * 0.5
	cy := r.y + r.h * 0.5
	if cx >= f.x - tol && cx <= f.x + f.w + tol && cy >= f.y - tol && cy <= f.y + f.h + tol {
		return true
	}
	bw := r.w if r.w > 0 else 1.0
	return r.x < f.x + f.w + tol && f.x < r.x + bw + tol && r.y < f.y + f.h + tol && f.y < r.y + r.h + tol
}

rect_plausible_on_any_screen :: proc "contextless" (r: overlay.Rect, screens: []overlay.Screen) -> bool {
	for s in screens {
		if rect_plausible_on_screen(r, s) {
			return true
		}
	}
	return false
}

// Plausibility check for the last character rect of a selection relative to `first` on `scr`.
// Rejects empty, off-screen, cross-screen, absurdly sized, or vertically inverted rects.
last_rect_plausible :: proc "contextless" (first, last: overlay.Rect, scr: overlay.Screen) -> bool {
	if !rect_plausible_on_screen(last, scr) {
		return false
	}
	// Last character must not lie strictly above the first character's line.
	line_tol := max(first.h, last.h) * 0.5 + 1.0
	if last.y < first.y - line_tol {
		return false
	}
	if last.y + last.h < first.y + min(first.h, last.h) * 0.25 - 1.0 {
		return false
	}
	return true
}

@(private = "file")
try_place_side :: proc "contextless" (
	box: overlay.Rect,
	y_pref: f64,
	pw, ph: f64,
	vis_lo_x, vis_hi_x, vis_lo_y, vis_hi_y: f64,
	scale: f64,
) -> (frame: overlay.Rect, side: popup.Side, ok: bool) {
	left_room := box.x - PLACEMENT_GAP - vis_lo_x
	right_room := vis_hi_x - (box.x + box.w + PLACEMENT_GAP)
	fits_left := left_room >= pw - 1e-6
	fits_right := right_room >= pw - 1e-6
	if !fits_left && !fits_right {
		return {}, .Below, false
	}
	y_side := sel_snap_dn(clamp(y_pref, vis_lo_y, vis_hi_y - ph), scale)
	y_side = clamp(y_side, vis_lo_y, vis_hi_y - ph)
	if fits_right && (!fits_left || right_room >= left_room) {
		x_r := sel_snap_up(box.x + box.w + PLACEMENT_GAP, scale)
		if x_r + pw <= vis_hi_x + 1e-6 {
			return overlay.Rect{x = min(x_r, vis_hi_x - pw), y = y_side, w = pw, h = ph}, .Right, true
		}
	}
	if fits_left {
		x_l := sel_snap_dn(box.x - PLACEMENT_GAP - pw, scale)
		if x_l >= vis_lo_x - 1e-6 {
			return overlay.Rect{x = max(x_l, vis_lo_x), y = y_side, w = pw, h = ph}, .Left, true
		}
	}
	return {}, .Below, false
}

// Pure multi-line selection placement for the range-check panel (TASK.md Part B):
//  1. Below the last line of the selection, left edge at the start of the selection.
//  2. If no room below, above the first line of the selection (left edge at start).
//  3. If neither fits (long selection), at the side with the most room (left or right).
//  4. If no side fits either, at the bottom edge of the screen, keeping the focused finding
//     visible when possible (shifting away from focus if bottom edge would cover it).
//  5. On focus movement (`has_prev_frame`), keeps `prev_frame` unchanged unless it would
//     cover the newly focused finding (or no longer matches size / visible bounds).
// Falls back to `place_among_screens` (single-rect caret placement) when client rects are
// empty or implausible.
place_for_selection :: proc "contextless" (
	sel: Selection_Placement,
	size: [2]f64,
	screens: []overlay.Screen,
) -> (res: Place_Result, ok: bool) {
	if !(size.x > 0 && size.y > 0) || !sel_finite(size.x) || !sel_finite(size.y) || len(screens) == 0 {
		return {}, false
	}

	eff_first := sel.first
	use_last := sel.has_last
	first_ok := rect_plausible_on_any_screen(sel.first, screens)
	if !first_ok {
		if sel.has_last && rect_plausible_on_any_screen(sel.last, screens) {
			eff_first = sel.last
			use_last = false
			first_ok = true
		} else {
			// Both rects empty/implausible -> fall back to today's single-rect placement.
			return place_among_screens(sel.first, size, screens)
		}
	}

	px := eff_first.x + eff_first.w * 0.5
	py := eff_first.y + eff_first.h * 0.5
	scr, found := overlay.screen_for_point(screens, px, py)
	if !found || !sel_rect_finite(scr.visible) || !(scr.visible.w > 0 && scr.visible.h > 0) {
		return {}, false
	}
	scr.scale = sel_sanitize_scale(scr.scale)
	scale := scr.scale

	last_ok := use_last && last_rect_plausible(eff_first, sel.last, scr)
	sel_box := rect_union(eff_first, sel.last) if last_ok else eff_first
	focus_ok := sel.has_focus && rect_plausible_on_screen(sel.focus, scr)

	// Safe visible region with inset (falling back to 0 inset on tiny screens).
	inset := PLACEMENT_INSET
	vis_lo_x := sel_snap_up(scr.visible.x + inset, scale)
	vis_hi_x := sel_snap_dn(scr.visible.x + scr.visible.w - inset, scale)
	vis_lo_y := sel_snap_up(scr.visible.y + inset, scale)
	vis_hi_y := sel_snap_dn(scr.visible.y + scr.visible.h - inset, scale)
	if vis_hi_x - vis_lo_x < 1.0 || vis_hi_y - vis_lo_y < 1.0 {
		inset = 0
		vis_lo_x = sel_snap_up(scr.visible.x, scale)
		vis_hi_x = sel_snap_dn(scr.visible.x + scr.visible.w, scale)
		vis_lo_y = sel_snap_up(scr.visible.y, scale)
		vis_hi_y = sel_snap_dn(scr.visible.y + scr.visible.h, scale)
		if vis_hi_x - vis_lo_x <= 0 || vis_hi_y - vis_lo_y <= 0 {
			return {}, false
		}
	}
	room_w := vis_hi_x - vis_lo_x
	room_h := vis_hi_y - vis_lo_y
	pw := min(sel_snap_up(size.x, scale), room_w)
	ph := min(sel_snap_up(size.y, scale), room_h)

	// Focus-move stability: keep the current panel position unless it would cover the focused finding.
	if sel.has_prev_frame && sel_rect_finite(sel.prev_frame) {
		pf := sel.prev_frame
		tol :: 1.0
		inside_vis := pf.x >= scr.visible.x - tol &&
			pf.y >= scr.visible.y - tol &&
			pf.x + pf.w <= scr.visible.x + scr.visible.w + tol &&
			pf.y + pf.h <= scr.visible.y + scr.visible.h + tol
		same_size := abs(pf.w - pw) <= tol && abs(pf.h - ph) <= tol
		if pf.w > 0 && pf.h > 0 && inside_vis && same_size && (!focus_ok || !rect_overlaps_target(pf, sel.focus)) {
			return Place_Result{
				frame  = pf,
				screen = scr,
				side   = .Below,
				fit    = .Preferred,
			}, true
		}
	}

	x_start := sel_snap_dn(clamp(eff_first.x, vis_lo_x, vis_hi_x - pw), scale)
	x_start = clamp(x_start, vis_lo_x, vis_hi_x - pw)

	// 1. Below the last line of the selection, left edge at start of selection.
	y_below := max(sel_snap_up(sel_box.y + sel_box.h + PLACEMENT_GAP, scale), vis_lo_y)
	if y_below + ph <= vis_hi_y + 1e-6 {
		cand := overlay.Rect{x = x_start, y = min(y_below, vis_hi_y - ph), w = pw, h = ph}
		if !rect_overlaps_target(cand, sel_box) && (!focus_ok || !rect_overlaps_target(cand, sel.focus)) {
			return Place_Result{frame = cand, screen = scr, side = .Below, fit = .Preferred}, true
		}
	}

	// 2. Above the first line of the selection, left edge at start of selection.
	y_above := min(sel_snap_dn(sel_box.y - PLACEMENT_GAP - ph, scale), vis_hi_y - ph)
	if y_above >= vis_lo_y - 1e-6 {
		cand := overlay.Rect{x = x_start, y = max(y_above, vis_lo_y), w = pw, h = ph}
		if !rect_overlaps_target(cand, sel_box) && (!focus_ok || !rect_overlaps_target(cand, sel.focus)) {
			return Place_Result{frame = cand, screen = scr, side = .Above, fit = .Flipped}, true
		}
	}

	// 3. Long selection (neither below nor above fits): side with the most room.
	y_pref := sel.focus.y if focus_ok else eff_first.y
	if focus_ok {
		avoid_box := rect_union(sel_box, sel.focus)
		if f, side, sok := try_place_side(avoid_box, y_pref, pw, ph, vis_lo_x, vis_hi_x, vis_lo_y, vis_hi_y, scale); sok {
			return Place_Result{frame = f, screen = scr, side = side, fit = .Flipped}, true
		}
	}
	if f, side, sok := try_place_side(sel_box, y_pref, pw, ph, vis_lo_x, vis_hi_x, vis_lo_y, vis_hi_y, scale); sok {
		if !focus_ok || !rect_overlaps_target(f, sel.focus) {
			return Place_Result{frame = f, screen = scr, side = side, fit = .Flipped}, true
		}
	}

	// 4. Bottom edge of the screen, keeping the focused finding visible if possible.
	y_bot := max(sel_snap_dn(vis_hi_y - ph, scale), vis_lo_y)
	cand_bottom := overlay.Rect{x = x_start, y = y_bot, w = pw, h = ph}
	if !focus_ok || !rect_overlaps_target(cand_bottom, sel.focus) {
		return Place_Result{frame = cand_bottom, screen = scr, side = .Below, fit = .Clamped}, true
	}

	// Bottom edge at `x_start` covers the focused finding: search for a free place around `sel.focus`.
	// 4a. Bottom edge shifted right or left of `sel.focus` (preferring side with more room).
	if f, side, sok := try_place_side(sel.focus, y_bot, pw, ph, vis_lo_x, vis_hi_x, vis_lo_y, vis_hi_y, scale); sok {
		f.y = y_bot
		if !rect_overlaps_target(f, sel.focus) {
			return Place_Result{frame = f, screen = scr, side = side, fit = .Clamped}, true
		}
	}
	// 4b. Directly above `sel.focus`.
	y_af := min(sel_snap_dn(sel.focus.y - PLACEMENT_GAP - ph, scale), vis_hi_y - ph)
	if y_af >= vis_lo_y - 1e-6 {
		cand := overlay.Rect{x = x_start, y = max(y_af, vis_lo_y), w = pw, h = ph}
		if !rect_overlaps_target(cand, sel.focus) {
			return Place_Result{frame = cand, screen = scr, side = .Above, fit = .Clamped}, true
		}
	}
	// 4c. Top edge of the screen.
	cand_top := overlay.Rect{x = x_start, y = vis_lo_y, w = pw, h = ph}
	if !rect_overlaps_target(cand_top, sel.focus) {
		return Place_Result{frame = cand_top, screen = scr, side = .Above, fit = .Clamped}, true
	}
	// 4d. Directly below `sel.focus`.
	y_bf := max(sel_snap_up(sel.focus.y + sel.focus.h + PLACEMENT_GAP, scale), vis_lo_y)
	if y_bf + ph <= vis_hi_y + 1e-6 {
		cand := overlay.Rect{x = x_start, y = min(y_bf, vis_hi_y - ph), w = pw, h = ph}
		if !rect_overlaps_target(cand, sel.focus) {
			return Place_Result{frame = cand, screen = scr, side = .Below, fit = .Clamped}, true
		}
	}
	// 4e. Side of `sel.focus` at focus vertical position.
	if f, side, sok := try_place_side(sel.focus, sel.focus.y, pw, ph, vis_lo_x, vis_hi_x, vis_lo_y, vis_hi_y, scale); sok {
		if !rect_overlaps_target(f, sel.focus) {
			return Place_Result{frame = f, screen = scr, side = side, fit = .Clamped}, true
		}
	}

	// 4f. Every position on screen overlaps `sel.focus`; pick whichever edge overlaps less.
	if rect_overlap_area(cand_top, sel.focus) < rect_overlap_area(cand_bottom, sel.focus) {
		return Place_Result{frame = cand_top, screen = scr, side = .Above, fit = .Clamped}, true
	}
	return Place_Result{frame = cand_bottom, screen = scr, side = .Below, fit = .Clamped}, true
}

// Converts Cocoa-coordinate selection rects (`first`, `last`, `focus`, bottom-left primary origin,
// y up) into top-left primary coordinates while keeping `prev_frame` in top-left primary coords,
// then places the range-check panel on the matching screen.
place_for_selection_from_cocoa :: proc "contextless" (
	cocoa_sel: Selection_Placement,
	size: [2]f64,
	primary_height: f64,
	screens: []overlay.Screen,
) -> (res: Place_Result, ok: bool) {
	if !sel_finite(primary_height) || !(primary_height > 0) {
		return {}, false
	}
	sel := cocoa_sel
	sel.first = overlay.from_cocoa(cocoa_sel.first, primary_height)
	if cocoa_sel.has_last {
		sel.last = overlay.from_cocoa(cocoa_sel.last, primary_height)
	}
	if cocoa_sel.has_focus {
		sel.focus = overlay.from_cocoa(cocoa_sel.focus, primary_height)
	}
	return place_for_selection(sel, size, screens)
}

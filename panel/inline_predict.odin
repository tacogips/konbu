// Portable inline prediction split, contrast-safe palette, layout, and placement.
// Coordinates are logical points with top-left origin on the primary display, y downwards.
package panel

import "core:math"
import overlay "gekko:overlay"
import ui "gekko:ui"

// Contrast-safe translucent backing + light-grey ink so inline ghost text stays clearly
// readable on white, black, and mid-grey client backgrounds (WCAG contrast >= 4.5:1 on all three)
// while remaining visually lighter than normal black typed text and unmistakably dotted-underlined.
INLINE_COLOR_BACKING    :: ui.Color{0.97, 0.97, 0.98, 0.88}
INLINE_COLOR_BORDER     :: ui.Color{0.74, 0.77, 0.82, 0.45}
INLINE_COLOR_TEXT       :: ui.Color{0.34, 0.36, 0.40, 1.00}
INLINE_COLOR_DOT        :: ui.Color{0.42, 0.45, 0.50, 0.95}
INLINE_COLOR_TAB_TEXT   :: ui.Color{0.42, 0.44, 0.49, 1.00}
INLINE_COLOR_TAB_BORDER :: ui.Color{0.58, 0.61, 0.67, 0.55}

INLINE_DOT_WIDTH   :: 2.0
INLINE_DOT_HEIGHT  :: 1.5
INLINE_DOT_STEP    :: 4.0
INLINE_MIN_FONT_PT :: 10.0
INLINE_MAX_FONT_PT :: 48.0
INLINE_TAB_TEXT    :: "Tab"

// Split of a prediction relative to the currently shown text of the word being typed.
// Slices borrow `prediction`.
Inline_Predict_Split :: struct {
	prefix:      string, // matching prefix of `prediction` already shown (empty for whole-word proposal)
	added:       string, // predicted text to draw light + dotted-underlined
	is_proposal: bool,   // true when shown text is not a prefix of `prediction` (set apart as proposal)
}

Inline_Layout :: struct {
	width:          f64,
	height:         f64,
	font_pt:        f64,
	tab_font_pt:    f64,
	is_proposal:    bool,
	backing_rect:   ui.Rect,
	text_x:         f64,
	text_w:         f64,
	baseline_y:     f64,
	dot_y:          f64,
	tab_box_rect:   ui.Rect,
	tab_text_x:     f64,
	tab_baseline_y: f64,
}

Inline_Place_Result :: struct {
	frame:  overlay.Rect,
	screen: overlay.Screen,
}

// Determine whether `word_disp` is a strict prefix of `prediction`.
// If so, only the remaining continuation is shown inline; otherwise the whole prediction
// is shown set apart as a proposal.
inline_predict_split :: proc "contextless" (word_disp: string, prediction: string) -> Inline_Predict_Split {
	if len(prediction) == 0 {
		return {}
	}
	if len(word_disp) > 0 && len(prediction) > len(word_disp) {
		is_pref := true
		for i in 0 ..< len(word_disp) {
			if prediction[i] != word_disp[i] {
				is_pref = false
				break
			}
		}
		if is_pref {
			return Inline_Predict_Split{
				prefix      = prediction[:len(word_disp)],
				added       = prediction[len(word_disp):],
				is_proposal = false,
			}
		}
	}
	return Inline_Predict_Split{
		prefix      = "",
		added       = prediction,
		is_proposal = true,
	}
}

// Derive the inline overlay font size from the client's character rectangle height.
inline_font_size_for_height :: proc "contextless" (line_h: f64) -> f64 {
	if math.is_nan(line_h) || math.is_inf(line_h, 0) || !(line_h > 0) {
		return TEXT_FONT_PT
	}
	return clamp(line_h * 0.72, INLINE_MIN_FONT_PT, INLINE_MAX_FONT_PT)
}

inline_tab_font_size :: proc "contextless" (font_pt: f64) -> f64 {
	return clamp(font_pt * 0.66, 8.5, 22.0)
}

compute_inline_layout :: proc "contextless" (
	added_text: string,
	is_proposal: bool,
	line_h: f64,
	text_adv: f64,
	tab_adv: f64,
	key_label: string = INLINE_TAB_TEXT,
) -> Inline_Layout {
	if len(added_text) == 0 || math.is_nan(line_h) || math.is_inf(line_h, 0) || !(line_h > 0) {
		return {}
	}
	font_pt := inline_font_size_for_height(line_h)
	tab_pt := inline_tab_font_size(font_pt)

	eff_text_w := text_adv if (text_adv > 0 && !math.is_nan(text_adv) && !math.is_inf(text_adv, 0)) else estimate_text_width(added_text, font_pt)
	has_key := len(key_label) > 0
	eff_tab_w := 0.0
	if has_key {
		eff_tab_w = tab_adv if (tab_adv > 0 && !math.is_nan(tab_adv) && !math.is_inf(tab_adv, 0)) else estimate_text_width(key_label, tab_pt)
	}

	lead_gap := max(font_pt * 0.42, 5.0) if is_proposal else 0.0
	pad_left := 4.0 if is_proposal else 2.0
	pad_right := 4.0
	tab_gap := max(font_pt * 0.35, 4.0) if has_key else 0.0
	tab_pad_x := 3.5 if has_key else 0.0

	backing_x := lead_gap
	text_x := backing_x + pad_left
	tab_box_x := text_x + eff_text_w + tab_gap
	tab_box_w := (eff_tab_w + 2.0 * tab_pad_x) if has_key else 0.0
	total_w := math.ceil(tab_box_x + tab_box_w + pad_right)
	total_h := math.ceil(max(line_h, font_pt + 4.0))

	baseline_y := total_h * 0.76
	dot_y := clamp(baseline_y + max(total_h * 0.11, 2.0), baseline_y + 1.5, total_h - INLINE_DOT_HEIGHT - 0.5)

	tab_h := clamp(tab_pt + 5.0, 12.0, max(total_h - 2.0, 12.0))
	tab_top := max((total_h - tab_h) * 0.5, 1.0)
	tab_base_y := tab_top + tab_h * 0.74

	tab_rect := ui.Rect{}
	if has_key {
		tab_rect = ui.Rect{
			left   = f32(tab_box_x),
			top    = f32(tab_top),
			width  = f32(tab_box_w),
			height = f32(tab_h),
		}
	}

	return Inline_Layout{
		width       = total_w,
		height      = total_h,
		font_pt     = font_pt,
		tab_font_pt = tab_pt,
		is_proposal = is_proposal,
		backing_rect = ui.Rect{
			left   = f32(backing_x),
			top    = 0,
			width  = f32(max(total_w - backing_x, 0)),
			height = f32(total_h),
		},
		text_x         = text_x,
		text_w         = eff_text_w,
		baseline_y     = baseline_y,
		dot_y          = dot_y,
		tab_box_rect   = tab_rect,
		tab_text_x     = tab_box_x + tab_pad_x,
		tab_baseline_y = tab_base_y,
	}
}

// Find the display containing `char_rect` and compute the horizontal room available
// between the right edge of `char_rect` and the right edge of the display's visible frame.
place_inline_screen_bounds :: proc "contextless" (
	char_rect: overlay.Rect,
	height: f64,
	screens: []overlay.Screen,
) -> (scr: overlay.Screen, avail_w: f64, ok: bool) {
	if len(screens) == 0 || !(height > 0) || math.is_nan(height) || math.is_inf(height, 0) {
		return {}, 0, false
	}
	if !sel_rect_finite(char_rect) {
		return {}, 0, false
	}
	if !(char_rect.w > 0 && char_rect.w <= MAX_PLAUSIBLE_CHAR_WIDTH) ||
	   !(char_rect.h >= MIN_PLAUSIBLE_CHAR_HEIGHT && char_rect.h <= MAX_PLAUSIBLE_CHAR_HEIGHT) {
		return {}, 0, false
	}

	cx := char_rect.x + char_rect.w * 0.5
	cy := char_rect.y + char_rect.h * 0.5
	found := false
	for s in screens {
		f := s.frame
		if !sel_rect_finite(f) || !(f.w > 0 && f.h > 0) {
			continue
		}
		if cx >= f.x && cx <= f.x + f.w && cy >= f.y && cy <= f.y + f.h {
			scr = s
			found = true
			break
		}
	}
	if !found || !sel_rect_finite(scr.visible) || !(scr.visible.w > 0 && scr.visible.h > 0) {
		return {}, 0, false
	}
	if !(scr.scale >= 0.25 && scr.scale <= 16.0) || math.is_nan(scr.scale) || math.is_inf(scr.scale, 0) {
		scr.scale = 1.0
	}

	vis := scr.visible
	x0 := char_rect.x + char_rect.w
	if x0 < vis.x - 1.0 || x0 >= vis.x + vis.w {
		return {}, 0, false
	}
	if char_rect.y < vis.y - 2.0 || char_rect.y + height > vis.y + vis.h + 2.0 {
		return {}, 0, false
	}
	return scr, (vis.x + vis.w) - x0, true
}

// Place the inline prediction overlay directly at the right edge of `char_rect` (same line,
// same height) on the display containing `char_rect`.
// Returns `ok = false` whenever `char_rect` is missing, empty, implausible, off screen, or
// the overlay would pass the right edge of the screen.
place_inline_among_screens :: proc "contextless" (
	char_rect: overlay.Rect,
	size: [2]f64,
	screens: []overlay.Screen,
) -> (res: Inline_Place_Result, ok: bool) {
	if !(size.x > 0 && size.y > 0) ||
	   math.is_nan(size.x) || math.is_inf(size.x, 0) ||
	   math.is_nan(size.y) || math.is_inf(size.y, 0) {
		return {}, false
	}
	scr, avail_w, bok := place_inline_screen_bounds(char_rect, size.y, screens)
	if !bok || size.x > avail_w {
		return {}, false
	}
	frame := overlay.Rect{
		x = char_rect.x + char_rect.w,
		y = char_rect.y,
		w = size.x,
		h = size.y,
	}
	return Inline_Place_Result{
		frame  = frame,
		screen = scr,
	}, true
}

// Convert a Cocoa-coordinate last-character rectangle (bottom-left primary origin, y up)
// into top-left primary coordinates and compute inline placement.
place_inline_from_cocoa :: proc "contextless" (
	cocoa_char_rect: overlay.Rect,
	size: [2]f64,
	primary_height: f64,
	screens: []overlay.Screen,
) -> (res: Inline_Place_Result, ok: bool) {
	if math.is_nan(primary_height) || math.is_inf(primary_height, 0) || !(primary_height > 0) {
		return {}, false
	}
	char_rect := overlay.from_cocoa(cocoa_char_rect, primary_height)
	return place_inline_among_screens(char_rect, size, screens)
}

#+test
#+build darwin
package panel

import "core:math"
import "core:strings"
import "core:testing"
import overlay "gekko:overlay"
import paint "gekko:scene_paint"

@(private = "file")
srgb_channel_linear :: proc(c: f64) -> f64 {
	if c <= 0.03928 {
		return c / 12.92
	}
	return math.pow((c + 0.055) / 1.055, 2.4)
}

@(private = "file")
rel_luminance :: proc(r, g, b: f64) -> f64 {
	return 0.2126 * srgb_channel_linear(r) + 0.7152 * srgb_channel_linear(g) + 0.0722 * srgb_channel_linear(b)
}

@(private = "file")
wcag_contrast :: proc(l1, l2: f64) -> f64 {
	hi := max(l1, l2)
	lo := min(l1, l2)
	return (hi + 0.05) / (lo + 0.05)
}

// Composite premultiplied BGRA8 pixel over an opaque RGB background `(bg_r, bg_g, bg_b)` in [0,1].
@(private = "file")
composite_bgra_over :: proc(b, g, r, a: u8, bg_r, bg_g, bg_b: f64) -> (out_r, out_g, out_b: f64) {
	af := f64(a) / 255.0
	inv := 1.0 - af
	out_r = clamp(f64(r) / 255.0 + bg_r * inv, 0.0, 1.0)
	out_g = clamp(f64(g) / 255.0 + bg_g * inv, 0.0, 1.0)
	out_b = clamp(f64(b) / 255.0 + bg_b * inv, 0.0, 1.0)
	return
}

// Verify rendered inline prediction image:
// 1. Readable WCAG contrast (>= 4.5:1) on white (1,1,1), black (0,0,0), and mid grey (0.5,0.5,0.5).
// 2. Dotted underline row exhibits clear alternating dot/gap transitions (distinct from solid underline).
// 3. Click-through (`ignores_mouse_events == true`) and non-activating overlay.
// 4. Custom configured key mark (`Control+E`) renders cleanly.
// 5. Screen-edge truncation appends "…" and keeps frame strictly inside visible screen.
@(test)
test_inline_predict_rendered_contrast_dotted_clickthrough_and_screen_edge :: proc(t: ^testing.T) {
	ip: Inline_Predict
	testing.expect_value(t, inline_init(&ip, unattended = true), Error.None)
	defer inline_destroy(&ip)

	// 1. Render on standard 2x Retina scale with default Tab mark.
	testing.expect_value(t, inline_set_content(&ip, "よろ", "よろしくお願いいたします。", 22.0, "Tab"), Error.None)
	testing.expect_value(t, inline_key_label(&ip), "Tab")
	testing.expect_value(t, inline_shown_text(&ip), "しくお願いいたします。")

	px, rerr := inline_render(&ip, 2.0)
	if !testing.expect_value(t, rerr, Error.None) do return
	defer paint.release(&px)
	testing.expect(t, px.width > 40 && px.height >= 40)

	lay := inline_current_layout(&ip)

	// Check contrast on white (1.0), black (0.0), and mid-grey (0.5) using actual rendered pixels
	// inside the text region: compare darkest ink pixel vs median backing pixel.
	bgs := [3][3]f64{
		{1.0, 1.0, 1.0}, // white
		{0.0, 0.0, 0.0}, // black (dark terminal)
		{0.5, 0.5, 0.5}, // mid grey
	}
	tx0 := clamp(int(lay.text_x * 2.0), 0, px.width - 1)
	tx1 := clamp(int((lay.text_x + lay.text_w) * 2.0), tx0 + 1, px.width)
	ty0 := clamp(int(2.0 * 2.0), 0, px.height - 1)
	ty1 := clamp(int((lay.dot_y - 1.0) * 2.0), ty0 + 1, px.height)

	for bg in bgs {
		min_lum := 2.0
		max_lum := -1.0
		for y in ty0 ..< ty1 {
			row := y * px.stride
			for x in tx0 ..< tx1 {
				off := row + x * 4
				cr, cg, cb := composite_bgra_over(px.data[off], px.data[off + 1], px.data[off + 2], px.data[off + 3], bg[0], bg[1], bg[2])
				lum := rel_luminance(cr, cg, cb)
				if lum < min_lum do min_lum = lum
				if lum > max_lum do max_lum = lum
			}
		}
		ratio := wcag_contrast(max_lum, min_lum)
		testing.expectf(t, ratio >= 4.5, "expected WCAG contrast >= 4.5 on bg=%v, got %.2f (min_lum=%.3f max_lum=%.3f)", bg, ratio, min_lum, max_lum)
	}

	// 2. Verify dotted underline pattern along `dot_y`: must have multiple transitions between
	//    darker dot pixels and lighter gap pixels (a solid underline would have 0 interior gaps!).
	dy := clamp(int((lay.dot_y + INLINE_DOT_HEIGHT * 0.5) * 2.0), 0, px.height - 1)
	transitions := 0
	prev_dark := false
	have_prev := false
	for x in tx0 ..< tx1 {
		off := dy * px.stride + x * 4
		cr, cg, cb := composite_bgra_over(px.data[off], px.data[off + 1], px.data[off + 2], px.data[off + 3], 1.0, 1.0, 1.0)
		lum := rel_luminance(cr, cg, cb)
		is_dark := lum < 0.55
		if have_prev && is_dark != prev_dark {
			transitions += 1
		}
		prev_dark = is_dark
		have_prev = true
	}
	testing.expectf(t, transitions >= 8, "expected dotted underline transitions >= 8, got %d", transitions)

	// 3. Click-through verification after presenting unattended overlay.
	scr := overlay.Screen{frame = {0, 0, 1440, 900}, visible = {0, 25, 1440, 875}, scale = 2.0}
	screens := [1]overlay.Screen{scr}
	placed, serr := inline_show_among_screens(&ip, {200, 300, 16, 22}, screens[:], 101)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, inline_is_open(&ip))
	testing.expect(t, inline_ignores_mouse_events(&ip))
	testing.expect_value(t, placed.frame.x, 216.0)
	testing.expect_value(t, placed.frame.y, 300.0)

	// 4. Configured custom chord mark ("Control+E") is accepted and reflected.
	testing.expect_value(t, inline_set_content(&ip, "よろ", "よろしくお願いいたします。", 22.0, "Control+E"), Error.None)
	testing.expect_value(t, inline_key_label(&ip), "Control+E")
	px2, rerr2 := inline_render(&ip, 2.0)
	if testing.expect_value(t, rerr2, Error.None) {
		paint.release(&px2)
	}

	// 5. Screen-edge truncation with "…": long sentence near right edge is cut cleanly inside screen.
	long_phrase := "よろしくお願いいたします。本日はお忙しい中お時間をいただきまして誠にありがとうございます。"
	testing.expect_value(t, inline_set_content(&ip, "よろ", long_phrase, 22.0, "Tab"), Error.None)
	placed_edge, eerr := inline_show_among_screens(&ip, {1200, 300, 16, 22}, screens[:], 101)
	testing.expect_value(t, eerr, Error.None)
	testing.expect(t, placed_edge.frame.x + placed_edge.frame.w <= scr.visible.x + scr.visible.w)
	testing.expect(t, strings.has_suffix(inline_shown_text(&ip), "…"))
	testing.expect(t, len(inline_shown_text(&ip)) < len(long_phrase))

	// When cursor is right at the right edge with no room left -> Placement_Failed (triggers panel fallback).
	_, edge_fail := inline_show_among_screens(&ip, {1410, 300, 16, 22}, screens[:], 101)
	testing.expect_value(t, edge_fail, Error.Placement_Failed)

	// 6. Candidate list (`Panel`) shows the long user-dict phrase whole without truncation at 440pt!
	cp: Panel
	testing.expect_value(t, init(&cp, Config{unattended = true}), Error.None)
	defer destroy(&cp)
	rows := [1]Row{{text = long_phrase, annotation = "ユーザ辞書", show_whole = true}}
	testing.expect_value(t, set_rows(&cp, rows[:], 0), Error.None)
	testing.expect(t, current_layout(&cp).width > MAX_PANEL_WIDTH)
}

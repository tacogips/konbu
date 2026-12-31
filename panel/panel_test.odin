#+test
#+build darwin
package panel

import "base:runtime"
import "core:math"
import "core:mem"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import "core:testing"
import overlay "gekko:overlay"
import popup "gekko:popup"
import paint "gekko:scene_paint"
import gtext "gekko:text"
import ui "gekko:ui"

@(private = "file")
bgra_of :: proc(c: ui.Color) -> [4]int {
	a := f64(c[3])
	b := int(math.floor(f64(c[2]) * a * 255.0 + 0.5))
	g := int(math.floor(f64(c[1]) * a * 255.0 + 0.5))
	r := int(math.floor(f64(c[0]) * a * 255.0 + 0.5))
	al := int(math.floor(a * 255.0 + 0.5))
	return {b, g, r, al}
}

@(private = "file")
pixel_at :: proc(px: paint.Pixels, x, y: int) -> [4]int {
	off := y * px.stride + x * 4
	return {int(px.data[off + 0]), int(px.data[off + 1]), int(px.data[off + 2]), int(px.data[off + 3])}
}

@(private = "file")
color_dist :: proc(a, b: [4]int) -> int {
	return abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]) + abs(a[3] - b[3])
}

@(private = "file")
rect_px_bounds :: proc(r: ui.Rect, scale: f64, max_w, max_h: int) -> (x0, y0, x1, y1: int) {
	x0 = clamp(int(math.floor(f64(r.left) * scale)), 0, max_w)
	y0 = clamp(int(math.floor(f64(r.top) * scale)), 0, max_h)
	x1 = clamp(int(math.ceil(f64(r.left + r.width) * scale)), 0, max_w)
	y1 = clamp(int(math.ceil(f64(r.top + r.height) * scale)), 0, max_h)
	return
}

// Counts pixels inside `r` matching `target` within `tol` (L1 across BGRA) and pixels
// departing from `bg` by at least `ink_delta` (text ink).
@(private = "file")
sample_region :: proc(px: paint.Pixels, r: ui.Rect, scale: f64, bg: [4]int, ink_delta: int) -> (near_bg, ink, total: int) {
	x0, y0, x1, y1 := rect_px_bounds(r, scale, px.width, px.height)
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			c := pixel_at(px, x, y)
			d := color_dist(c, bg)
			total += 1
			if d <= 12 {
				near_bg += 1
			}
			if d >= ink_delta {
				ink += 1
			}
		}
	}
	return
}

@(private = "file")
region_diff_count :: proc(a, b: paint.Pixels, r: ui.Rect, scale: f64) -> int {
	x0, y0, x1, y1 := rect_px_bounds(r, scale, min(a.width, b.width), min(a.height, b.height))
	diff := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			if pixel_at(a, x, y) != pixel_at(b, x, y) {
				diff += 1
			}
		}
	}
	return diff
}

@(private = "file")
make_sample_candidates :: proc() -> [16]Row {
	return [16]Row{
		{text = "東京", annotation = "地名"},
		{text = "特許", annotation = "名詞"},
		{text = "変換", annotation = "動詞"},
		{text = "漢字"},
		{text = "仮名"},
		{text = "候補"},
		{text = "画面"},
		{text = "表示"},
		{text = "速度"},
		{text = "確認", annotation = "次頁"},
		{text = "選択"},
		{text = "修正"},
		{text = "文章"},
		{text = "入力"},
		{text = "辞書"},
		{text = "設定"},
	}
}

@(private = "file")
verify_pixels_at_scale :: proc(t: ^testing.T, scale: f64) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	rows := make_sample_candidates()
	testing.expect_value(t, set_rows(&p, rows[:], 0), Error.None)

	lay := current_layout(&p)
	testing.expect_value(t, lay.visible_count, MAX_VISIBLE_ROWS)
	pi := current_page(&p)
	testing.expect_value(t, pi.page, 1)
	testing.expect_value(t, pi.total_pages, 2)

	// Render page 1 with row 0 focused.
	px0, err0 := render(&p, scale)
	testing.expect_value(t, err0, Error.None)
	if err0 != .None {
		return
	}
	defer paint.release(&px0)

	want_w := int(math.floor(lay.width * scale + 0.5))
	want_h := int(math.floor(lay.height * scale + 0.5))
	testing.expect_value(t, px0.format, paint.Format.BGRA8_Unorm)
	testing.expect_value(t, px0.width, want_w)
	testing.expect_value(t, px0.height, want_h)
	testing.expect_value(t, px0.stride, want_w * 4)
	testing.expect_value(t, len(px0.data), px0.stride * want_h)

	focus_bg := bgra_of(COLOR_FOCUS_BG)
	normal_bg := bgra_of(COLOR_BG)
	footer_bg := bgra_of(COLOR_FOOTER_BG)

	// Row 0 is focused: majority of focus_rects[0] matches COLOR_FOCUS_BG, row 1 matches COLOR_BG.
	f0_match, _, f0_tot := sample_region(px0, lay.focus_rects[0], scale, focus_bg, 80)
	f1_match, _, f1_tot := sample_region(px0, lay.focus_rects[1], scale, normal_bg, 80)
	testing.expectf(t, f0_tot > 0 && f0_match * 2 > f0_tot, "scale %v: focused row 0 fill match %d/%d", scale, f0_match, f0_tot)
	testing.expectf(t, f1_tot > 0 && f1_match * 2 > f1_tot, "scale %v: unfocused row 1 fill match %d/%d", scale, f1_match, f1_tot)

	// Number, main Japanese text, and annotation all ink pixels in both focused and unfocused rows.
	_, num0_ink, _ := sample_region(px0, lay.num_rects[0], scale, focus_bg, 60)
	_, txt0_ink, _ := sample_region(px0, lay.text_rects[0], scale, focus_bg, 60)
	_, ann0_ink, _ := sample_region(px0, lay.anno_rects[0], scale, focus_bg, 60)
	_, num1_ink, _ := sample_region(px0, lay.num_rects[1], scale, normal_bg, 60)
	_, txt1_ink, _ := sample_region(px0, lay.text_rects[1], scale, normal_bg, 60)
	_, ann1_ink, _ := sample_region(px0, lay.anno_rects[1], scale, normal_bg, 60)
	testing.expectf(t, num0_ink > 0, "scale %v: focused row number inked", scale)
	testing.expectf(t, txt0_ink > 0, "scale %v: focused row text inked", scale)
	testing.expectf(t, ann0_ink > 0, "scale %v: focused row annotation inked", scale)
	testing.expectf(t, num1_ink > 0, "scale %v: unfocused row number inked", scale)
	testing.expectf(t, txt1_ink > 0, "scale %v: unfocused row text inked", scale)
	testing.expectf(t, ann1_ink > 0, "scale %v: unfocused row annotation inked", scale)

	// Page mark "1/2" inks pixels in page_mark_rect.
	pm1_bg, pm1_ink, pm1_tot := sample_region(px0, lay.page_mark_rect, scale, footer_bg, 45)
	testing.expectf(t, pm1_tot > 0 && pm1_bg > 0 && pm1_ink > 0, "scale %v: page mark 1/2 bg=%d ink=%d tot=%d", scale, pm1_bg, pm1_ink, pm1_tot)

	// Move focus down to row 1: row 0 becomes normal_bg, row 1 becomes focus_bg.
	testing.expect(t, move(&p, .Down))
	testing.expect_value(t, focused(&p), 1)
	px1, err1 := render(&p, scale)
	testing.expect_value(t, err1, Error.None)
	if err1 != .None {
		return
	}
	defer paint.release(&px1)

	r0_after, _, r0_tot := sample_region(px1, lay.focus_rects[0], scale, normal_bg, 80)
	r1_after, _, r1_tot := sample_region(px1, lay.focus_rects[1], scale, focus_bg, 80)
	testing.expectf(t, r0_after * 2 > r0_tot, "scale %v: row 0 unfocused after Down (%d/%d)", scale, r0_after, r0_tot)
	testing.expectf(t, r1_after * 2 > r1_tot, "scale %v: row 1 focused after Down (%d/%d)", scale, r1_after, r1_tot)

	// Page Down moves to page 2 ("2/2") and changes the rendered pixels inside page_mark_rect.
	testing.expect(t, move(&p, .Page_Down))
	pi2 := current_page(&p)
	testing.expect_value(t, pi2.page, 2)
	testing.expect_value(t, pi2.total_pages, 2)
	px2, err2 := render(&p, scale)
	testing.expect_value(t, err2, Error.None)
	if err2 != .None {
		return
	}
	defer paint.release(&px2)

	lay2 := current_layout(&p)
	_, pm2_ink, _ := sample_region(px2, lay2.page_mark_rect, scale, footer_bg, 45)
	testing.expectf(t, pm2_ink > 0, "scale %v: page mark 2/2 inked", scale)
	pm_diff := region_diff_count(px0, px2, lay2.page_mark_rect, scale)
	testing.expectf(t, pm_diff > 0, "scale %v: page mark changed between 1/2 and 2/2 (diff=%d)", scale, pm_diff)

	// Changing row 0's text changes pixels in text_rects[0] while keeping row 1's text_rects[1] identical.
	alt_rows := make_sample_candidates()
	alt_rows[0].text = "京都府"
	testing.expect_value(t, set_rows(&p, alt_rows[:], 0), Error.None)
	px_alt, err_alt := render(&p, scale)
	testing.expect_value(t, err_alt, Error.None)
	if err_alt != .None {
		return
	}
	defer paint.release(&px_alt)

	testing.expect_value(t, px_alt.width, px0.width)
	testing.expect_value(t, px_alt.height, px0.height)
	testing.expectf(t, region_diff_count(px0, px_alt, lay.text_rects[0], scale) > 0, "scale %v: changed text alters row 0 pixels", scale)
	testing.expect_value(t, region_diff_count(px0, px_alt, lay.text_rects[1], scale), 0)

	// Findings-style rows with status bar, hint line, and all seven Unicode hard-break sanitizations
	// (LF, VT, FF, CR, NEL, LS, PS).
	findings := [?]Row{
		{text = "橋 → 箸\n文脈\x0b縦\x0c頁\r復帰", annotation = "確度 高\u0085次"},
		{text = "科学 → 化学\u2028行\u2029段", annotation = "確度 中\x0b\x0c"},
	}
	testing.expect_value(t, set_rows(&p, findings[:], 0, "2件の候補\x0b（2/5\x0c区間を確認）", "Return:適用  a:自動適用  z:元に戻す  Esc:閉じる"), Error.None)
	fr0, fr0_ok := focused_row(&p)
	testing.expect(t, fr0_ok && fr0.text == "橋 → 箸 文脈 縦 頁 復帰" && fr0.annotation == "確度 高 次")
	px_find, err_find := render(&p, scale)
	testing.expect_value(t, err_find, Error.None)
	if err_find == .None {
		defer paint.release(&px_find)
		lay_f := current_layout(&p)
		_, st_ink, _ := sample_region(px_find, lay_f.status_rect, scale, footer_bg, 45)
		_, pm_f_ink, _ := sample_region(px_find, lay_f.page_mark_rect, scale, footer_bg, 45)
		_, ht_ink, _ := sample_region(px_find, lay_f.hint_rect, scale, footer_bg, 45)
		testing.expectf(t, st_ink > 0, "scale %v: footer status text inked", scale)
		testing.expectf(t, pm_f_ink > 0, "scale %v: findings page mark inked", scale)
		testing.expectf(t, ht_ink > 0, "scale %v: key hint line inked", scale)
	}
}

@(test)
test_pixels_focus_text_and_page_mark_scales_1_and_2 :: proc(t: ^testing.T) {
	verify_pixels_at_scale(t, 1.0)
	verify_pixels_at_scale(t, 2.0)
}

@(private = "file")
rect_inside :: proc(inner, outer: overlay.Rect, tol := 1e-6) -> bool {
	return inner.x >= outer.x - tol &&
		inner.y >= outer.y - tol &&
		inner.x + inner.w <= outer.x + outer.w + tol &&
		inner.y + inner.h <= outer.y + outer.h + tol &&
		inner.w > 0 && inner.h > 0
}

@(test)
test_placement_all_four_edges_and_multi_screen :: proc(t: ^testing.T) {
	primary_h := 900.0
	// Primary plus displays above (negative y), below (y >= primary_h), left (negative x), and above-left.
	screens := [?]overlay.Screen{
		overlay.screen_from_cocoa({0, 0, 1440, 900}, {0, 70, 1440, 805}, 2.0, primary_h),
		overlay.screen_from_cocoa({0, 900, 1920, 1080}, {0, 900, 1920, 1055}, 1.0, primary_h),
		overlay.screen_from_cocoa({0, -1080, 1920, 1080}, {0, -1080, 1920, 1055}, 2.0, primary_h),
		overlay.screen_from_cocoa({-1280, 100, 1280, 800}, {-1280, 100, 1280, 775}, 2.0, primary_h),
		overlay.screen_from_cocoa({-1280, 900, 1280, 720}, {-1280, 900, 1280, 695}, 1.0, primary_h),
	}

	rows := make_sample_candidates()
	panel_size := measure_size(rows[:])
	testing.expect(t, panel_size.x >= MIN_PANEL_WIDTH && panel_size.y > 200)

	for scr, si in screens {
		vis := scr.visible
		// Anchors: center, top edge, bottom edge, left edge, right edge, 4 corners, and inside menu bar.
		anchors := [?]overlay.Rect{
			{vis.x + vis.w * 0.5, vis.y + vis.h * 0.4, 2, 20},               // 0: center
			{vis.x + vis.w * 0.5, vis.y + 1, 2, 18},                         // 1: top edge
			{vis.x + vis.w * 0.5, vis.y + vis.h - 20, 2, 18},                // 2: bottom edge
			{vis.x + 1, vis.y + vis.h * 0.4, 2, 18},                         // 3: left edge
			{vis.x + vis.w - 3, vis.y + vis.h * 0.4, 2, 18},                 // 4: right edge
			{vis.x + 1, vis.y + 1, 0, 18},                                   // 5: top-left corner (zero-width caret)
			{vis.x + vis.w - 2, vis.y + 1, 0, 18},                           // 6: top-right corner
			{vis.x + 1, vis.y + vis.h - 19, 0, 18},                          // 7: bottom-left corner
			{vis.x + vis.w - 2, vis.y + vis.h - 19, 0, 18},                  // 8: bottom-right corner
			{vis.x + vis.w * 0.5, scr.frame.y + 2, 2, 12},                   // 9: inside menu bar above visible
		}
		for a, ai in anchors {
			res, ok := place_among_screens(a, panel_size, screens[:])
			testing.expectf(t, ok, "screen %d anchor %d: placement failed", si, ai)
			if !ok {
				continue
			}
			testing.expectf(t, res.screen.frame == scr.frame, "screen %d anchor %d: wrong screen %v", si, ai, res.screen.frame)
			testing.expectf(
				t,
				rect_inside(res.frame, vis),
				"screen %d anchor %d: frame %v escaped visible %v",
				si, ai, res.frame, vis,
			)
			if ai == 0 {
				testing.expect_value(t, res.side, popup.Side.Below)
				testing.expect_value(t, res.fit, popup.Fit.Preferred)
			}
			if ai == 2 || ai == 7 || ai == 8 {
				testing.expect_value(t, res.side, popup.Side.Above)
			}
		}
	}

	// Cocoa caret rectangles (bottom-left primary origin, y up) on primary, above, below, and left screens.
	cocoa_carets := [?]struct {
		caret:        overlay.Rect,
		expect_index: int,
	}{
		{{400, 400, 1, 18}, 0},   // primary center
		{{400, 80, 1, 18}, 0},    // primary near bottom (above Dock)
		{{300, 1000, 1, 18}, 1},  // screen above primary (near bottom edge of upper screen)
		{{1880, 1900, 1, 18}, 1}, // screen above primary (top-right corner)
		{{300, -1060, 1, 18}, 2}, // screen below primary (bottom edge)
		{{-1270, 200, 1, 18}, 3}, // screen left of primary (left edge)
		{{-20, 860, 1, 18}, 3},   // screen left of primary (top-right corner)
	}
	for tc, ci in cocoa_carets {
		res, ok := place_from_cocoa(tc.caret, panel_size, primary_h, screens[:])
		testing.expectf(t, ok, "cocoa case %d failed", ci)
		if !ok {
			continue
		}
		want_scr := screens[tc.expect_index]
		testing.expectf(t, res.screen.frame == want_scr.frame, "cocoa case %d: got screen %v want %v", ci, res.screen.frame, want_scr.frame)
		testing.expectf(t, rect_inside(res.frame, want_scr.visible), "cocoa case %d: %v outside %v", ci, res.frame, want_scr.visible)
	}

	// Tiny visible frame falls back cleanly when inset leaves no room.
	tiny := overlay.Screen{frame = {0, 0, 12, 12}, visible = {0, 0, 12, 12}, scale = 1.0}
	res_tiny, ok_tiny := place_on_screen({2, 2, 1, 4}, panel_size, tiny)
	testing.expect(t, ok_tiny && rect_inside(res_tiny.frame, tiny.visible))

	// Invalid screen scales are sanitized on the returned Place_Result.screen.
	bad_scale_scr := overlay.Screen{frame = {0, 0, 1440, 900}, visible = {0, 25, 1440, 805}, scale = 0.0}
	res_zero, ok_zero := place_on_screen({200, 200, 2, 18}, panel_size, bad_scale_scr)
	testing.expect(t, ok_zero)
	testing.expect_value(t, res_zero.screen.scale, 1.0)
	nan_scale_scr := overlay.Screen{frame = {0, 0, 1440, 900}, visible = {0, 25, 1440, 805}, scale = math.nan_f64()}
	res_nan, ok_nan := place_on_screen({200, 200, 2, 18}, panel_size, nan_scale_scr)
	testing.expect(t, ok_nan)
	testing.expect_value(t, res_nan.screen.scale, 1.0)
}

@(test)
test_fractional_scroll_keeps_whole_rows_and_ink :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	rows := make_sample_candidates()
	testing.expect_value(t, set_rows(&p, rows[:], 0), Error.None)

	screen := overlay.Screen{frame = {0, 0, 1440, 900}, visible = {0, 25, 1440, 805}, scale = 2.0}
	_, show_err := show_on_screen(&p, {200, 200, 2, 18}, screen, 1001)
	testing.expect_value(t, show_err, Error.None)
	testing.expect(t, !is_overlay_visible(&p))

	st := state_of(&p)
	// Non-finite and sub-row trackpad scroll deltas (e.g. dy = -24.0) keep scroll row-aligned.
	testing.expect(t, !scroll(&p, math.nan_f64()))
	testing.expect(t, !scroll(&p, math.inf_f64(1)))
	overlay_scroll(rawptr(st), 40, 40, 0, -24.0)
	testing.expect_value(t, list_state(&p).scroll, 0.0)

	// A second -24.0 delta reaches 48.0 >= ROW_HEIGHT (28.0): advances exactly one whole row
	// and retains 20.0 in the accumulator.
	overlay_scroll(rawptr(st), 40, 40, 0, -24.0)
	testing.expect_value(t, list_state(&p).scroll, ROW_HEIGHT)
	testing.expect(t, !is_overlay_visible(&p))

	// A further -10.0 delta (20.0 + 10.0 = 30.0) advances one more whole row to 2 * ROW_HEIGHT.
	overlay_scroll(rawptr(st), 40, 40, 0, -10.0)
	testing.expect_value(t, list_state(&p).scroll, 2.0 * ROW_HEIGHT)

	// Verify layout geometry, digit mapping, and rendered text ink at scales 1 and 2:
	// every visible slot 0..8 is whole, has no bottom gap, and inks both digit and text.
	lay := current_layout(&p)
	testing.expect_value(t, lay.visible_count, MAX_VISIBLE_ROWS)
	for s in 0 ..< MAX_VISIBLE_ROWS {
		testing.expect_value(t, lay.row_indices[s], s + 2)
		testing.expect_value(t, lay.row_rects[s].height, f32(ROW_HEIGHT))
		testing.expect_value(t, lay.row_tops[s], lay.row_rects[s].top)
	}
	bottom_y := lay.row_rects[MAX_VISIBLE_ROWS - 1].top + lay.row_rects[MAX_VISIBLE_ROWS - 1].height
	testing.expect_value(t, bottom_y, f32(lay.list_box.h - LIST_PAD_Y))
	d1, d1_ok := digit_row(&p, 1)
	d9, d9_ok := digit_row(&p, 9)
	testing.expect(t, d1_ok && d1 == 2)
	testing.expect(t, d9_ok && d9 == 10)

	normal_bg := bgra_of(COLOR_BG)
	for scale in ([2]f64{1.0, 2.0}) {
		px, rerr := render(&p, scale)
		testing.expect_value(t, rerr, Error.None)
		if rerr != .None {
			continue
		}
		defer paint.release(&px)
		for s in 0 ..< MAX_VISIBLE_ROWS {
			_, num_ink, _ := sample_region(px, lay.num_rects[s], scale, normal_bg, 50)
			_, txt_ink, _ := sample_region(px, lay.text_rects[s], scale, normal_bg, 50)
			testing.expectf(t, num_ink > 0, "scale %v slot %d: digit inked after fractional scroll", scale, s)
			testing.expectf(t, txt_ink > 0, "scale %v slot %d: text inked after fractional scroll", scale, s)
		}
	}

	// Reversing direction clears positive remainder immediately and steps back cleanly.
	overlay_scroll(rawptr(st), 40, 40, 0, 24.0)
	testing.expect_value(t, list_state(&p).scroll, 2.0 * ROW_HEIGHT)
	overlay_scroll(rawptr(st), 40, 40, 0, 10.0)
	testing.expect_value(t, list_state(&p).scroll, ROW_HEIGHT)

	// Direct non-row-aligned scroll (> ROW_HEIGHT) also snaps to whole rows.
	testing.expect(t, scroll(&p, 40.0))
	testing.expect_value(t, list_state(&p).scroll, 2.0 * ROW_HEIGHT)
}

@(private = "file")
exercise_cursor_and_paging :: proc(t: ^testing.T, p: ^Panel) {
	// Expects 20 rows with row 2 disabled, starting at cursor 0.
	testing.expect_value(t, row_count(p), 20)
	testing.expect_value(t, focused(p), 0)
	testing.expect_value(t, current_page(p).page, 1)
	testing.expect_value(t, current_page(p).total_pages, 3)

	// Down moves to 1, then skips disabled row 2 -> 3.
	testing.expect(t, move(p, .Down))
	testing.expect_value(t, focused(p), 1)
	testing.expect(t, move(p, .Down))
	testing.expect_value(t, focused(p), 3)

	// Up skips disabled row 2 -> 1.
	testing.expect(t, move(p, .Up))
	testing.expect_value(t, focused(p), 1)

	// Digit 1..9 picks enabled visible row and rejects disabled slot 3 (index 2).
	_, bad_digit := digit_row(p, 3)
	testing.expect(t, !bad_digit)
	idx5, ok5 := select_digit(p, 5)
	testing.expect(t, ok5 && idx5 == 4 && focused(p) == 4)

	// Page Down twice reaches page 2 then page 3; Page Up returns cleanly.
	testing.expect(t, move(p, .Page_Down))
	testing.expect_value(t, current_page(p).page, 2)
	testing.expect(t, focused(p) >= 9)
	p2_first := current_layout(p).row_indices[0]
	d1, ok_d1 := select_digit(p, 1)
	testing.expect(t, ok_d1 && d1 == p2_first && focused(p) == p2_first)
	testing.expect(t, move(p, .Page_Down))
	testing.expect_value(t, current_page(p).page, 3)
	testing.expect(t, focused(p) >= 18)

	// End & Home work.
	_ = move(p, .End)
	testing.expect_value(t, focused(p), 19)
	r_last, ok_last := focused_row(p)
	testing.expect(t, ok_last && len(r_last.text) > 0)
	testing.expect(t, move(p, .Home))
	testing.expect_value(t, focused(p), 0)
	testing.expect_value(t, current_page(p).page, 1)

	// Hover and scroll still work.
	lay := current_layout(p)
	testing.expect(t, hover(p, f64(lay.row_rects[4].left) + 20, f64(lay.row_rects[4].top) + 10))
	testing.expect_value(t, focused(p), 4)
	testing.expect(t, scroll(p, ROW_HEIGHT * 2))
	testing.expect(t, list_state(p).scroll > 0)
	testing.expect(t, move(p, .Home))
	testing.expect_value(t, focused(p), 0)
}

@(test)
test_drawing_failure_keeps_cursor_and_paging_usable :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	rows: [20]Row
	for i in 0 ..< 20 {
		rows[i] = Row{text = "候補", annotation = "名詞", disabled = i == 2}
	}
	screen := overlay.Screen{frame = {0, 0, 1440, 900}, visible = {0, 25, 1440, 805}, scale = 2.0}
	anchor := overlay.Rect{200, 200, 2, 18}

	// 1. Real scene_paint failure via invalid UTF-8 in a row.
	bad_utf8 := [3]u8{0xFF, 0xFE, 0x80}
	bad_rows := rows
	bad_rows[0].text = string(bad_utf8[:])
	testing.expect_value(t, set_rows(&p, bad_rows[:], 0), Error.None)
	_, err_utf8 := show_on_screen(&p, anchor, screen, 1001)
	testing.expect_value(t, err_utf8, Error.Render_Failed)
	testing.expect(t, is_open(&p))
	testing.expect(t, !is_overlay_visible(&p))
	exercise_cursor_and_paging(t, &p)

	// 2. Real invalid scale returns .Invalid_Argument and preserves cursor & paging.
	testing.expect_value(t, set_rows(&p, rows[:], 0), Error.None)
	_, err_scale := render(&p, 0.0)
	testing.expect_value(t, err_scale, Error.Invalid_Argument)
	_, err_nan := render(&p, math.nan_f64())
	testing.expect_value(t, err_nan, Error.Invalid_Argument)
	exercise_cursor_and_paging(t, &p)

	// 3. Successful presentation marks overlay presented; injected render failure hides native overlay.
	_, err_ok := show_on_screen(&p, anchor, screen, 1001)
	testing.expect_value(t, err_ok, Error.None)
	testing.expect(t, is_open(&p))
	testing.expect(t, is_overlay_presented(&p))
	testing.expect(t, !is_overlay_visible(&p))

	test_set_faults(&p, .Render_Failed, .None)
	_, err_rf := show_on_screen(&p, anchor, screen, 1001)
	testing.expect_value(t, err_rf, Error.Render_Failed)
	testing.expect(t, is_open(&p))
	testing.expect(t, !is_overlay_presented(&p))
	testing.expect_value(t, refresh(&p), Error.Render_Failed)
	testing.expect(t, is_open(&p))
	testing.expect(t, !is_overlay_presented(&p))
	testing.expect(t, !is_overlay_visible(&p))
	exercise_cursor_and_paging(t, &p)

	// 4. Injected overlay presentation failure on show_on_screen and refresh hides native overlay.
	test_set_faults(&p, .None, .None)
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect(t, is_overlay_presented(&p))

	test_set_faults(&p, .None, .Overlay_Failed)
	_, err_of := show_on_screen(&p, anchor, screen, 1001)
	testing.expect_value(t, err_of, Error.Overlay_Failed)
	testing.expect(t, is_open(&p))
	testing.expect(t, !is_overlay_presented(&p))
	testing.expect_value(t, refresh(&p), Error.Overlay_Failed)
	testing.expect(t, is_open(&p))
	testing.expect(t, !is_overlay_presented(&p))
	testing.expect(t, !is_overlay_visible(&p))
	exercise_cursor_and_paging(t, &p)

	// 5. Recovery: clearing faults makes refresh succeed cleanly while staying hidden.
	test_set_faults(&p, .None, .None)
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect(t, is_overlay_presented(&p))
	testing.expect(t, !is_overlay_visible(&p))

	// 6. Placement failure hides native overlay and clears saved placement so refresh won't reuse stale frame.
	bad_screen := overlay.Screen{frame = {0, 0, 0, 0}, visible = {0, 0, 0, 0}, scale = 1.0}
	_, err_pl := show_on_screen(&p, anchor, bad_screen, 1001)
	testing.expect_value(t, err_pl, Error.Placement_Failed)
	testing.expect(t, is_open(&p))
	testing.expect(t, !is_overlay_presented(&p))
	testing.expect_value(t, refresh(&p), Error.Placement_Failed)
	testing.expect(t, !is_overlay_presented(&p))
	exercise_cursor_and_paging(t, &p)
}

@(test)
test_hidden_overlay_end_to_end_and_lifecycle :: proc(t: ^testing.T) {
	Hook_Log :: struct {
		clicked: int,
		hovered: int,
		clicks:  int,
		hovers:  int,
	}
	log := Hook_Log{clicked = -1, hovered = -1}
	cfg := Config{
		unattended = true,
		callbacks = Callbacks{
			user = &log,
			on_click = proc(user: rawptr, row_index: int) {
				l := (^Hook_Log)(user)
				l.clicked = row_index
				l.clicks += 1
			},
			on_hover = proc(user: rawptr, row_index: int) {
				l := (^Hook_Log)(user)
				l.hovered = row_index
				l.hovers += 1
			},
		},
	}

	p: Panel
	testing.expect_value(t, init(&p, cfg), Error.None)
	defer destroy(&p)
	testing.expect_value(t, init(&p, cfg), Error.Already_Initialized)

	// Empty panel rejects show/render cleanly.
	_, empty_err := render(&p, 1.0)
	testing.expect_value(t, empty_err, Error.Empty)

	rows := make_sample_candidates()
	testing.expect_value(t, set_rows(&p, rows[:], 0), Error.None)

	// Present across synthetic multi-screen setups (primary, above, below, left) at level = client + 1.
	primary_h := 900.0
	screens := [?]overlay.Screen{
		overlay.screen_from_cocoa({0, 0, 1440, 900}, {0, 70, 1440, 805}, 2.0, primary_h),
		overlay.screen_from_cocoa({0, 900, 1920, 1080}, {0, 900, 1920, 1055}, 1.0, primary_h),
		overlay.screen_from_cocoa({0, -1080, 1920, 1080}, {0, -1080, 1920, 1055}, 2.0, primary_h),
		overlay.screen_from_cocoa({-1280, 100, 1280, 800}, {-1280, 100, 1280, 775}, 2.0, primary_h),
	}
	anchors := [?]overlay.Rect{
		{1400, 810, 2, 18},  // primary bottom-right
		{20, -1040, 2, 18},  // upper screen top-left
		{1890, 1950, 2, 18}, // lower screen bottom-right
		{-1270, 50, 2, 18},  // left screen top-left
	}
	for a, i in anchors {
		placed, err := show_among_screens(&p, a, screens[:], i32(1000 + i + 1))
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !is_overlay_visible(&p))
		testing.expect(t, rect_inside(placed.frame, screens[i].visible))
		testing.expect_value(t, last_frame(&p), placed.frame)
	}

	// Move cursor and refresh on the hidden overlay.
	testing.expect(t, move(&p, .Down))
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect(t, !is_overlay_visible(&p))

	// Invalid screen scale (0.0) is sanitized consistently in show_on_screen and refresh.
	zero_scale_scr := overlay.Screen{frame = {0, 0, 1440, 900}, visible = {0, 25, 1440, 805}, scale = 0.0}
	placed_zero, zero_err := show_on_screen(&p, {200, 200, 2, 18}, zero_scale_scr, 1001)
	testing.expect_value(t, zero_err, Error.None)
	testing.expect_value(t, placed_zero.screen.scale, 1.0)
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect(t, !is_overlay_visible(&p))

	// Resizing rows via set_rows followed by refresh re-places the frame to match the new layout.
	short_wide := [2]Row{
		{text = "東京都千代田区丸の内一丁目", annotation = "長い注釈テスト"},
		{text = "京都府京都市左京区", annotation = "地名"},
	}
	placed_big, big_err := show_on_screen(&p, {1300, 790, 2, 18}, screens[0], 1001)
	testing.expect_value(t, big_err, Error.None)
	big_lay := current_layout(&p)
	testing.expect_value(t, placed_big.frame.w, big_lay.width)
	testing.expect_value(t, placed_big.frame.h, big_lay.height)

	testing.expect_value(t, set_rows(&p, short_wide[:], 0), Error.None)
	small_lay := current_layout(&p)
	testing.expect(t, small_lay.width > big_lay.width && small_lay.height < big_lay.height)
	testing.expect_value(t, refresh(&p), Error.None)
	resized_frame := last_frame(&p)
	testing.expect_value(t, resized_frame.w, small_lay.width)
	testing.expect_value(t, resized_frame.h, small_lay.height)
	testing.expect(t, rect_inside(resized_frame, screens[0].visible))
	testing.expect(t, !is_overlay_visible(&p))

	// Restore 16 sample rows for pointer callback checks below.
	testing.expect_value(t, set_rows(&p, rows[:], 0), Error.None)
	testing.expect_value(t, refresh(&p), Error.None)

	// Pointer callbacks route through row_at / hover cleanly.
	lay := current_layout(&p)
	st := state_of(&p)
	overlay_pointer_move(rawptr(st), f64(lay.row_rects[3].left) + 20, f64(lay.row_rects[3].top) + 12)
	testing.expect_value(t, log.hovers, 1)
	testing.expect_value(t, log.hovered, 3)
	testing.expect_value(t, focused(&p), 3)

	overlay_pointer_down(rawptr(st), f64(lay.row_rects[5].left) + 20, f64(lay.row_rects[5].top) + 12)
	testing.expect_value(t, log.clicks, 1)
	testing.expect_value(t, log.clicked, 5)
	testing.expect_value(t, focused(&p), 5)

	// Live display show() and show_cocoa() also stay hidden when unattended = true.
	if scr, has_scr := overlay.screen_at(100, 100); has_scr {
		_, serr := show(&p, {100, 100, 2, 18}, 1001)
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, last_level(&p), i32(1001))
		testing.expect_value(t, last_draw_error(&p), Error.None)
		testing.expect(t, !is_overlay_visible(&p))

		cocoa_caret := overlay.to_cocoa(Rect{120, 140, 2, 18}, scr.frame.h)
		_, cerr := show_cocoa(&p, cocoa_caret, 1005)
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, last_level(&p), i32(1005))
		testing.expect(t, !is_overlay_visible(&p))
		testing.expect(t, hover_at(&p, f64(lay.row_rects[4].left) + 20, f64(lay.row_rects[4].top) + 12))
		testing.expect_value(t, log.hovers, 2)
		testing.expect_value(t, log.hovered, 4)
		testing.expect_value(t, focused(&p), 4)
		testing.expect(t, click_at(&p, f64(lay.row_rects[2].left) + 20, f64(lay.row_rects[2].top) + 12))
		testing.expect_value(t, log.clicks, 2)
		testing.expect_value(t, log.clicked, 2)
		testing.expect_value(t, focused(&p), 2)
	}

	hide(&p)
	testing.expect(t, !is_open(&p))
	testing.expect(t, !is_overlay_visible(&p))

	// Failing Odin allocator on init and set_rows leaves state consistent and leaks nothing.
	failing_proc :: proc(
		_: rawptr, _: mem.Allocator_Mode, _: int, _: int, _: rawptr, _: int, _: runtime.Source_Code_Location,
	) -> ([]byte, mem.Allocator_Error) {
		return nil, .Out_Of_Memory
	}
	bad_alloc := mem.Allocator{procedure = failing_proc}
	bad_p: Panel
	testing.expect_value(t, init(&bad_p, Config{unattended = true}, bad_alloc), Error.Out_Of_Memory)
	testing.expect(t, bad_p.state == nil)

	// Mid-flight OOM during set_rows preserves previous rows and cursor with zero leaks.
	Gate :: struct {
		backing: mem.Allocator,
		fail:    bool,
	}
	gate_proc :: proc(
		data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_mem: rawptr, old_size: int, loc: runtime.Source_Code_Location,
	) -> ([]byte, mem.Allocator_Error) {
		g := (^Gate)(data)
		if g.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
			return nil, .Out_Of_Memory
		}
		return g.backing.procedure(g.backing.data, mode, size, alignment, old_mem, old_size, loc)
	}
	gate := Gate{backing = context.allocator, fail = false}
	gated_alloc := mem.Allocator{procedure = gate_proc, data = &gate}
	gp: Panel
	testing.expect_value(t, init(&gp, Config{unattended = true}, gated_alloc), Error.None)
	defer destroy(&gp)
	testing.expect_value(t, set_rows(&gp, rows[:4], 2), Error.None)
	gate.fail = true
	testing.expect_value(t, set_rows(&gp, rows[:], 0), Error.Out_Of_Memory)
	gate.fail = false
	testing.expect_value(t, row_count(&gp), 4)
	testing.expect_value(t, focused(&gp), 2)
	fr, frok := focused_row(&gp)
	testing.expect(t, frok && fr.text == rows[2].text)

	// Nil / uninitialized safety.
	testing.expect_value(t, init(nil, {}), Error.Nil_Panel)
	testing.expect_value(t, set_rows(&bad_p, rows[:]), Error.Not_Initialized)
	testing.expect_value(t, refresh(&bad_p), Error.Not_Initialized)
	destroy(&bad_p)

	destroy(&p)
	testing.expect(t, p.state == nil)
	destroy(&p) // idempotent
}

// LP15 (panel side): Page number must reflect the visible viewport rows after wheel scroll,
// Down/Up moves, and Page_Down/Page_Up, including partial final pages and disabled rows.
@(test)
test_l4_lp15_page_number_fits_visible_rows_after_scroll_and_moves :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	// 18 rows (exact 2 pages): cursor stays at 0 while wheel-scrolling down 9 rows to rows 10..18.
	rows18: [18]Row
	for i in 0 ..< 18 {
		rows18[i] = Row{text = "候補"}
	}
	testing.expect_value(t, set_rows(&p, rows18[:], 0), Error.None)
	testing.expect_value(t, current_page(&p).page, 1)
	testing.expect_value(t, current_page(&p).total_pages, 2)

	// Scroll down 9 rows: visible rows are now indices 9..17 (page 2/2), even though cursor == 0!
	testing.expect(t, scroll(&p, ROW_HEIGHT * 9.0))
	pi := current_page(&p)
	testing.expect_value(t, pi.first_visible, 9)
	testing.expect_value(t, pi.visible_count, 9)
	testing.expect_value(t, pi.cursor, 0)
	testing.expect_value(t, pi.page, 2)
	testing.expect_value(t, pi.total_pages, 2)

	// Digit 1 and click on slot 0 both hit index 9.
	d1, ok1 := digit_row(&p, 1)
	testing.expect(t, ok1 && d1 == 9)
	lay := current_layout(&p)
	testing.expect_value(t, row_at(&p, f64(lay.row_rects[0].left) + 10, f64(lay.row_rects[0].top) + 10), 9)

	// Move cursor to last row (17), then wheel-scroll back to top (rows 0..8): page must be 1/2!
	testing.expect(t, select_index(&p, 17))
	testing.expect_value(t, current_page(&p).page, 2)
	testing.expect(t, scroll(&p, -ROW_HEIGHT * 9.0))
	pi_top := current_page(&p)
	testing.expect_value(t, pi_top.first_visible, 0)
	testing.expect_value(t, pi_top.cursor, 17)
	testing.expect_value(t, pi_top.page, 1)

	// Partial final page (16 rows, 2 pages): Page_Down reaches bottom (indices 7..15) -> page 2/2;
	// 9 Downs from 0 reaches indices 1..9 (8 rows from page 1) -> page 1/2, digit 1 -> index 1.
	rows16 := make_sample_candidates()
	testing.expect_value(t, set_rows(&p, rows16[:], 0), Error.None)
	for _ in 0 ..< 9 {
		testing.expect(t, move(&p, .Down))
	}
	pi9 := current_page(&p)
	testing.expect_value(t, pi9.cursor, 9)
	testing.expect_value(t, pi9.first_visible, 1)
	testing.expect_value(t, pi9.page, 1)
	d1_after9, ok_after9 := digit_row(&p, 1)
	testing.expect(t, ok_after9 && d1_after9 == 1)

	// Partial final page with disabled rows: disabled slots refuse digit_row & row_at while
	// enabled slots agree between lay.row_indices, digit_row, row_at, and page_info after Page_Down and scroll.
	rows_dis := make_sample_candidates()
	rows_dis[1].disabled = true
	rows_dis[10].disabled = true
	testing.expect_value(t, set_rows(&p, rows_dis[:], 0), Error.None)
	testing.expect(t, move(&p, .Page_Down))
	pi_pd := current_page(&p)
	testing.expect_value(t, pi_pd.page, 2)
	testing.expect_value(t, pi_pd.first_visible, 7)
	lay_pd := current_layout(&p)
	for s in 0 ..< lay_pd.visible_count {
		idx := lay_pd.row_indices[s]
		dr, drok := digit_row(&p, s + 1)
		hit := row_at(&p, f64(lay_pd.row_rects[s].left) + 12, f64(lay_pd.row_rects[s].top) + 12)
		if rows_dis[idx].disabled {
			testing.expect(t, !drok)
			testing.expect_value(t, hit, -1)
		} else {
			testing.expect(t, drok && dr == idx)
			testing.expect_value(t, hit, idx)
		}
	}
}

@(test)
test_s10_findings_progress_and_status_panel :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	screen := overlay.Screen{
		frame   = {0, 0, 1440, 900},
		visible = {0, 25, 1440, 875},
		scale   = 2.0,
	}
	anchor := overlay.Rect{200, 300, 10, 20}

	// 1. Status-only progress / no-model panel renders cleanly and exposes current_status & current_hint.
	testing.expect_value(t, set_rows(&p, nil, -1, "確認中 2/10区間…", "Esc: 中止"), Error.None)
	testing.expect_value(t, row_count(&p), 0)
	testing.expect_value(t, current_status(&p), "確認中 2/10区間…")
	testing.expect_value(t, current_hint(&p), "Esc: 中止")
	_, err_show := show_on_screen(&p, anchor, screen, 101)
	testing.expect_value(t, err_show, Error.None)
	testing.expect(t, is_open(&p))
	testing.expect(t, is_overlay_presented(&p))
	testing.expect(t, !is_overlay_visible(&p)) // unattended keeps panel hidden

	// 2. Transition from status-only progress to findings rows via set_rows + refresh resizes cleanly.
	finding_rows := [2]Row{
		{text = "厚い → 暑い  （日差しが…・中）", annotation = "確度 中 1/4"},
		{text = "講演 → 公園  （ぶって…・の芝生）", annotation = "確度 高 1/4"},
	}
	hint_str := "Return:適用  a:自動適用  z:元に戻す  Esc:閉じる"
	testing.expect_value(t, set_rows(&p, finding_rows[:], 0, "2件の候補（2/2区間を確認）", hint_str), Error.None)
	testing.expect_value(t, row_count(&p), 2)
	testing.expect_value(t, focused(&p), 0)
	testing.expect_value(t, current_status(&p), "2件の候補（2/2区間を確認）")
	testing.expect_value(t, current_hint(&p), hint_str)
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect(t, last_frame(&p).h > 50.0)
	testing.expect(t, !is_overlay_visible(&p))
}

@(private = "file")
rects_overlap :: proc(a, b: ui.Rect) -> bool {
	if a.width <= 0 || a.height <= 0 || b.width <= 0 || b.height <= 0 {
		return false
	}
	return a.left < b.left + b.width - 0.5 &&
		b.left < a.left + a.width - 0.5 &&
		a.top < b.top + b.height - 0.5 &&
		b.top < a.top + a.height - 0.5
}

@(private = "file")
verify_all_glyphs_present :: proc(t: ^testing.T, sample: string, size_pt: f64) {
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
	testing.expectf(t, n_runs > 0, "no CT runs produced for %q", sample)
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
			testing.expectf(t, glyph_buf[gi] != 0, "missing glyph (.notdef) at run %d glyph %d for %q", ri, gi, sample)
		}
	}
}

// U1: Verify panel width, ellipsis truncation, zero overlap, 3-digit counts, and CoreText glyph
// presence across every width the panel supports (MIN_PANEL_WIDTH..=MAX_PANEL_WIDTH).
@(test)
test_u1_panel_widths_truncation_3digit_counts_and_glyphs :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	hint_str := "Return:適用  a:自動適用  z:元に戻す  Esc:閉じる"
	long_statuses := [?]string{
		"1件の候補（2/2区間を確認）",
		"確認中 123/456区間…",
		"未完了: 128件の候補（123/456区間を確認、100区間一部、234件失敗、111区間上限超過）",
		"候補123の置換に失敗（置換範囲が反映されませんでした）",
		"候補123の復元に失敗（文章が変更されたか読み取りに失敗）",
		"確度の高い候補がないため自動適用しません",
		"モデルがないため確認できません",
	}

	// Build 999 rows so 3-digit page numbers (111/111) and long Japanese rows are exercised together.
	rows_big := make([]Row, 999)
	defer delete(rows_big)
	for i in 0 ..< len(rows_big) {
		switch i % 4 {
		case 0:
			rows_big[i] = Row{
				text       = "東京都千代田区丸の内一丁目 → 東京都千代田区大手町一丁目  （…駅前・付近…）",
				annotation = "確度 高 12/12",
			}
		case 1:
			rows_big[i] = Row{
				text       = "科学技術 → 化学技術  （…研究・分野…）",
				annotation = "確度 中 1/4",
			}
		case 2:
			rows_big[i] = Row{
				text       = "講演 → 公園  （…春の・芝生…）",
				annotation = "適用済み",
			}
		case 3:
			rows_big[i] = Row{
				text       = "厚い → 暑い  （…夏の日差しが・中…）",
				annotation = "スキップ",
			}
		}
	}

	widths := [?]f64{MIN_PANEL_WIDTH, 260.0, 300.0, 320.0, 360.0, 400.0, MAX_PANEL_WIDTH}

	// Verify font measurement helper for each panel font size.
	fonts: [5]gtext.Font
	font_sizes := [5]f64{NUM_FONT_PT, TEXT_FONT_PT, ANNO_FONT_PT, FOOTER_FONT_PT, HINT_FONT_PT}
	for sz, fi in font_sizes {
		testing.expect_value(t, gtext.font_init(&fonts[fi], "", sz), gtext.Error.None)
	}
	defer {
		for fi in 0 ..< len(fonts) {
			gtext.font_destroy(&fonts[fi])
		}
	}
	font_for_size :: proc(fonts: ^[5]gtext.Font, sizes: [5]f64, pt: f64) -> ^gtext.Font {
		for s, i in sizes {
			if abs(s - pt) < 0.01 {
				return &fonts[i]
			}
		}
		return &fonts[1]
	}

	// 1. Check 3-digit page mark "999/999" fits strictly inside PAGE_MARK_WIDTH at FOOTER_FONT_PT.
	pm_buf: [32]u8
	pm999 := format_page_mark(pm_buf[:], Page_Info{page = 999, total_pages = 999})
	testing.expect_value(t, pm999, "999/999")
	m999, m999_err := gtext.font_measure(&fonts[3], pm999)
	testing.expect_value(t, m999_err, gtext.Error.None)
	testing.expectf(t, m999.advance <= PAGE_MARK_WIDTH - 4.0, "999/999 advance %.1f exceeds PAGE_MARK_WIDTH-4 %.1f", m999.advance, PAGE_MARK_WIDTH - 4.0)

	// 2. Check every supported width with long status + 3-digit page mark + hint line.
	saw_ellipsis_at_min := false
	for status_str in long_statuses {
		testing.expect_value(t, set_rows(&p, rows_big, 998, status_str, hint_str), Error.None)
		pi := current_page(&p)
		testing.expect_value(t, pi.page, 111)
		testing.expect_value(t, pi.total_pages, 111)

		for w in widths {
			test_set_width_override(&p, w)
			labels: [MAX_SCENE_LABELS]paint.Label
			n := test_build_labels(&p, &labels)
			testing.expect(t, n > 0)

			// (a) No two rendered label clips overlap.
			for i in 0 ..< n {
				for j in i + 1 ..< n {
					testing.expectf(
						t,
						!rects_overlap(labels[i].clip, labels[j].clip),
						"width %.0f: overlap between %q (%v) and %q (%v)",
						w, labels[i].text, labels[i].clip, labels[j].text, labels[j].clip,
					)
				}
			}

			// (b) Every rendered label fits inside its clip width (never cut mid-glyph without ellipsis).
			for i in 0 ..< n {
				lbl := labels[i]
				fnt := font_for_size(&fonts, font_sizes, lbl.size_pt)
				m, merr := gtext.font_measure(fnt, lbl.text)
				testing.expect_value(t, merr, gtext.Error.None)
				right_edge := lbl.baseline.x + m.advance
				clip_right := f64(lbl.clip.left + lbl.clip.width)
				testing.expectf(
					t,
					right_edge <= clip_right + 0.5,
					"width %.0f: label %q right edge %.1f > clip right %.1f",
					w, lbl.text, right_edge, clip_right,
				)
				if w == MIN_PANEL_WIDTH && strings.has_suffix(lbl.text, "…") {
					saw_ellipsis_at_min = true
				}
			}
		}
	}
	testing.expect(t, saw_ellipsis_at_min, "long Japanese text truncated with ellipsis at MIN_PANEL_WIDTH")

	// 3. Verify that at natural panel width (no override), hint line and status render cleanly at 1x & 2x.
	test_set_width_override(&p, 0)
	testing.expect_value(t, set_rows(&p, rows_big[:3], 0, "1件の候補（2/2区間を確認）", hint_str), Error.None)
	for scale in ([2]f64{1.0, 2.0}) {
		px, rerr := render(&p, scale)
		testing.expect_value(t, rerr, Error.None)
		if rerr == .None {
			paint.release(&px)
		}
	}

	// 4. Verify CoreText glyph presence (zero .notdef) for all Japanese panel, menu, and correction texts.
	glyph_samples := [?]string{
		hint_str,
		"Esc: 中止",
		"Esc: 閉じる",
		"1件の候補（2/2区間を確認）",
		"確認を中断（1/2区間を確認）",
		"中断: 1件の候補（1/2区間を確認）",
		"修正候補なし（0文字を除外）",
		"未完了: 候補なし（1/2区間を確認、1区間一部、1件失敗、1区間上限超過）",
		"未完了: 128件の候補（123/456区間を確認、100区間一部、234件失敗、111区間上限超過）",
		"確度 高",
		"確度 中",
		"確度 低",
		"適用済み",
		"スキップ",
		"確認中 12/34区間…",
		"辞書がないため確認できません",
		"このアプリでは文書を読み取れません",
		"選択範囲を安全に読み取れませんでした",
		"モデルがないため確認できません",
		"選択範囲が2,000文字を超えています",
		"確認を開始できませんでした",
		"確度の高い候補がないため自動適用しません",
		"未適用の自動適用候補はありません",
		"候補123の置換に失敗（置換範囲が反映されませんでした）",
		"候補123の復元に失敗（文章が変更されたか読み取りに失敗）",
		"候補番号が無効 メモリ不足 位置の更新に失敗 完了 文書アクセス不可 範囲が無効 置換前の読み取りに失敗 元の文章が変更されました 挿入に失敗 置換後の確認に失敗 置換に失敗",
		"Konbu",
		"辞書を読み込めません（かな入力のみ）",
		"設定ファイルが破損（既定値を使用）",
		"設定の context_range が無効（40を使用）",
		"日本語 – ローマ字",
		"日本語 – かな",
		"英数",
		"ライブ変換",
		"変換を確定",
		"選択範囲をチェック",
		"文章をチェック…",
		"設定…",
		"モデル: オフ（辞書のみ）",
		"モデル: 未導入（辞書のみ）",
		"モデル: 利用不可（辞書のみ）",
		"モデル: 読み込み中…",
		"モデル: 準備完了",
		"モデル: genmai-90M 未導入（辞書のみ）",
		"モデル: genmai-90M 利用不可（辞書のみ）",
		"モデル: genmai-90M（読み込み中）",
		"モデル: genmai-90M（準備完了）",
		"ひらがな カタカナ 半角カナ 全角英数 半角英数 漢数字 記号 単漢字",
	}
	for s in glyph_samples {
		verify_all_glyphs_present(t, s, TEXT_FONT_PT)
		verify_all_glyphs_present(t, s, FOOTER_FONT_PT)
	}
}

@(test)
test_parallel_columns :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)
	testing.expect_value(t, set_rows(&p, {{text = "橋"}, {text = "箸"}}, 0, "はし", "← → 単語"), Error.None)
	cols := Columns{count = 3, focus = 1}
	put_preview(&cols,0,0,"川")
	put_preview(&cols,2,0,"渡る")
	set_columns(&p,&cols)
	l := current_layout(&p)
	testing.expect_value(t, row_at(&p, 10, 14), -1)
	testing.expect_value(t, row_at(&p, l.list_box.x+20, 14), 0)
	pixels, err := render(&p, 2)
	testing.expect_value(t, err, Error.None)
	if err != .None do return
	defer paint.release(&pixels)
	positions := [2]f32{8, f32(l.list_box.x+l.list_box.w)+8}
	for x in positions {
		_, ink, _ := sample_region(pixels, ui.Rect{x, LIST_PAD_Y, SIDE_WIDTH-16, ROW_HEIGHT}, 2, bgra_of(COLOR_BG), 60)
		testing.expect(t, ink > 20, "neighbor candidate must be visible in the rendered frame")
	}
}

@(test)
test_panel_skips_unchanged_present_and_reuses_trunc_cache :: proc(t: ^testing.T) {
	p: Panel
	testing.expect_value(t, init(&p, Config{unattended = true}), Error.None)
	defer destroy(&p)

	rows := make_sample_candidates()
	testing.expect_value(t, set_rows(&p, rows[:], 0, "状態", "ヒント"), Error.None)

	screen := overlay.Screen{
		frame   = {0, 0, 1440, 900},
		visible = {0, 25, 1440, 805},
		scale   = 2.0,
	}
	anchor := overlay.Rect{200, 200, 2, 18}
	_, err := show_on_screen(&p, anchor, screen, 1001)
	testing.expect_value(t, err, Error.None)
	st := state_of(&p)
	testing.expect(t, st != nil && st.trunc_valid)
	gen1 := st.generation

	// No-op refresh skips redundant Metal capture and overlay upload.
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect_value(t, st.generation, gen1)
	testing.expect(t, !is_overlay_visible(&p))

	// Moving focus redraws while reusing the cached label truncations.
	testing.expect(t, move(&p, .Down))
	testing.expect_value(t, refresh(&p), Error.None)
	testing.expect_value(t, st.generation, gen1 + 1)
	testing.expect(t, st.trunc_valid && st.trunc_rev == st.content_rev)

	// Re-showing after hide must redraw even though cursor and content did not change.
	hide(&p)
	_, err2 := show_on_screen(&p, anchor, screen, 1001)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, st.generation, gen1 + 2)
}

// Pure table test for multi-line range-check selection placement (TASK.md Part B.1-B.3):
// verifies exact placement priority (below last line -> above first line -> side with most room
// -> bottom edge keeping focused finding visible), focus-move stability, multi-screen & Cocoa
// coordinates, large fonts, implausible client rect fallbacks, and zero overlap with the
// selection whenever any free place exists.
@(test)
test_place_for_selection_table :: proc(t: ^testing.T) {
	primary_h := 900.0
	screens := [?]overlay.Screen{
		overlay.screen_from_cocoa({0, 0, 1440, 900}, {0, 70, 1440, 805}, 2.0, primary_h),       // 0: primary (vis y: 25..830)
		overlay.screen_from_cocoa({0, 900, 1920, 1080}, {0, 900, 1920, 1055}, 1.0, primary_h),  // 1: above primary (y: -1080..0)
		overlay.screen_from_cocoa({-1280, 100, 1280, 800}, {-1280, 100, 1280, 775}, 2.0, primary_h), // 2: left of primary (x: -1280..0)
		overlay.screen_from_cocoa({0, -1080, 1920, 1080}, {0, -1080, 1920, 1055}, 2.0, primary_h),   // 3: below primary (y: 900..1980)
	}

	has_free_nonoverlapping_spot :: proc(sel_box: overlay.Rect, size: [2]f64, vis: overlay.Rect) -> bool {
		lo_x := vis.x + PLACEMENT_INSET
		hi_x := vis.x + vis.w - PLACEMENT_INSET
		lo_y := vis.y + PLACEMENT_INSET
		hi_y := vis.y + vis.h - PLACEMENT_INSET
		if hi_x - lo_x < size.x || hi_y - lo_y < size.y {
			return false
		}
		below_fits := sel_box.y + sel_box.h + PLACEMENT_GAP + size.y <= hi_y
		above_fits := sel_box.y - PLACEMENT_GAP - size.y >= lo_y
		right_fits := sel_box.x + sel_box.w + PLACEMENT_GAP + size.x <= hi_x
		left_fits := sel_box.x - PLACEMENT_GAP - size.x >= lo_x
		return below_fits || above_fits || right_fits || left_fits
	}

	Case :: struct {
		name:              string,
		sel:               Selection_Placement,
		size:              [2]f64,
		expect_screen:     int,
		expect_side:       popup.Side,
		check_side:        bool,
		expect_keep_prev:  bool,
		expect_avoid_focus: bool,
		check_left_at_first: bool,
		expect_sel_box:    overlay.Rect,
		has_sel_box:       bool,
	}

	panel_sz := [2]f64{320, 180}
	cases := [?]Case{
		{
			name = "single-line mid screen places below at start",
			sel = Selection_Placement{
				first = {300, 200, 14, 20}, last = {480, 200, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			check_left_at_first = true,
			expect_sel_box = {300, 200, 194, 20}, has_sel_box = true,
		},
		{
			name = "two-line wrapped selection places below line 2, left at line 1 start",
			sel = Selection_Placement{
				first = {260, 200, 14, 20}, last = {140, 226, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			check_left_at_first = true,
			expect_sel_box = {140, 200, 134, 46}, has_sel_box = true,
		},
		{
			name = "two-line selection near bottom flips above line 1",
			sel = Selection_Placement{
				first = {260, 680, 14, 20}, last = {400, 710, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Above, check_side = true,
			check_left_at_first = true,
			expect_sel_box = {260, 680, 154, 50}, has_sel_box = true,
		},
		{
			name = "long tall selection with more room on right picks right side",
			sel = Selection_Placement{
				first = {200, 100, 14, 20}, last = {500, 720, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Right, check_side = true,
			expect_sel_box = {200, 100, 314, 640}, has_sel_box = true,
		},
		{
			name = "long tall selection with more room on left picks left side",
			sel = Selection_Placement{
				first = {800, 100, 14, 20}, last = {1300, 720, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Left, check_side = true,
			expect_sel_box = {800, 100, 514, 640}, has_sel_box = true,
		},
		{
			name = "full-screen selection with focus near top places at bottom edge",
			sel = Selection_Placement{
				first = {40, 60, 14, 20}, last = {1380, 760, 14, 20}, has_last = true,
				focus = {120, 150, 60, 20}, has_focus = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			expect_avoid_focus = true,
		},
		{
			name = "full-screen selection with focus near bottom avoids covering focus",
			sel = Selection_Placement{
				first = {40, 60, 14, 20}, last = {1380, 760, 14, 20}, has_last = true,
				focus = {100, 720, 60, 20}, has_focus = true,
			},
			size = panel_sz, expect_screen = 0,
			expect_avoid_focus = true,
		},
		{
			name = "large font 72pt two-line selection clears full tall line height",
			sel = Selection_Placement{
				first = {200, 120, 48, 84}, last = {300, 220, 48, 84}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			check_left_at_first = true,
			expect_sel_box = {200, 120, 148, 184}, has_sel_box = true,
		},
		{
			name = "large font 120pt near bottom flips cleanly above first line",
			sel = Selection_Placement{
				first = {200, 560, 60, 120}, last = {320, 690, 60, 120}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Above, check_side = true,
			expect_sel_box = {200, 560, 180, 250}, has_sel_box = true,
		},
		{
			name = "upper screen (negative y) places below line 2 inside upper visible frame",
			sel = Selection_Placement{
				first = {400, -900, 14, 20}, last = {200, -860, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 1, expect_side = .Below, check_side = true,
			check_left_at_first = true,
			expect_sel_box = {200, -900, 214, 60}, has_sel_box = true,
		},
		{
			name = "left screen (negative x) near bottom flips above line 1",
			sel = Selection_Placement{
				first = {-1000, 640, 14, 20}, last = {-800, 680, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 2, expect_side = .Above, check_side = true,
			expect_sel_box = {-1000, 640, 214, 60}, has_sel_box = true,
		},
		{
			name = "lower screen (y >= primary_h) places below line 2",
			sel = Selection_Placement{
				first = {300, 1100, 14, 20}, last = {500, 1140, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 3, expect_side = .Below, check_side = true,
			expect_sel_box = {300, 1100, 214, 60}, has_sel_box = true,
		},
		{
			name = "implausible empty last rect falls back to first rect",
			sel = Selection_Placement{
				first = {300, 200, 14, 20}, last = {0, 0, 0, 0}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			expect_sel_box = {300, 200, 14, 20}, has_sel_box = true,
		},
		{
			name = "implausible inverted last rect above first falls back to first rect",
			sel = Selection_Placement{
				first = {300, 400, 14, 20}, last = {300, 200, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			expect_sel_box = {300, 400, 14, 20}, has_sel_box = true,
		},
		{
			name = "implausible off-screen/huge last rect falls back to first rect",
			sel = Selection_Placement{
				first = {300, 200, 14, 20}, last = {99999, 200, 14, 2000}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			expect_sel_box = {300, 200, 14, 20}, has_sel_box = true,
		},
		{
			name = "implausible NaN last rect falls back to first rect",
			sel = Selection_Placement{
				first = {300, 200, 14, 20}, last = {math.nan_f64(), 220, 14, 20}, has_last = true,
			},
			size = panel_sz, expect_screen = 0, expect_side = .Below, check_side = true,
			expect_sel_box = {300, 200, 14, 20}, has_sel_box = true,
		},
		{
			name = "both rects empty falls back to today's place_among_screens",
			sel = Selection_Placement{
				first = {0, 0, 0, 0}, last = {0, 0, 0, 0}, has_last = true,
			},
			size = panel_sz, expect_screen = 0,
		},
		{
			name = "focus move keeps prev_frame when new focus is not covered",
			sel = Selection_Placement{
				first = {40, 60, 14, 20}, last = {1380, 760, 14, 20}, has_last = true,
				focus = {200, 220, 60, 20}, has_focus = true,
				prev_frame = {40, 642, 320, 180}, has_prev_frame = true,
			},
			size = panel_sz, expect_screen = 0,
			expect_keep_prev = true, expect_avoid_focus = true,
		},
		{
			name = "focus move repositions prev_frame when it would cover new focus",
			sel = Selection_Placement{
				first = {40, 60, 14, 20}, last = {1380, 760, 14, 20}, has_last = true,
				focus = {120, 700, 60, 20}, has_focus = true,
				prev_frame = {40, 642, 320, 180}, has_prev_frame = true,
			},
			size = panel_sz, expect_screen = 0,
			expect_keep_prev = false, expect_avoid_focus = true,
		},
	}

	for tc in cases {
		res, ok := place_for_selection(tc.sel, tc.size, screens[:])
		testing.expectf(t, ok, "case %q: placement failed", tc.name)
		if !ok {
			continue
		}
		want_scr := screens[tc.expect_screen]
		testing.expectf(t, res.screen.frame == want_scr.frame, "case %q: got screen %v want %v", tc.name, res.screen.frame, want_scr.frame)
		testing.expectf(t, rect_inside(res.frame, want_scr.visible), "case %q: frame %v escaped visible %v", tc.name, res.frame, want_scr.visible)
		if tc.check_side {
			testing.expectf(t, res.side == tc.expect_side, "case %q: got side %v want %v (frame=%v)", tc.name, res.side, tc.expect_side, res.frame)
		}
		if tc.check_left_at_first {
			testing.expectf(t, abs(res.frame.x - tc.sel.first.x) <= 1.0, "case %q: left edge %.1f != first.x %.1f", tc.name, res.frame.x, tc.sel.first.x)
		}
		if tc.expect_keep_prev {
			testing.expectf(t, res.frame == tc.sel.prev_frame, "case %q: expected prev_frame %v kept, got %v", tc.name, tc.sel.prev_frame, res.frame)
		} else if tc.sel.has_prev_frame {
			testing.expectf(t, res.frame != tc.sel.prev_frame, "case %q: expected panel to move off covered focus", tc.name)
		}
		if tc.expect_avoid_focus && tc.sel.has_focus {
			testing.expectf(t, !rect_overlaps_target(res.frame, tc.sel.focus), "case %q: frame %v overlaps focus %v", tc.name, res.frame, tc.sel.focus)
		}
		if tc.has_sel_box && has_free_nonoverlapping_spot(tc.expect_sel_box, tc.size, want_scr.visible) {
			testing.expectf(
				t,
				!rect_overlaps_target(res.frame, tc.expect_sel_box),
				"case %q: frame %v overlaps selection %v despite free space",
				tc.name, res.frame, tc.expect_sel_box,
			)
		}
	}

	// Verify Cocoa-coordinate wrapper converts two-line selection (line 1 y=680, line 2 y=640 in Cocoa y-up)
	// and places the panel cleanly below line 2 in top-left coords.
	cocoa_sel := Selection_Placement{
		first    = {260, 680, 14, 20}, // top-left y = 900 - 700 = 200
		last     = {140, 640, 14, 20}, // top-left y = 900 - 660 = 240, bottom = 260
		has_last = true,
	}
	cres, cok := place_for_selection_from_cocoa(cocoa_sel, panel_sz, primary_h, screens[:])
	testing.expect(t, cok)
	testing.expect_value(t, cres.side, popup.Side.Below)
	testing.expect(t, cres.frame.y >= 260.0 + PLACEMENT_GAP - 1e-6)
	testing.expect(t, abs(cres.frame.x - 260.0) <= 1.0)
}

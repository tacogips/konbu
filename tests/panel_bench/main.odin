#+build darwin
package main

// Measures cold (first) and repeated drawing times for konbu's candidate panel at scale 1 and 2
// with the overlay panel kept hidden (unattended = true). Built and run with `-o:speed`.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:time"
import overlay "gekko:overlay"
import paint "gekko:scene_paint"
import panel "konbu:panel"

REPEATS :: 50

make_rows :: proc() -> [16]panel.Row {
	return [16]panel.Row{
		{text = "東京", annotation = "地名"},
		{text = "特許", annotation = "名詞"},
		{text = "変換", annotation = "動詞"},
		{text = "漢字", annotation = "名詞"},
		{text = "仮名", annotation = "名詞"},
		{text = "候補", annotation = "名詞"},
		{text = "画面", annotation = "名詞"},
		{text = "表示", annotation = "名詞"},
		{text = "速度", annotation = "名詞"},
		{text = "確認", annotation = "次頁"},
		{text = "選択"},
		{text = "修正"},
		{text = "文章"},
		{text = "入力"},
		{text = "辞書"},
		{text = "設定"},
	}
}

measure_render :: proc(scale: f64) -> (first_ms, p50_ms, p95_ms, mean_ms: f64, pw, ph: int, ok: bool) {
	p: panel.Panel
	if panel.init(&p, panel.Config{unattended = true}) != .None {
		return
	}
	defer panel.destroy(&p)
	rows := make_rows()
	if panel.set_rows(&p, rows[:], 0) != .None {
		return
	}

	t0 := time.tick_now()
	px, err := panel.render(&p, scale)
	first_ms = time.duration_milliseconds(time.tick_since(t0))
	if err != .None {
		return
	}
	pw, ph = px.width, px.height
	paint.release(&px)

	times: [REPEATS]f64
	sum := 0.0
	for i in 0 ..< REPEATS {
		_ = panel.move(&p, .Down)
		s0 := time.tick_now()
		px_i, err_i := panel.render(&p, scale)
		dt := time.duration_milliseconds(time.tick_since(s0))
		if err_i != .None {
			return
		}
		paint.release(&px_i)
		times[i] = dt
		sum += dt
	}
	slice.sort(times[:])
	p50_ms = times[REPEATS / 2]
	p95_ms = times[(REPEATS * 95) / 100]
	mean_ms = sum / f64(REPEATS)
	ok = true
	return
}

measure_show :: proc(scale: f64) -> (first_ms, p50_ms, p95_ms, mean_ms: f64, ok: bool) {
	p: panel.Panel
	if panel.init(&p, panel.Config{unattended = true}) != .None {
		return
	}
	defer panel.destroy(&p)
	rows := make_rows()
	if panel.set_rows(&p, rows[:], 0) != .None {
		return
	}
	screen := overlay.Screen{
		frame   = {0, 0, 1440, 900},
		visible = {0, 25, 1440, 805},
		scale   = scale,
	}
	anchor := overlay.Rect{240, 200, 2, 18}

	t0 := time.tick_now()
	_, err := panel.show_on_screen(&p, anchor, screen, 1001)
	first_ms = time.duration_milliseconds(time.tick_since(t0))
	if err != .None || panel.is_overlay_visible(&p) {
		return
	}

	times: [REPEATS]f64
	sum := 0.0
	for i in 0 ..< REPEATS {
		_ = panel.move(&p, .Down)
		s0 := time.tick_now()
		err_i := panel.refresh(&p)
		dt := time.duration_milliseconds(time.tick_since(s0))
		if err_i != .None || panel.is_overlay_visible(&p) {
			return
		}
		times[i] = dt
		sum += dt
	}
	slice.sort(times[:])
	p50_ms = times[REPEATS / 2]
	p95_ms = times[(REPEATS * 95) / 100]
	mean_ms = sum / f64(REPEATS)
	ok = true
	return
}

main :: proc() {
	scales_all := [2]f64{1.0, 2.0}
	scales := scales_all[:]
	if len(os.args) >= 2 {
		if os.args[1] == "1" {
			scales = scales_all[0:1]
		} else if os.args[1] == "2" {
			scales = scales_all[1:2]
		}
	}
	for scale in scales {
		f, p50, p95, mean, pw, ph, ok := measure_render(scale)
		if !ok {
			fmt.eprintfln("render benchmark failed at scale %.0f", scale)
			os.exit(1)
		}
		fmt.printfln("render scale=%.0f pixels=%dx%d first_ms=%.3f repeat_p50_ms=%.3f repeat_p95_ms=%.3f repeat_mean_ms=%.3f (n=%d)",
			scale, pw, ph, f, p50, p95, mean, REPEATS)

		sf, sp50, sp95, smean, sok := measure_show(scale)
		if !sok {
			fmt.eprintfln("show+overlay benchmark failed at scale %.0f", scale)
			os.exit(1)
		}
		fmt.printfln("show_hidden scale=%.0f first_ms=%.3f repeat_p50_ms=%.3f repeat_p95_ms=%.3f repeat_mean_ms=%.3f (n=%d)",
			scale, sf, sp50, sp95, smean, REPEATS)
	}
}

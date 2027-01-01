#+build darwin
package panel

// Transparent, click-through, non-activating inline prediction overlay backed by gekko's
// scene_paint.capture and overlay (with ignoresMouseEvents = true).
//
// Ownership and lifetime mirror `Panel`:
//   - `Inline_Predict` owns one heap-allocated `Inline_State`, cloned text strings,
//     a `ui.Window`, a `scene_paint.Painter`, cached CoreText fonts, and a lazily
//     initialized `overlay.Overlay` with click-through enabled.
//   - Never shallow-copy a live `Inline_Predict`.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import overlay "gekko:overlay"
import paint "gekko:scene_paint"
import gtext "gekko:text"
import ui "gekko:ui"

@(private = "file")
INLINE_MAX_SCENE_QUADS :: 256
@(private = "file")
INLINE_MAX_SCENE_LABELS :: 8

Inline_Predict :: struct {
	state: rawptr,
}

@(private = "file")
Inline_Present_Key :: struct {
	content_rev: u64,
	frame:       overlay.Rect,
	scale:       f64,
	level:       i32,
}

@(private = "file")
Inline_State :: struct {
	allocator:         runtime.Allocator,
	unattended:        bool,
	painter:           paint.Painter,
	painter_ready:     bool,
	scene:             ui.Window,
	scene_ready:       bool,
	overlay_handle:    overlay.Overlay,
	overlay_ready:     bool,
	overlay_presented: bool,
	content_rev:       u64,
	last_present_key:  Inline_Present_Key,
	generation:        u64,
	added_text:        string, // full remaining/proposed text
	shown_text:        string, // possibly truncated with "…" at the right screen edge (owned if != added_text)
	shown_owned:       bool,
	key_label:         string, // configured take_prediction key display (e.g. "Tab" or "Control+E")
	is_proposal:       bool,
	line_h:            f64,
	tab_adv:           f64,
	full_layout:       Inline_Layout,
	layout:            Inline_Layout,
	font_text:         gtext.Font,
	font_tab:          gtext.Font,
	font_pt_cached:    f64,
	fonts_ready:       bool,
	last_frame:        overlay.Rect,
	last_screen:       overlay.Screen,
	last_level:        i32,
	visible:           bool,
	last_draw_err:     Error,
}

@(private = "file")
inline_state_of :: proc "contextless" (p: ^Inline_Predict) -> ^Inline_State {
	if p == nil || p.state == nil {
		return nil
	}
	return (^Inline_State)(p.state)
}

@(private = "file")
inline_destroy_fonts :: proc(st: ^Inline_State) {
	if st == nil {
		return
	}
	gtext.font_destroy(&st.font_text)
	gtext.font_destroy(&st.font_tab)
	st.fonts_ready = false
	st.font_pt_cached = 0
}

@(private = "file")
inline_ensure_fonts :: proc(st: ^Inline_State, font_pt: f64) -> bool {
	if st == nil || !(font_pt > 0) {
		return false
	}
	q_pt := math.round(font_pt * 2.0) / 2.0
	if st.fonts_ready && st.font_pt_cached == q_pt {
		return true
	}
	inline_destroy_fonts(st)
	tab_pt := inline_tab_font_size(q_pt)
	if gtext.font_init(&st.font_text, "", q_pt, st.allocator) != .None ||
	   gtext.font_init(&st.font_tab, "", tab_pt, st.allocator) != .None {
		inline_destroy_fonts(st)
		return false
	}
	st.font_pt_cached = q_pt
	st.fonts_ready = true
	return true
}

@(private = "file")
inline_cleanup_state :: proc(st: ^Inline_State) {
	if st == nil {
		return
	}
	alloc := st.allocator
	if st.overlay_ready {
		overlay.destroy(&st.overlay_handle)
		st.overlay_ready = false
	}
	if st.painter_ready {
		paint.destroy(&st.painter)
		st.painter_ready = false
	}
	if st.scene_ready {
		ui.window_close(&st.scene)
		st.scene_ready = false
	}
	inline_destroy_fonts(st)
	if st.shown_owned && len(st.shown_text) > 0 {
		delete(st.shown_text, alloc)
	}
	st.shown_text = ""
	st.shown_owned = false
	if len(st.added_text) > 0 {
		delete(st.added_text, alloc)
		st.added_text = ""
	}
	if len(st.key_label) > 0 {
		delete(st.key_label, alloc)
		st.key_label = ""
	}
	free(st, alloc)
}

// Reserves CPU storage only; creates no Metal pipeline and no native NSPanel until first render/show.
inline_init :: proc(p: ^Inline_Predict, unattended := false, allocator := context.allocator) -> Error {
	if p == nil {
		return .Nil_Panel
	}
	if p.state != nil {
		return .Already_Initialized
	}
	if allocator.procedure == nil {
		return .Invalid_Argument
	}
	st, aerr := new(Inline_State, allocator)
	if aerr != nil || st == nil {
		return .Out_Of_Memory
	}
	published := false
	defer if !published {
		inline_cleanup_state(st)
	}

	st.allocator = allocator
	st.unattended = unattended

	if perr := paint.init(&st.painter, {max_quads = INLINE_MAX_SCENE_QUADS, max_labels = INLINE_MAX_SCENE_LABELS}, allocator); perr != .None {
		if perr == .Allocation {
			return .Out_Of_Memory
		}
		return .Render_Failed
	}
	st.painter_ready = true

	ui.window_init(&st.scene, allocator)
	st.scene_ready = true

	p.state = rawptr(st)
	published = true
	return .None
}

inline_destroy :: proc(p: ^Inline_Predict) {
	if p == nil || p.state == nil {
		return
	}
	st := inline_state_of(p)
	p.state = nil
	inline_cleanup_state(st)
}

// Set the displayed inline prediction content from the shown word text, full predicted phrase,
// target line height (points), and configured accept key display label (e.g. "Tab", "Control+E").
inline_set_content :: proc(
	p: ^Inline_Predict,
	word_disp: string,
	prediction: string,
	line_h: f64,
	key_label: string = INLINE_TAB_TEXT,
) -> Error {
	if p == nil {
		return .Nil_Panel
	}
	st := inline_state_of(p)
	if st == nil {
		return .Not_Initialized
	}
	if len(prediction) == 0 || math.is_nan(line_h) || math.is_inf(line_h, 0) || !(line_h > 0) {
		return .Invalid_Argument
	}
	sp := inline_predict_split(word_disp, prediction)
	if len(sp.added) == 0 {
		return .Empty
	}

	cloned, ok := clone_single_line(sp.added, st.allocator)
	if !ok {
		return .Out_Of_Memory
	}
	cloned_key := ""
	if len(key_label) > 0 {
		ck, kok := clone_single_line(key_label, st.allocator)
		if !kok {
			delete(cloned, st.allocator)
			return .Out_Of_Memory
		}
		cloned_key = ck
	}
	if st.shown_owned && len(st.shown_text) > 0 {
		delete(st.shown_text, st.allocator)
	}
	st.shown_owned = false
	if len(st.added_text) > 0 {
		delete(st.added_text, st.allocator)
	}
	if len(st.key_label) > 0 {
		delete(st.key_label, st.allocator)
	}
	st.added_text = cloned
	st.shown_text = cloned
	st.key_label = cloned_key
	st.is_proposal = sp.is_proposal
	st.line_h = line_h

	font_pt := inline_font_size_for_height(line_h)
	text_adv := 0.0
	tab_adv := 0.0
	if inline_ensure_fonts(st, font_pt) {
		if m, merr := gtext.font_measure(&st.font_text, st.added_text); merr == .None {
			text_adv = m.advance
		}
		if len(st.key_label) > 0 {
			if tm, tmerr := gtext.font_measure(&st.font_tab, st.key_label); tmerr == .None {
				tab_adv = tm.advance
			}
		}
	}
	st.tab_adv = tab_adv
	st.full_layout = compute_inline_layout(st.added_text, st.is_proposal, line_h, text_adv, tab_adv, st.key_label)
	st.layout = st.full_layout
	st.content_rev += 1
	return .None
}

// Truncate `st.added_text` with "…" to fit within `max_text_w` logical points.
@(private = "file")
inline_fit_text_to_width :: proc(st: ^Inline_State, max_text_w: f64) -> (shown: string, adv: f64, ok: bool) {
	if st == nil || len(st.added_text) == 0 || !(max_text_w > 0) {
		return "", 0, false
	}
	ell :: "…"
	if st.fonts_ready {
		em, eerr := gtext.font_measure(&st.font_text, ell)
		if eerr == .None && em.advance < max_text_w {
			avail := max_text_w - em.advance
			fres, ferr := gtext.fit(st.added_text, &st.font_text, avail, st.allocator)
			if ferr == .None && !fres.over && fres.end > 0 && fres.end < len(st.added_text) {
				trunc, cerr := strings.concatenate({st.added_text[:fres.end], ell}, st.allocator)
				if cerr == .None {
					tm, tmerr := gtext.font_measure(&st.font_text, trunc)
					t_adv := tm.advance if tmerr == .None else estimate_text_width(trunc, st.full_layout.font_pt)
					if t_adv <= max_text_w + 1.0 {
						return trunc, t_adv, true
					}
					delete(trunc, st.allocator)
				}
			}
		}
	}
	// Portable fallback using character width estimates.
	ell_w := estimate_text_width(ell, st.full_layout.font_pt)
	if ell_w >= max_text_w {
		return "", 0, false
	}
	avail := max_text_w - ell_w
	cut := 0
	acc := 0.0
	for cut < len(st.added_text) {
		r, w := utf8.decode_rune_in_string(st.added_text[cut:])
		if w <= 0 {
			break
		}
		rw := (1.02 if is_wide_rune(r) else 0.62) * st.full_layout.font_pt
		if acc + rw > avail {
			break
		}
		acc += rw
		cut += w
	}
	if cut <= 0 {
		return "", 0, false
	}
	trunc, cerr := strings.concatenate({st.added_text[:cut], ell}, st.allocator)
	if cerr != .None {
		return "", 0, false
	}
	return trunc, acc + ell_w, true
}

@(private = "file")
inline_build_scene :: proc(st: ^Inline_State) -> bool {
	w := f32(st.layout.width)
	h := f32(st.layout.height)
	if ui.begin_frame(&st.scene, ui.Rect{0, 0, w, h}) != .None {
		return false
	}
	ok := true
	defer if !ok {
		ui.abort_frame(&st.scene)
	}

	// Faint translucent backing pill behind the predicted text + Tab mark.
	br := st.layout.backing_rect
	if br.width > 0 && br.height > 0 {
		if ui.add_decoration(&st.scene, br, .Ordinary, INLINE_COLOR_BACKING) != .None {
			ok = false
			return false
		}
		// Subtle 1pt perimeter border so the translucent backing separates softly on mid/dark surfaces.
		bw := f32(1.0)
		edges := [4]ui.Rect{
			{br.left, br.top, br.width, bw},
			{br.left, max(br.top + br.height - bw, br.top), br.width, bw},
			{br.left, br.top, bw, br.height},
			{max(br.left + br.width - bw, br.left), br.top, bw, br.height},
		}
		for e in edges {
			if ui.add_decoration(&st.scene, e, .Ordinary, INLINE_COLOR_BORDER) != .None {
				ok = false
				return false
			}
		}
	}

	// Dotted underline strictly under the predicted text (clearly distinct from a solid underline).
	dot_start := st.layout.text_x
	dot_end := st.layout.text_x + st.layout.text_w
	dot_y := f32(st.layout.dot_y)
	dot_w := f32(INLINE_DOT_WIDTH)
	dot_h := f32(INLINE_DOT_HEIGHT)
	max_dots := INLINE_MAX_SCENE_QUADS - 16
	dots := 0
	for x := dot_start; x + 0.5 < dot_end && dots < max_dots; x += INLINE_DOT_STEP {
		rem := dot_end - x
		dw := min(dot_w, f32(rem))
		if dw <= 0 {
			break
		}
		if ui.add_decoration(&st.scene, ui.Rect{f32(x), dot_y, dw, dot_h}, .Ordinary, INLINE_COLOR_DOT) != .None {
			ok = false
			return false
		}
		dots += 1
	}

	// Small subtle keycap outline around `Tab`.
	tr := st.layout.tab_box_rect
	if tr.width > 2 && tr.height > 2 {
		tbw := f32(1.0)
		tedges := [4]ui.Rect{
			{tr.left, tr.top, tr.width, tbw},
			{tr.left, max(tr.top + tr.height - tbw, tr.top), tr.width, tbw},
			{tr.left, tr.top, tbw, tr.height},
			{max(tr.left + tr.width - tbw, tr.left), tr.top, tbw, tr.height},
		}
		for e in tedges {
			if ui.add_decoration(&st.scene, e, .Ordinary, INLINE_COLOR_TAB_BORDER) != .None {
				ok = false
				return false
			}
		}
	}

	if _, cerr := ui.commit_frame(&st.scene); cerr != .None {
		ok = false
		return false
	}
	return true
}

// Render the inline prediction overlay into owned premultiplied BGRA8 pixels at `scale`.
// Caller releases returned pixels with `scene_paint.release`.
inline_render :: proc(p: ^Inline_Predict, scale: f64) -> (pixels: paint.Pixels, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := inline_state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(scale >= 0.25 && scale <= 16.0) || math.is_nan(scale) || math.is_inf(scale, 0) {
		st.last_draw_err = .Invalid_Argument
		return {}, .Invalid_Argument
	}
	if len(st.shown_text) == 0 || !(st.layout.width > 0 && st.layout.height > 0) {
		st.last_draw_err = .Empty
		return {}, .Empty
	}
	if !inline_build_scene(st) {
		st.last_draw_err = .Render_Failed
		return {}, .Render_Failed
	}

	labels: [2]paint.Label
	n_labels := 0
	labels[n_labels] = paint.Label{
		text     = st.shown_text,
		size_pt  = st.layout.font_pt,
		tint     = INLINE_COLOR_TEXT,
		baseline = {st.layout.text_x, st.layout.baseline_y},
		clip     = ui.Rect{f32(st.layout.text_x), 0, f32(st.layout.text_w + 4.0), f32(st.layout.height)},
	}
	n_labels += 1
	if len(st.key_label) > 0 && st.layout.tab_box_rect.width > 0 {
		labels[n_labels] = paint.Label{
			text     = st.key_label,
			size_pt  = st.layout.tab_font_pt,
			tint     = INLINE_COLOR_TAB_TEXT,
			baseline = {st.layout.tab_text_x, st.layout.tab_baseline_y},
			clip     = st.layout.tab_box_rect,
		}
		n_labels += 1
	}

	st.generation += 1
	scene := paint.Scene{
		scene      = &st.scene,
		generation = st.generation,
		width      = st.layout.width,
		height     = st.layout.height,
		scale      = scale,
		clear      = {0, 0, 0, 0},
		labels     = labels[:n_labels],
	}
	px, serr := paint.capture(&st.painter, scene)
	if serr != .None {
		st.last_draw_err = .Render_Failed
		return {}, .Render_Failed
	}
	st.last_draw_err = .None
	return px, .None
}

@(private = "file")
inline_ensure_overlay :: proc(st: ^Inline_State) -> Error {
	if st.overlay_ready {
		return .None
	}
	// Click-through overlay: no pointer hooks, ignores all mouse events.
	if overlay.init(&st.overlay_handle, overlay.Hooks{}, st.allocator) != .None {
		st.last_draw_err = .Overlay_Failed
		return .Overlay_Failed
	}
	overlay.set_ignores_mouse_events(&st.overlay_handle, true)
	overlay.set_unattended(&st.overlay_handle, st.unattended)
	st.overlay_ready = true
	return .None
}

@(private = "file")
inline_present_frame :: proc(p: ^Inline_Predict, st: ^Inline_State, frame: overlay.Rect, scale: f64, level: i32) -> Error {
	key := Inline_Present_Key{
		content_rev = st.content_rev,
		frame       = frame,
		scale       = scale,
		level       = level,
	}
	if st.overlay_presented && st.last_draw_err == .None && st.last_present_key == key {
		return .None
	}
	px, rerr := inline_render(p, scale)
	if rerr != .None {
		inline_hide(p)
		return rerr
	}
	defer paint.release(&px)

	if oerr := inline_ensure_overlay(st); oerr != .None {
		inline_hide(p)
		return oerr
	}
	img := overlay.Image{
		data   = px.data,
		width  = px.width,
		height = px.height,
		stride = px.stride,
	}
	if overlay.present(&st.overlay_handle, img, frame, level) != .None {
		st.last_draw_err = .Overlay_Failed
		inline_hide(p)
		return .Overlay_Failed
	}
	st.last_draw_err = .None
	st.last_present_key = key
	st.overlay_presented = true
	return .None
}

// Place and present the inline prediction overlay against explicit displays (primary top-left coords).
// Long phrases that pass the right edge of the screen are truncated with "…" while room remains;
// if not enough room remains right of the cursor, returns `.Placement_Failed` for panel fallback.
inline_show_among_screens :: proc(
	p: ^Inline_Predict,
	char_rect: overlay.Rect,
	screens: []overlay.Screen,
	level: i32,
) -> (placed: Inline_Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := inline_state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if len(st.added_text) == 0 || !(st.full_layout.width > 0 && st.full_layout.height > 0) {
		inline_hide(p)
		return {}, .Empty
	}
	scr, avail_w, bok := place_inline_screen_bounds(char_rect, st.full_layout.height, screens)
	if !bok {
		st.last_draw_err = .Placement_Failed
		inline_hide(p)
		return {}, .Placement_Failed
	}

	if st.full_layout.width <= avail_w {
		if st.shown_owned && len(st.shown_text) > 0 {
			delete(st.shown_text, st.allocator)
			st.shown_owned = false
			st.content_rev += 1
		}
		st.shown_text = st.added_text
		st.layout = st.full_layout
	} else {
		// Truncate with "…" so the overlay fits inside the screen's right edge.
		chrome_w := max(st.full_layout.width - st.full_layout.text_w, 0.0)
		max_text_w := avail_w - chrome_w - 2.0
		min_text_w := max(st.full_layout.font_pt * 2.0, 24.0)
		if max_text_w < min_text_w {
			st.last_draw_err = .Placement_Failed
			inline_hide(p)
			return {}, .Placement_Failed
		}
		trunc, trunc_adv, tok := inline_fit_text_to_width(st, max_text_w)
		if !tok {
			st.last_draw_err = .Placement_Failed
			inline_hide(p)
			return {}, .Placement_Failed
		}
		t_layout := compute_inline_layout(trunc, st.is_proposal, st.line_h, trunc_adv, st.tab_adv, st.key_label)
		if t_layout.width > avail_w {
			delete(trunc, st.allocator)
			st.last_draw_err = .Placement_Failed
			inline_hide(p)
			return {}, .Placement_Failed
		}
		if st.shown_owned && len(st.shown_text) > 0 {
			delete(st.shown_text, st.allocator)
		}
		st.shown_text = trunc
		st.shown_owned = true
		st.layout = t_layout
		st.content_rev += 1
	}

	res := Inline_Place_Result{
		frame = overlay.Rect{
			x = char_rect.x + char_rect.w,
			y = char_rect.y,
			w = st.layout.width,
			h = st.layout.height,
		},
		screen = scr,
	}
	st.visible = true
	st.last_frame = res.frame
	st.last_screen = res.screen
	st.last_level = level
	if perr := inline_present_frame(p, st, res.frame, res.screen.scale, level); perr != .None {
		return res, perr
	}
	return res, .None
}

// Convert a Cocoa-coordinate last-character rectangle using NSScreen.screens[0], place,
// render, and present the transparent click-through inline overlay.
// Returns `.Placement_Failed` if the rectangle is empty/off-screen or the overlay would
// pass the right edge of the screen.
inline_show_cocoa :: proc(
	p: ^Inline_Predict,
	cocoa_char_rect: overlay.Rect,
	level: i32,
) -> (placed: Inline_Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := inline_state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if len(st.added_text) == 0 || !(st.layout.width > 0 && st.layout.height > 0) {
		inline_hide(p)
		return {}, .Empty
	}
	primary, found := overlay.screen_at(0, 0)
	if !found || !(primary.frame.h > 0) {
		st.last_draw_err = .Placement_Failed
		inline_hide(p)
		return {}, .Placement_Failed
	}
	char_rect := overlay.from_cocoa(cocoa_char_rect, primary.frame.h)
	screens_buf: [2]overlay.Screen
	n_scr := 1
	screens_buf[0] = primary
	if sel_rect_finite(char_rect) {
		if s2, ok2 := overlay.screen_at(char_rect.x + char_rect.w * 0.5, char_rect.y + char_rect.h * 0.5); ok2 && s2.frame != primary.frame {
			screens_buf[n_scr] = s2
			n_scr += 1
		}
	}
	return inline_show_among_screens(p, char_rect, screens_buf[:n_scr], level)
}

inline_hide :: proc(p: ^Inline_Predict) {
	st := inline_state_of(p)
	if st == nil {
		return
	}
	if st.overlay_ready {
		overlay.hide(&st.overlay_handle)
	}
	st.overlay_presented = false
	st.visible = false
	st.last_frame = {}
}

inline_is_open :: proc(p: ^Inline_Predict) -> bool {
	st := inline_state_of(p)
	return st != nil && st.visible
}

inline_is_overlay_presented :: proc(p: ^Inline_Predict) -> bool {
	st := inline_state_of(p)
	return st != nil && st.overlay_presented
}

inline_ignores_mouse_events :: proc(p: ^Inline_Predict) -> bool {
	st := inline_state_of(p)
	if st == nil || !st.overlay_ready {
		return false
	}
	return overlay.ignores_mouse_events(&st.overlay_handle)
}

inline_last_frame :: proc(p: ^Inline_Predict) -> overlay.Rect {
	st := inline_state_of(p)
	if st == nil {
		return {}
	}
	return st.last_frame
}

inline_current_layout :: proc(p: ^Inline_Predict) -> Inline_Layout {
	st := inline_state_of(p)
	if st == nil {
		return {}
	}
	return st.layout
}

inline_shown_text :: proc(p: ^Inline_Predict) -> string {
	st := inline_state_of(p)
	if st == nil {
		return ""
	}
	return st.shown_text
}

inline_key_label :: proc(p: ^Inline_Predict) -> string {
	st := inline_state_of(p)
	if st == nil {
		return ""
	}
	return st.key_label
}

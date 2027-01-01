#+build darwin
package panel

// Candidate and findings panel backed by gekko's scene_paint.capture and overlay.
//
// Ownership and lifetime:
//   - `Panel` owns one heap-allocated `State` (at a stable address for overlay hooks),
//     cloned row strings, a persistent `ui.Window`, a `scene_paint.Painter`, and a lazily
//     initialized `overlay.Overlay`. Never shallow-copy a live `Panel`.
//   - No Metal pipeline or native NSPanel is created during `init`; they initialize lazily
//     on the first `render` / `show` call so live conversion pays zero UI cost.
//   - Drawing or presentation failures return an Error and leave the list cursor, paging,
//     and row selection state intact and usable.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import overlay "gekko:overlay"
import popup "gekko:popup"
import paint "gekko:scene_paint"
import gtext "gekko:text"
import ui "gekko:ui"

@(private)
MAX_SCENE_QUADS :: 256
@(private)
MAX_SCENE_LABELS :: 96
@(private = "file")
ELLIPSIS :: "…"

@(private = "file")
DIGIT_LABELS := [MAX_VISIBLE_ROWS]string{"1", "2", "3", "4", "5", "6", "7", "8", "9"}

Callbacks :: struct {
	user:      rawptr,
	on_click:  proc(user: rawptr, row_index: int),
	on_hover:  proc(user: rawptr, row_index: int),
	on_scroll: proc(user: rawptr, first_visible: int),
}

Config :: struct {
	unattended: bool, // keep native overlay panel ordered out during present() (tests / self-test)
	callbacks:  Callbacks,
}

Panel :: struct {
	state: rawptr,
}

@(private)
Present_Key :: struct {
	content_rev: u64,
	cursor:      int,
	scroll:      f64,
	frame:       overlay.Rect,
	scale:       f64,
	level:       i32,
}

@(private)
State :: struct {
	columns: Columns,
	allocator:        runtime.Allocator,
	unattended:       bool,
	callbacks:        Callbacks,
	painter:          paint.Painter,
	painter_ready:    bool,
	scene:            ui.Window,
	scene_ready:      bool,
	overlay_handle:    overlay.Overlay,
	overlay_ready:     bool,
	overlay_presented: bool,
	content_rev:       u64,
	last_present_key:  Present_Key,
	generation:        u64,
	list:              popup.List,
	scroll_accum:      f64,
	rows:              [dynamic]Row,
	disabled:          [dynamic]bool,
	status:            string,
	hint:              string,
	layout:            Layout,
	font_text:         gtext.Font,
	font_anno:         gtext.Font,
	font_footer:       gtext.Font,
	font_hint:         gtext.Font,
	fonts_ready:       bool,
	trunc_strings:     [dynamic]string,
	trunc_valid:       bool,
	trunc_rev:         u64,
	trunc_scroll:      f64,
	trunc_width:       f64,
	trunc_row_text:    [MAX_VISIBLE_ROWS]string,
	trunc_row_anno:    [MAX_VISIBLE_ROWS]string,
	trunc_status:      string,
	trunc_pm:          string,
	trunc_pm_w:        f64,
	trunc_hint:        string,
	trunc_col:         [MAX_COLUMNS][MAX_VISIBLE_ROWS]string,
	last_frame:       overlay.Rect,
	last_screen:      overlay.Screen,
	last_anchor:      overlay.Rect,
	last_selection:   Selection_Placement,
	has_selection:    bool,
	last_placed_size: [2]f64,
	has_anchor:       bool,
	last_level:       i32,
	visible:          bool,
	has_pixels:       bool,
	last_draw_err:    Error,
	last_scene_err:   paint.Error,
	last_overlay_err: overlay.Error,
	page_buf:         [32]u8,
	// Test-only fault injection and width override seams (zero overhead in production).
	fault_render:     Error,
	fault_overlay:    Error,
	width_override:   f64,
}

@(private)
state_of :: proc "contextless" (p: ^Panel) -> ^State {
	if p == nil || p.state == nil {
		return nil
	}
	return (^State)(p.state)
}

// Reserves CPU storage only; creates no Metal pipeline and no native NSPanel yet.
init :: proc(p: ^Panel, cfg := Config{}, allocator := context.allocator) -> Error {
	if p == nil {
		return .Nil_Panel
	}
	if p.state != nil {
		return .Already_Initialized
	}
	if allocator.procedure == nil {
		return .Invalid_Argument
	}
	st, aerr := new(State, allocator)
	if aerr != nil || st == nil {
		return .Out_Of_Memory
	}
	published := false
	defer if !published {
		cleanup_state(st)
	}

	st.allocator = allocator
	st.unattended = cfg.unattended
	st.callbacks = cfg.callbacks
	st.list = popup.List{count = 0, cursor = -1}
	st.rows = make([dynamic]Row, 0, 0, allocator)
	st.disabled = make([dynamic]bool, 0, 0, allocator)
	st.trunc_strings = make([dynamic]string, 0, 0, allocator)

	if perr := paint.init(&st.painter, {max_quads = MAX_SCENE_QUADS, max_labels = MAX_SCENE_LABELS}, allocator); perr != .None {
		st.last_scene_err = perr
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

@(private)
free_rows :: proc(rows: ^[dynamic]Row, allocator: runtime.Allocator) {
	for r in rows {
		if len(r.text) > 0 {
			delete(r.text, allocator)
		}
		if len(r.annotation) > 0 {
			delete(r.annotation, allocator)
		}
	}
	delete(rows^)
	rows^ = {}
}

@(private)
clear_trunc_strings :: proc(st: ^State) {
	if st == nil {
		return
	}
	for s in st.trunc_strings {
		delete(s, st.allocator)
	}
	clear(&st.trunc_strings)
	st.trunc_valid = false
	st.trunc_row_text = {}
	st.trunc_row_anno = {}
	st.trunc_status = ""
	st.trunc_pm = ""
	st.trunc_pm_w = 0
	st.trunc_hint = ""
	st.trunc_col = {}
}

@(private)
destroy_fonts :: proc(st: ^State) {
	if st == nil {
		return
	}
	gtext.font_destroy(&st.font_text)
	gtext.font_destroy(&st.font_anno)
	gtext.font_destroy(&st.font_footer)
	gtext.font_destroy(&st.font_hint)
	st.fonts_ready = false
}

@(private)
ensure_fonts :: proc(st: ^State) -> bool {
	if st == nil {
		return false
	}
	if st.fonts_ready {
		return true
	}
	if gtext.font_init(&st.font_text, "", TEXT_FONT_PT, st.allocator) != .None ||
	   gtext.font_init(&st.font_anno, "", ANNO_FONT_PT, st.allocator) != .None ||
	   gtext.font_init(&st.font_footer, "", FOOTER_FONT_PT, st.allocator) != .None ||
	   gtext.font_init(&st.font_hint, "", HINT_FONT_PT, st.allocator) != .None {
		destroy_fonts(st)
		return false
	}
	st.fonts_ready = true
	return true
}

// Truncates `src` to fit strictly within `max_w` points in `font`, appending "…" if cut.
// Preserves invalid UTF-8 verbatim so scene_paint still reports a render error.
@(private)
truncate_label_text :: proc(st: ^State, src: string, font: ^gtext.Font, max_w: f64) -> string {
	if len(src) == 0 || font == nil || !font.ready || !(max_w > 0) {
		return src
	}
	m, merr := gtext.font_measure(font, src)
	if merr != .None {
		return src
	}
	if m.advance <= max_w {
		return src
	}
	em, eerr := gtext.font_measure(font, ELLIPSIS)
	if eerr != .None {
		return src
	}
	if em.advance > max_w {
		return ""
	}
	avail := max_w - em.advance
	cut := 0
	if avail > 0 {
		fres, ferr := gtext.fit(src, font, avail, st.allocator)
		if ferr != .None {
			return src
		}
		if !fres.over {
			cut = fres.end
		}
	}
	for {
		cand_len := cut + len(ELLIPSIS)
		buf, berr := make([]u8, cand_len, st.allocator)
		if berr != .None {
			return src
		}
		if cut > 0 {
			copy(buf[:cut], src[:cut])
		}
		copy(buf[cut:], ELLIPSIS)
		cand := string(buf)
		cm, cmerr := gtext.font_measure(font, cand)
		if cmerr == .None && cm.advance <= max_w {
			if _, aerr := append(&st.trunc_strings, cand); aerr != nil {
				delete(buf, st.allocator)
				return src
			}
			return cand
		}
		delete(buf, st.allocator)
		if cut <= 0 {
			return ""
		}
		_, rw := utf8.decode_last_rune_in_string(src[:cut])
		cut -= max(rw, 1)
	}
}

@(private)
cleanup_state :: proc(st: ^State) {
	if st == nil {
		return
	}
	allocator := st.allocator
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
	destroy_fonts(st)
	clear_trunc_strings(st)
	delete(st.trunc_strings)
	free_rows(&st.rows, allocator)
	delete(st.disabled)
	if len(st.status) > 0 {
		delete(st.status, allocator)
		st.status = ""
	}
	if len(st.hint) > 0 {
		delete(st.hint, allocator)
		st.hint = ""
	}
	free(st, allocator)
}

// Releases all native and CPU resources and clears `p`. Safe on nil, zero, or destroyed panels.
destroy :: proc(p: ^Panel) {
	if p == nil || p.state == nil {
		return
	}
	st := state_of(p)
	p.state = nil
	cleanup_state(st)
}

@(private)
is_hard_break :: proc "contextless" (r: rune) -> bool {
	return r == '\n' || r == '\v' || r == '\f' || r == '\r' || r == 0x0085 || r == 0x2028 || r == 0x2029
}

// Clones one line of display text, replacing hard line breaks with single spaces so
// single-line shaping never rejects multi-line context snippets. Invalid UTF-8 is preserved
// verbatim so callers/tests that pass invalid UTF-8 still observe a render error.
@(private)
clone_single_line :: proc(src: string, allocator: runtime.Allocator) -> (out: string, ok: bool) {
	if len(src) == 0 {
		return "", true
	}
	has_break := false
	i := 0
	for i < len(src) {
		r, w := utf8.decode_rune_in_string(src[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			cloned, err := strings.clone(src, allocator)
			return cloned, err == nil
		}
		if is_hard_break(r) {
			has_break = true
			break
		}
		i += w
	}
	if !has_break {
		cloned, err := strings.clone(src, allocator)
		return cloned, err == nil
	}
	buf, aerr := make([]u8, len(src), allocator)
	if aerr != nil {
		return "", false
	}
	out_n := 0
	j := 0
	for j < len(src) {
		r, w := utf8.decode_rune_in_string(src[j:])
		if is_hard_break(r) {
			buf[out_n] = ' '
			out_n += 1
		} else {
			copy(buf[out_n:out_n + w], src[j:j + w])
			out_n += w
		}
		j += w
	}
	exact, cerr := strings.clone(string(buf[:out_n]), allocator)
	delete(buf, allocator)
	if cerr != nil {
		return "", false
	}
	return exact, true
}

@(private)
recompute_layout :: proc(st: ^State) {
	sz := measure_size(st.rows[:], st.status, st.hint)
	w := sz.x
	when ODIN_TEST {
		if st.width_override > 0 {
			w = st.width_override
		}
	}
	st.layout = compute_layout(st.list, st.rows[:], w, st.status, st.hint)
	layout_columns(st)
}

@(private)
first_enabled_index :: proc(disabled: []bool, count: int) -> int {
	for i in 0 ..< count {
		if !(i < len(disabled) && disabled[i]) {
			return i
		}
	}
	return -1
}

// Replaces the panel rows and resets the list cursor and scroll. On allocation failure,
// the previous rows and cursor remain unchanged.
set_rows :: proc(p: ^Panel, rows: []Row, cursor := 0, status: string = "", hint: string = "") -> Error {
	if p == nil {
		return .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return .Not_Initialized
	}

	new_rows, rerr := make([dynamic]Row, 0, len(rows), st.allocator)
	if rerr != nil {
		return .Out_Of_Memory
	}
	new_disabled, derr := make([dynamic]bool, 0, len(rows), st.allocator)
	if derr != nil {
		delete(new_rows)
		return .Out_Of_Memory
	}
	new_status := ""
	new_hint := ""
	committed := false
	defer if !committed {
		free_rows(&new_rows, st.allocator)
		delete(new_disabled)
		if len(new_status) > 0 {
			delete(new_status, st.allocator)
		}
		if len(new_hint) > 0 {
			delete(new_hint, st.allocator)
		}
	}

	for r in rows {
		tc, ok1 := clone_single_line(r.text, st.allocator)
		if !ok1 {
			return .Out_Of_Memory
		}
		ac, ok2 := clone_single_line(r.annotation, st.allocator)
		if !ok2 {
			if len(tc) > 0 {
				delete(tc, st.allocator)
			}
			return .Out_Of_Memory
		}
		if _, a1 := append(&new_rows, Row{
			text           = tc,
			annotation     = ac,
			disabled       = r.disabled,
			predict_styled = r.predict_styled,
			predict_prefix = clamp(r.predict_prefix, 0, len(tc)),
			show_whole     = r.show_whole,
		}); a1 != nil {
			if len(tc) > 0 {
				delete(tc, st.allocator)
			}
			if len(ac) > 0 {
				delete(ac, st.allocator)
			}
			return .Out_Of_Memory
		}
		if _, a2 := append(&new_disabled, r.disabled); a2 != nil {
			return .Out_Of_Memory
		}
	}
	if len(status) > 0 {
		sc, ok := clone_single_line(status, st.allocator)
		if !ok {
			return .Out_Of_Memory
		}
		new_status = sc
	}
	if len(hint) > 0 {
		hc, ok := clone_single_line(hint, st.allocator)
		if !ok {
			return .Out_Of_Memory
		}
		new_hint = hc
	}

	// Swap in the new data and release the old storage.
	clear_trunc_strings(st)
	old_rows := st.rows
	old_disabled := st.disabled
	old_status := st.status
	old_hint := st.hint
	st.columns = {}
	st.rows = new_rows
	st.disabled = new_disabled
	st.status = new_status
	st.hint = new_hint
	st.content_rev += 1
	committed = true

	free_rows(&old_rows, st.allocator)
	delete(old_disabled)
	if len(old_status) > 0 {
		delete(old_status, st.allocator)
	}
	if len(old_hint) > 0 {
		delete(old_hint, st.allocator)
	}

	init_cursor := cursor
	if len(st.rows) == 0 {
		init_cursor = -1
	} else {
		init_cursor = clamp(cursor, 0, len(st.rows) - 1)
		if st.disabled[init_cursor] {
			init_cursor = first_enabled_index(st.disabled[:], len(st.rows))
		}
	}
	popup.list_reset(&st.list, len(st.rows), init_cursor)
	st.scroll_accum = 0
	recompute_layout(st)
	if init_cursor >= 0 {
		// Ensure the initial cursor is scrolled into view when cursor >= MAX_VISIBLE_ROWS.
		spec := list_spec()
		interior := st.layout.list_box.h - 2 * spec.pad
		row_top := f64(init_cursor) * spec.row_height
		if row_top + spec.row_height > st.list.scroll + interior {
			st.list.scroll = row_top + spec.row_height - interior
		}
		max_scroll := max(popup.list_height(spec, len(st.rows)) - st.layout.list_box.h, 0)
		st.list.scroll = clamp(st.list.scroll, 0, max_scroll)
		recompute_layout(st)
	}
	return .None
}

// ---- Cursor, paging, and hit testing (always usable, even after a drawing failure) ----

move :: proc(p: ^Panel, m: Move) -> bool {
	st := state_of(p)
	if st == nil || len(st.rows) == 0 {
		return false
	}
	changed := popup.list_move(&st.list, list_spec(), st.layout.list_box, st.disabled[:], m)
	if changed {
		st.scroll_accum = 0
		recompute_layout(st)
	}
	return changed
}

select_index :: proc(p: ^Panel, index: int) -> bool {
	st := state_of(p)
	if st == nil || index < 0 || index >= len(st.rows) || st.disabled[index] {
		return false
	}
	old := st.list
	st.list.cursor = index
	spec := list_spec()
	interior := st.layout.list_box.h - 2 * spec.pad
	row_top := f64(index) * spec.row_height
	if row_top + spec.row_height > st.list.scroll + interior {
		st.list.scroll = row_top + spec.row_height - interior
	}
	if row_top < st.list.scroll {
		st.list.scroll = row_top
	}
	max_scroll := max(popup.list_height(spec, len(st.rows)) - st.layout.list_box.h, 0)
	st.list.scroll = clamp(st.list.scroll, 0, max_scroll)
	if st.list != old {
		st.scroll_accum = 0
		recompute_layout(st)
		return true
	}
	return false
}

// Maps visible digit 1..=9 to the corresponding enabled row index.
digit_row :: proc(p: ^Panel, digit: int) -> (row_index: int, ok: bool) {
	st := state_of(p)
	if st == nil || digit < 1 || digit > st.layout.visible_count {
		return -1, false
	}
	idx := st.layout.row_indices[digit - 1]
	if idx < 0 || idx >= len(st.rows) || st.disabled[idx] {
		return -1, false
	}
	return idx, true
}

// Moves focus to visible digit 1..=9 and returns the selected row index.
select_digit :: proc(p: ^Panel, digit: int) -> (row_index: int, ok: bool) {
	idx, found := digit_row(p, digit)
	if !found {
		return -1, false
	}
	_ = select_index(p, idx)
	return idx, true
}

focused :: proc(p: ^Panel) -> int {
	st := state_of(p)
	if st == nil {
		return -1
	}
	return st.list.cursor
}

// Returns a borrowed copy of the focused row. Strings remain valid until the next set_rows or destroy.
focused_row :: proc(p: ^Panel) -> (Row, bool) {
	st := state_of(p)
	if st == nil || st.list.cursor < 0 || st.list.cursor >= len(st.rows) {
		return {}, false
	}
	return st.rows[st.list.cursor], true
}

// Returns a borrowed copy of the footer status string. Valid until the next set_rows or destroy.
current_status :: proc(p: ^Panel) -> string {
	st := state_of(p)
	if st == nil {
		return ""
	}
	return st.status
}

// Returns a borrowed copy of the optional key hint line. Valid until the next set_rows or destroy.
current_hint :: proc(p: ^Panel) -> string {
	st := state_of(p)
	if st == nil {
		return ""
	}
	return st.hint
}

row_count :: proc(p: ^Panel) -> int {
	st := state_of(p)
	if st == nil {
		return 0
	}
	return len(st.rows)
}

list_state :: proc(p: ^Panel) -> popup.List {
	st := state_of(p)
	if st == nil {
		return popup.List{cursor = -1}
	}
	return st.list
}

current_layout :: proc(p: ^Panel) -> Layout {
	st := state_of(p)
	if st == nil {
		return {}
	}
	return st.layout
}

current_page :: proc(p: ^Panel) -> Page_Info {
	st := state_of(p)
	if st == nil {
		return Page_Info{cursor = -1}
	}
	return page_info(st.list, len(st.rows))
}

// Hit-tests a panel-local logical point. Returns the enabled row index, or -1.
row_at :: proc(p: ^Panel, x, y: f64) -> int {
	st := state_of(p)
	if st == nil || len(st.rows) == 0 {
		return -1
	}
	part := popup.list_part(st.list, list_spec(), st.layout.list_box, st.disabled[:], x, y)
	if part == 0 {
		return -1
	}
	return int(part) - 1
}

hover :: proc(p: ^Panel, x, y: f64) -> bool {
	st := state_of(p)
	if st == nil || len(st.rows) == 0 {
		return false
	}
	changed := popup.list_hover(&st.list, list_spec(), st.layout.list_box, st.disabled[:], x, y)
	if changed {
		recompute_layout(st)
	}
	return changed
}

// Scrolls the list in whole-row steps, accumulating fractional wheel deltas so every
// visible row remains whole and digits 1..9 match unambiguous rows.
scroll :: proc(p: ^Panel, delta_down: f64) -> bool {
	st := state_of(p)
	if st == nil || len(st.rows) == 0 || math.is_nan(delta_down) || math.is_inf(delta_down) || delta_down == 0 {
		return false
	}
	spec := list_spec()
	max_scroll := max(popup.list_height(spec, len(st.rows)) - st.layout.list_box.h, 0)
	if max_scroll <= 0 {
		st.scroll_accum = 0
		return false
	}
	if (delta_down < 0 && st.list.scroll <= 0) || (delta_down > 0 && st.list.scroll >= max_scroll) {
		st.scroll_accum = 0
		return false
	}
	if (delta_down > 0 && st.scroll_accum < 0) || (delta_down < 0 && st.scroll_accum > 0) {
		st.scroll_accum = 0
	}
	bound := max_scroll + ROW_HEIGHT
	st.scroll_accum = clamp(st.scroll_accum + delta_down, -bound, bound)
	steps := int(math.trunc(st.scroll_accum / ROW_HEIGHT))
	if steps == 0 {
		return false
	}
	step_px := f64(steps) * ROW_HEIGHT
	st.scroll_accum -= step_px
	changed := popup.list_scroll(&st.list, spec, st.layout.list_box, step_px)
	if !changed {
		st.scroll_accum = 0
		return false
	}
	if st.list.scroll <= 0 || st.list.scroll >= max_scroll {
		st.scroll_accum = 0
	}
	recompute_layout(st)
	if st.callbacks.on_scroll != nil {
		pi := page_info(st.list, len(st.rows))
		st.callbacks.on_scroll(st.callbacks.user, pi.first_visible)
	}
	return true
}

last_frame :: proc(p: ^Panel) -> overlay.Rect {
	st := state_of(p)
	if st == nil {
		return {}
	}
	return st.last_frame
}

last_level :: proc(p: ^Panel) -> i32 {
	st := state_of(p)
	if st == nil {
		return 0
	}
	return st.last_level
}

last_draw_error :: proc(p: ^Panel) -> Error {
	st := state_of(p)
	if st == nil {
		return .Nil_Panel
	}
	return st.last_draw_err
}

is_open :: proc(p: ^Panel) -> bool {
	st := state_of(p)
	if st == nil {
		return false
	}
	return st.visible
}

is_overlay_visible :: proc(p: ^Panel) -> bool {
	st := state_of(p)
	if st == nil || !st.overlay_ready {
		return false
	}
	return overlay.is_visible(&st.overlay_handle)
}

// Reports whether the native overlay currently holds a presented frame (not hidden by hide or error).
is_overlay_presented :: proc(p: ^Panel) -> bool {
	st := state_of(p)
	if st == nil {
		return false
	}
	return st.overlay_presented
}

// ---- Scene building & offscreen rendering ---------------------------------------------

@(private)
build_scene :: proc(st: ^State) -> bool {
	w := f32(st.layout.width)
	h := f32(st.layout.height)
	bw := f32(BORDER_WIDTH)

	if ui.begin_frame(&st.scene, ui.Rect{0, 0, w, h}) != .None {
		return false
	}
	ok := true
	defer if !ok {
		ui.abort_frame(&st.scene)
	}

	// Outer background fill.
	if ui.add_decoration(&st.scene, ui.Rect{0, 0, w, h}, .Ordinary, COLOR_BG) != .None {
		ok = false
		return false
	}
	// Footer background and divider.
	if len(st.rows) > 0 && st.layout.footer_rect.height > 0 {
		if ui.add_decoration(&st.scene, st.layout.footer_rect, .Ordinary, COLOR_FOOTER_BG) != .None {
			ok = false
			return false
		}
		divider := ui.Rect{bw, st.layout.footer_rect.top, max(w - 2 * bw, 0), 1}
		if ui.add_decoration(&st.scene, divider, .Ordinary, COLOR_DIVIDER) != .None {
			ok = false
			return false
		}
	}
	// Optional key-hint strip below footer.
	if len(st.hint) > 0 && st.layout.hint_bg_rect.height > 0 {
		if ui.add_decoration(&st.scene, st.layout.hint_bg_rect, .Ordinary, COLOR_FOOTER_BG) != .None {
			ok = false
			return false
		}
		hdiv := ui.Rect{bw, st.layout.hint_bg_rect.top, max(w - 2 * bw, 0), 1}
		if ui.add_decoration(&st.scene, hdiv, .Ordinary, COLOR_DIVIDER) != .None {
			ok = false
			return false
		}
	}
	if st.columns.count > 1 {
		box := st.layout.list_box
		if ui.add_decoration(&st.scene, ui.Rect{f32(box.x), 1, f32(box.w), f32(box.h)-1}, .Ordinary, ui.Color{0.88,0.93,1,1}) != .None {
			ok = false
			return false
		}
	}
	// Focused row highlight (and dotted underline for styled prediction rows).
	have_fonts := ensure_fonts(st)
	ensure_trunc_cache(st, have_fonts)
	for s in 0 ..< st.layout.visible_count {
		idx := st.layout.row_indices[s]
		row := st.rows[idx]
		if idx == st.list.cursor {
			bg_col := COLOR_PREDICT_ROW_BG if row.predict_styled else COLOR_FOCUS_BG
			if ui.add_decoration(&st.scene, st.layout.focus_rects[s], .Ordinary, bg_col) != .None {
				ok = false
				return false
			}
		}
		if row.predict_styled && len(st.trunc_row_text[s]) > 0 && st.layout.text_rects[s].width > 0 {
			shown := st.trunc_row_text[s]
			tr := st.layout.text_rects[s]
			row_y := f64(st.layout.row_tops[s])
			split_off := row.predict_prefix if (row.predict_prefix > 0 && row.predict_prefix < len(shown)) else 0
			pref_w := 0.0
			added_str := shown
			if split_off > 0 {
				pref_str := shown[:split_off]
				added_str = shown[split_off:]
				pref_w = estimate_text_width(pref_str, TEXT_FONT_PT)
				if have_fonts {
					if m, merr := gtext.font_measure(&st.font_text, pref_str); merr == .None {
						pref_w = m.advance
					}
				}
			}
			added_w := estimate_text_width(added_str, TEXT_FONT_PT)
			if have_fonts {
				if m, merr := gtext.font_measure(&st.font_text, added_str); merr == .None {
					added_w = m.advance
				}
			}
			dot_start := f64(tr.left) + pref_w
			dot_end := min(dot_start + added_w, f64(tr.left + tr.width))
			dot_y := f32(row_y + 22.5)
			dots := 0
			for x := dot_start; x + 0.5 < dot_end && dots < 120; x += INLINE_DOT_STEP {
				dw := min(f32(INLINE_DOT_WIDTH), f32(dot_end - x))
				if dw <= 0 {
					break
				}
				if ui.add_decoration(&st.scene, ui.Rect{f32(x), dot_y, dw, f32(INLINE_DOT_HEIGHT)}, .Ordinary, COLOR_PREDICT_DOT) != .None {
					ok = false
					return false
				}
				dots += 1
			}
		}
	}
	// 1pt outer border on all four edges.
	borders := [4]ui.Rect{
		{0, 0, w, bw},
		{0, max(h - bw, 0), w, bw},
		{0, 0, bw, h},
		{max(w - bw, 0), 0, bw, h},
	}
	for b in borders {
		if ui.add_decoration(&st.scene, b, .Ordinary, COLOR_BORDER) != .None {
			ok = false
			return false
		}
	}

	if _, cerr := ui.commit_frame(&st.scene); cerr != .None {
		ok = false
		return false
	}
	return true
}

@(private)
ensure_trunc_cache :: proc(st: ^State, have_fonts: bool) {
	if st.trunc_valid && st.trunc_rev == st.content_rev &&
	   st.trunc_scroll == st.list.scroll && st.trunc_width == st.layout.width {
		return
	}
	clear_trunc_strings(st)
	for s in 0 ..< st.layout.visible_count {
		idx := st.layout.row_indices[s]
		row := st.rows[idx]
		tr := st.layout.text_rects[s]
		ar := st.layout.anno_rects[s]
		if len(row.text) > 0 && tr.width > 0 {
			st.trunc_row_text[s] = truncate_label_text(st, row.text, &st.font_text, f64(tr.width)) if have_fonts else row.text
		}
		if len(row.annotation) > 0 && ar.width > 0 {
			avail_a := max(f64(ar.width) - 4.0, 0)
			st.trunc_row_anno[s] = truncate_label_text(st, row.annotation, &st.font_anno, avail_a) if have_fonts else row.annotation
		}
	}
	if len(st.status) > 0 && st.layout.status_rect.width > 0 {
		st.trunc_status = truncate_label_text(st, st.status, &st.font_footer, f64(st.layout.status_rect.width)) if have_fonts else st.status
	}
	pm := format_page_mark(st.page_buf[:], page_info(st.list, len(st.rows)))
	if len(pm) > 0 && st.layout.page_mark_rect.width > 0 {
		avail_pm := max(f64(st.layout.page_mark_rect.width) - 4.0, 0)
		shown_pm := truncate_label_text(st, pm, &st.font_footer, avail_pm) if have_fonts else pm
		pm_w := estimate_text_width(shown_pm, FOOTER_FONT_PT)
		if have_fonts {
			if m, merr := gtext.font_measure(&st.font_footer, shown_pm); merr == .None {
				pm_w = m.advance
			}
		}
		st.trunc_pm = shown_pm
		st.trunc_pm_w = pm_w
	}
	if len(st.hint) > 0 && st.layout.hint_rect.width > 0 {
		st.trunc_hint = truncate_label_text(st, st.hint, &st.font_hint, f64(st.layout.hint_rect.width)) if have_fonts else st.hint
	}
	cache_column_labels(st, have_fonts)
	st.trunc_rev = st.content_rev
	st.trunc_scroll = st.list.scroll
	st.trunc_width = st.layout.width
	st.trunc_valid = true
}

@(private)
build_render_labels :: proc(st: ^State, labels: ^[MAX_SCENE_LABELS]paint.Label) -> int {
	have_fonts := ensure_fonts(st)
	ensure_trunc_cache(st, have_fonts)
	n_labels := 0

	for s in 0 ..< st.layout.visible_count {
		idx := st.layout.row_indices[s]
		row := st.rows[idx]
		is_focused := idx == st.list.cursor
		nr := st.layout.num_rects[s]
		tr := st.layout.text_rects[s]
		ar := st.layout.anno_rects[s]
		row_y := f64(st.layout.row_tops[s])

		num_tint := COLOR_NUM if row.predict_styled else (COLOR_FOCUS_NUM if is_focused else (COLOR_DISABLED_TEXT if row.disabled else COLOR_NUM))
		text_tint := COLOR_TEXT if row.predict_styled else (COLOR_FOCUS_TEXT if is_focused else (COLOR_DISABLED_TEXT if row.disabled else COLOR_TEXT))
		anno_tint := COLOR_ANNO if row.predict_styled else (COLOR_FOCUS_ANNO if is_focused else (COLOR_DISABLED_TEXT if row.disabled else COLOR_ANNO))

		if n_labels < MAX_SCENE_LABELS {
			labels[n_labels] = paint.Label{
				text     = DIGIT_LABELS[s],
				size_pt  = NUM_FONT_PT,
				tint     = num_tint,
				baseline = {f64(nr.left) + 6.0, row_y + 18.5},
				clip     = nr,
			}
			n_labels += 1
		}
		if len(st.trunc_row_text[s]) > 0 && tr.width > 0 && n_labels < MAX_SCENE_LABELS {
			shown := st.trunc_row_text[s]
			if row.predict_styled {
				split_off := row.predict_prefix if (row.predict_prefix > 0 && row.predict_prefix < len(shown)) else 0
				if split_off > 0 {
					pref_str := shown[:split_off]
					added_str := shown[split_off:]
					pref_w := estimate_text_width(pref_str, TEXT_FONT_PT)
					if have_fonts {
						if m, merr := gtext.font_measure(&st.font_text, pref_str); merr == .None {
							pref_w = m.advance
						}
					}
					labels[n_labels] = paint.Label{
						text     = pref_str,
						size_pt  = TEXT_FONT_PT,
						tint     = COLOR_TEXT,
						baseline = {f64(tr.left), row_y + 19.5},
						clip     = tr,
					}
					n_labels += 1
					if len(added_str) > 0 && n_labels < MAX_SCENE_LABELS {
						labels[n_labels] = paint.Label{
							text     = added_str,
							size_pt  = TEXT_FONT_PT,
							tint     = COLOR_PREDICT_ADDED_TEXT,
							baseline = {f64(tr.left) + pref_w, row_y + 19.5},
							clip     = tr,
						}
						n_labels += 1
					}
				} else {
					labels[n_labels] = paint.Label{
						text     = shown,
						size_pt  = TEXT_FONT_PT,
						tint     = COLOR_PREDICT_ADDED_TEXT,
						baseline = {f64(tr.left), row_y + 19.5},
						clip     = tr,
					}
					n_labels += 1
				}
			} else {
				labels[n_labels] = paint.Label{
					text     = shown,
					size_pt  = TEXT_FONT_PT,
					tint     = text_tint,
					baseline = {f64(tr.left), row_y + 19.5},
					clip     = tr,
				}
				n_labels += 1
			}
		}
		if len(st.trunc_row_anno[s]) > 0 && ar.width > 0 && n_labels < MAX_SCENE_LABELS {
			labels[n_labels] = paint.Label{
				text     = st.trunc_row_anno[s],
				size_pt  = ANNO_FONT_PT,
				tint     = anno_tint,
				baseline = {f64(ar.left) + 2.0, row_y + 18.5},
				clip     = ar,
			}
			n_labels += 1
		}
	}

	// Footer status text (left) and page mark (right).
	if len(st.trunc_status) > 0 && st.layout.status_rect.width > 0 && n_labels < MAX_SCENE_LABELS {
		sr := st.layout.status_rect
		labels[n_labels] = paint.Label{
			text     = st.trunc_status,
			size_pt  = FOOTER_FONT_PT,
			tint     = COLOR_FOOTER_TEXT,
			baseline = {f64(sr.left), f64(sr.top) + 15.0},
			clip     = sr,
		}
		n_labels += 1
	}

	if len(st.trunc_pm) > 0 && st.layout.page_mark_rect.width > 0 && n_labels < MAX_SCENE_LABELS {
		pr := st.layout.page_mark_rect
		pm_x := max(f64(pr.left) + 2.0, f64(pr.left + pr.width) - st.trunc_pm_w - 2.0)
		labels[n_labels] = paint.Label{
			text     = st.trunc_pm,
			size_pt  = FOOTER_FONT_PT,
			tint     = COLOR_FOOTER_TEXT,
			baseline = {pm_x, f64(pr.top) + 15.0},
			clip     = pr,
		}
		n_labels += 1
	}

	// Optional key-hint line (bottom strip).
	if len(st.trunc_hint) > 0 && st.layout.hint_rect.width > 0 && n_labels < MAX_SCENE_LABELS {
		hr := st.layout.hint_rect
		labels[n_labels] = paint.Label{
			text     = st.trunc_hint,
			size_pt  = HINT_FONT_PT,
			tint     = COLOR_HINT_TEXT,
			baseline = {f64(hr.left), f64(hr.top) + 14.0},
			clip     = hr,
		}
		n_labels += 1
	}
	n_labels += column_labels(st, labels[n_labels:])
	return n_labels
}

// Renders the current panel state into owned premultiplied BGRA8 pixels at `scale`.
// Caller releases the returned pixels with `scene_paint.release`.
// On error, returns an Error and leaves cursor, rows, and paging unchanged.
render :: proc(p: ^Panel, scale: f64) -> (pixels: paint.Pixels, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(scale >= 0.25 && scale <= 16.0) || math.is_nan(scale) || math.is_inf(scale) {
		st.last_draw_err = .Invalid_Argument
		return {}, .Invalid_Argument
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		st.last_draw_err = .Empty
		return {}, .Empty
	}
	when ODIN_TEST {
		if st.fault_render != .None {
			ferr := st.fault_render
			st.last_draw_err = ferr
			st.has_pixels = false
			return {}, ferr
		}
	}

	if !build_scene(st) {
		st.last_draw_err = .Render_Failed
		st.has_pixels = false
		return {}, .Render_Failed
	}

	labels: [MAX_SCENE_LABELS]paint.Label
	n_labels := build_render_labels(st, &labels)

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
		st.last_scene_err = serr
		st.last_draw_err = .Render_Failed
		st.has_pixels = false
		return {}, .Render_Failed
	}
	st.last_scene_err = .None
	st.last_draw_err = .None
	st.has_pixels = true
	return px, .None
}

// ---- Overlay presentation & pointer hooks ---------------------------------------------

// Handles a click at panel-local logical point (x, y) — same path as overlay pointer_down.
// Returns true iff an enabled row was hit and selected.
click_at :: proc(p: ^Panel, x, y: f64) -> bool {
	st := state_of(p)
	if st == nil {
		return false
	}
	idx := row_at(p, x, y)
	if idx < 0 {
		return false
	}
	_ = select_index(p, idx)
	if st.callbacks.on_click != nil {
		st.callbacks.on_click(st.callbacks.user, idx)
	}
	return true
}

// Handles a pointer hover at panel-local logical point (x, y) — same path as overlay pointer_move.
// Returns true iff the focused row changed.
hover_at :: proc(p: ^Panel, x, y: f64) -> bool {
	st := state_of(p)
	if st == nil {
		return false
	}
	if !hover(p, x, y) {
		return false
	}
	if st.callbacks.on_hover != nil {
		st.callbacks.on_hover(st.callbacks.user, st.list.cursor)
	}
	return true
}

@(private)
overlay_pointer_down :: proc(user: rawptr, x, y: f64) {
	st := (^State)(user)
	if st == nil {
		return
	}
	p := Panel{state = rawptr(st)}
	_ = click_at(&p, x, y)
}

@(private)
overlay_pointer_move :: proc(user: rawptr, x, y: f64) {
	st := (^State)(user)
	if st == nil {
		return
	}
	p := Panel{state = rawptr(st)}
	_ = hover_at(&p, x, y)
}

@(private)
overlay_scroll :: proc(user: rawptr, x, y, dx, dy: f64) {
	_ = x
	_ = y
	_ = dx
	st := (^State)(user)
	if st == nil {
		return
	}
	p := Panel{state = rawptr(st)}
	if scroll(&p, -dy) {
		_ = refresh(&p)
	}
}

@(private)
ensure_overlay :: proc(st: ^State) -> Error {
	if st.overlay_ready {
		return .None
	}
	hooks := overlay.Hooks{
		user         = rawptr(st),
		pointer_down = overlay_pointer_down,
		pointer_move = overlay_pointer_move,
		scroll       = overlay_scroll,
	}
	oerr := overlay.init(&st.overlay_handle, hooks, st.allocator)
	if oerr != .None {
		st.last_overlay_err = oerr
		st.last_draw_err = .Overlay_Failed
		return .Overlay_Failed
	}
	overlay.set_unattended(&st.overlay_handle, st.unattended)
	st.overlay_ready = true
	return .None
}

// Hides the native overlay window (if initialized) without closing logical panel state
// (`is_open`, cursor, paging, and digit mapping stay usable). When `clear_placement` is true,
// clears the saved placement so a later `refresh` cannot re-present at a stale segment's frame.
hide_overlay :: proc(p: ^Panel, clear_placement := false) {
	st := state_of(p)
	if st == nil {
		return
	}
	if st.overlay_ready {
		overlay.hide(&st.overlay_handle)
	}
	st.overlay_presented = false
	if clear_placement {
		st.last_frame = {}
		st.has_anchor = false
		st.has_selection = false
		st.last_selection = {}
	}
}

@(private)
present_frame :: proc(p: ^Panel, st: ^State, frame: overlay.Rect, scale: f64, level: i32) -> Error {
	key := Present_Key{
		content_rev = st.content_rev,
		cursor      = st.list.cursor,
		scroll      = st.list.scroll,
		frame       = frame,
		scale       = scale,
		level       = level,
	}
	skip_present := st.overlay_presented && st.last_draw_err == .None && st.last_present_key == key
	when ODIN_TEST {
		if st.fault_render != .None || st.fault_overlay != .None {
			skip_present = false
		}
	}
	if skip_present {
		return .None
	}

	px, rerr := render(p, scale)
	if rerr != .None {
		hide_overlay(p)
		return rerr
	}
	defer paint.release(&px)

	if err := ensure_overlay(st); err != .None {
		hide_overlay(p)
		return err
	}
	when ODIN_TEST {
		if st.fault_overlay != .None {
			ferr := st.fault_overlay
			st.last_draw_err = ferr
			hide_overlay(p)
			return ferr
		}
	}
	img := overlay.Image{
		data   = px.data,
		width  = px.width,
		height = px.height,
		stride = px.stride,
	}
	oerr := overlay.present(&st.overlay_handle, img, frame, level)
	if oerr != .None {
		st.last_overlay_err = oerr
		st.last_draw_err = .Overlay_Failed
		hide_overlay(p)
		return .Overlay_Failed
	}
	st.last_overlay_err = .None
	st.last_draw_err = .None
	st.last_present_key = key
	st.overlay_presented = true
	return .None
}

// Places the panel on `screen`, renders at `screen.scale`, and hands pixels to the overlay at `level`.
// Even if placement, rendering, or overlay presentation fails, `visible` becomes true and
// cursor / paging operations remain usable.
show_on_screen :: proc(p: ^Panel, anchor: overlay.Rect, screen: overlay.Screen, level: i32) -> (placed: Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return {}, .Empty
	}
	st.visible = true
	res, ok := place_on_screen(anchor, {st.layout.width, st.layout.height}, screen)
	if !ok {
		st.last_draw_err = .Placement_Failed
		hide_overlay(p, clear_placement = true)
		return {}, .Placement_Failed
	}
	st.last_frame = res.frame
	st.last_screen = res.screen
	st.last_anchor = anchor
	st.has_selection = false
	st.last_placed_size = {st.layout.width, st.layout.height}
	st.has_anchor = true
	st.last_level = level
	if perr := present_frame(p, st, res.frame, res.screen.scale, level); perr != .None {
		return res, perr
	}
	return res, .None
}

// Chooses the display for `anchor` among `screens`, places, renders, and presents to the overlay.
show_among_screens :: proc(p: ^Panel, anchor: overlay.Rect, screens: []overlay.Screen, level: i32) -> (placed: Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return {}, .Empty
	}
	st.visible = true
	res, ok := place_among_screens(anchor, {st.layout.width, st.layout.height}, screens)
	if !ok {
		st.last_draw_err = .Placement_Failed
		hide_overlay(p, clear_placement = true)
		return {}, .Placement_Failed
	}
	// If a wide user-dictionary candidate row made the panel wider than the target screen's
	// visible width, clamp layout width to fit cleanly inside that screen.
	max_scr_w := max(MIN_PANEL_WIDTH, res.screen.visible.w - 2.0 * PLACEMENT_INSET)
	if st.layout.width > max_scr_w {
		st.layout = compute_layout(st.list, st.rows[:], math.floor(max_scr_w), st.status, st.hint)
		layout_columns(st)
		res2, ok2 := place_among_screens(anchor, {st.layout.width, st.layout.height}, screens)
		if !ok2 {
			st.last_draw_err = .Placement_Failed
			hide_overlay(p, clear_placement = true)
			return {}, .Placement_Failed
		}
		res = res2
	}
	st.last_frame = res.frame
	st.last_screen = res.screen
	st.last_anchor = anchor
	st.has_selection = false
	st.last_placed_size = {st.layout.width, st.layout.height}
	st.has_anchor = true
	st.last_level = level
	if perr := present_frame(p, st, res.frame, res.screen.scale, level); perr != .None {
		return res, perr
	}
	return res, .None
}

// Queries the active macOS display at `anchor`, places, renders, and presents at `level`
// (typically client windowLevel + 1).
show :: proc(p: ^Panel, anchor: overlay.Rect, level: i32) -> (placed: Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return {}, .Empty
	}
	st.visible = true
	px := anchor.x + anchor.w * 0.5
	py := anchor.y + anchor.h * 0.5
	screen, found := overlay.screen_at(px, py)
	if !found {
		st.last_draw_err = .Placement_Failed
		hide_overlay(p, clear_placement = true)
		return {}, .Placement_Failed
	}
	return show_on_screen(p, anchor, screen, level)
}

// Converts a Cocoa-coordinate caret rectangle (bottom-left of primary screen, y up)
// into primary top-left coordinates using NSScreen.screens[0], then places, renders,
// and presents at `level` (typically client windowLevel + 1).
show_cocoa :: proc(p: ^Panel, cocoa_anchor: overlay.Rect, level: i32) -> (placed: Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return {}, .Empty
	}
	st.visible = true
	primary, found := overlay.screen_at(0, 0)
	if !found || !(primary.frame.h > 0) {
		st.last_draw_err = .Placement_Failed
		hide_overlay(p, clear_placement = true)
		return {}, .Placement_Failed
	}
	anchor := overlay.from_cocoa(cocoa_anchor, primary.frame.h)
	return show(p, anchor, level)
}

// Places, renders, and presents the range-check panel relative to `sel` among `screens`.
show_selection_among_screens :: proc(
	p: ^Panel,
	sel: Selection_Placement,
	screens: []overlay.Screen,
	level: i32,
) -> (placed: Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return {}, .Empty
	}
	st.visible = true
	res, ok := place_for_selection(sel, {st.layout.width, st.layout.height}, screens)
	if !ok {
		st.last_draw_err = .Placement_Failed
		hide_overlay(p, clear_placement = true)
		return {}, .Placement_Failed
	}
	st.last_frame = res.frame
	st.last_screen = res.screen
	st.last_anchor = sel.first
	st.last_selection = sel
	st.last_selection.has_prev_frame = false
	st.last_selection.prev_frame = {}
	st.has_selection = true
	st.last_placed_size = {st.layout.width, st.layout.height}
	st.has_anchor = true
	st.last_level = level
	if perr := present_frame(p, st, res.frame, res.screen.scale, level); perr != .None {
		return res, perr
	}
	return res, .None
}

// Converts Cocoa-coordinate selection rects (`first`, `last`, `focus`) using NSScreen.screens[0],
// queries the relevant display(s), places the range-check panel without covering the selection
// (or keeping `prev_frame` on focus move unless it would cover `focus`), renders, and presents.
show_selection_cocoa :: proc(
	p: ^Panel,
	cocoa_sel: Selection_Placement,
	level: i32,
) -> (placed: Place_Result, err: Error) {
	if p == nil {
		return {}, .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return {}, .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return {}, .Empty
	}
	st.visible = true
	primary, found := overlay.screen_at(0, 0)
	if !found || !(primary.frame.h > 0) {
		st.last_draw_err = .Placement_Failed
		hide_overlay(p, clear_placement = true)
		return {}, .Placement_Failed
	}
	sel := cocoa_sel
	sel.first = overlay.from_cocoa(cocoa_sel.first, primary.frame.h)
	if cocoa_sel.has_last {
		sel.last = overlay.from_cocoa(cocoa_sel.last, primary.frame.h)
	}
	if cocoa_sel.has_focus {
		sel.focus = overlay.from_cocoa(cocoa_sel.focus, primary.frame.h)
	}

	screens_buf: [3]overlay.Screen
	n_scr := 0
	add_unique_screen :: proc(buf: ^[3]overlay.Screen, n: ^int, scr: overlay.Screen) {
		if n^ >= len(buf) {
			return
		}
		for i in 0 ..< n^ {
			if buf[i].frame == scr.frame {
				return
			}
		}
		buf[n^] = scr
		n^ += 1
	}
	add_unique_screen(&screens_buf, &n_scr, primary)
	if sel_rect_finite(sel.first) {
		if s1, ok1 := overlay.screen_at(sel.first.x + sel.first.w * 0.5, sel.first.y + sel.first.h * 0.5); ok1 {
			add_unique_screen(&screens_buf, &n_scr, s1)
		}
	}
	if sel.has_last && sel_rect_finite(sel.last) {
		if s2, ok2 := overlay.screen_at(sel.last.x + sel.last.w * 0.5, sel.last.y + sel.last.h * 0.5); ok2 {
			add_unique_screen(&screens_buf, &n_scr, s2)
		}
	}
	return show_selection_among_screens(p, sel, screens_buf[:n_scr], level)
}

// Re-renders and re-presents at the last placed frame, scale, and window level.
// Re-places using the saved anchor (or selection) and screen if layout dimensions changed.
refresh :: proc(p: ^Panel) -> Error {
	if p == nil {
		return .Nil_Panel
	}
	st := state_of(p)
	if st == nil {
		return .Not_Initialized
	}
	if !(st.layout.width > 0 && st.layout.height > 0) {
		hide_overlay(p, clear_placement = true)
		return .Empty
	}
	if !(st.last_frame.w > 0 && st.last_frame.h > 0) {
		hide_overlay(p, clear_placement = true)
		return .Placement_Failed
	}
	if st.last_placed_size.x != st.layout.width || st.last_placed_size.y != st.layout.height {
		if !st.has_anchor {
			st.last_draw_err = .Placement_Failed
			hide_overlay(p, clear_placement = true)
			return .Placement_Failed
		}
		res: Place_Result
		ok: bool
		if st.has_selection {
			one_scr := [1]overlay.Screen{st.last_screen}
			res, ok = place_for_selection(st.last_selection, {st.layout.width, st.layout.height}, one_scr[:])
		} else {
			res, ok = place_on_screen(st.last_anchor, {st.layout.width, st.layout.height}, st.last_screen)
		}
		if !ok {
			st.last_draw_err = .Placement_Failed
			hide_overlay(p, clear_placement = true)
			return .Placement_Failed
		}
		st.last_frame = res.frame
		st.last_screen = res.screen
		st.last_placed_size = {st.layout.width, st.layout.height}
	}
	scale := st.last_screen.scale
	if !(scale >= 0.25 && scale <= 16.0) || math.is_nan(scale) || math.is_inf(scale) {
		scale = 1.0
	}
	return present_frame(p, st, st.last_frame, scale, st.last_level)
}

// Hides the native overlay panel (if initialized) and marks the panel closed.
hide :: proc(p: ^Panel) {
	st := state_of(p)
	if st == nil {
		return
	}
	hide_overlay(p)
	st.scroll_accum = 0
	st.visible = false
}

when ODIN_TEST {
	@(private)
	test_set_faults :: proc(p: ^Panel, render_err: Error, overlay_err: Error) {
		if st := state_of(p); st != nil {
			st.fault_render = render_err
			st.fault_overlay = overlay_err
		}
	}

	@(private)
	test_set_width_override :: proc(p: ^Panel, w: f64) {
		if st := state_of(p); st != nil {
			st.width_override = w
			st.content_rev += 1
			clear_trunc_strings(st)
			recompute_layout(st)
		}
	}

	@(private)
	test_build_labels :: proc(p: ^Panel, out: ^[MAX_SCENE_LABELS]paint.Label) -> int {
		if st := state_of(p); st != nil {
			return build_render_labels(st, out)
		}
		return 0
	}
}

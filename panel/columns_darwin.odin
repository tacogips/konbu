package panel

import paint "gekko:scene_paint"
import ui "gekko:ui"

MAX_COLUMNS :: 7
SIDE_WIDTH :: 100.0

// The panel outlives the engine's borrowed rows. Store bounded, UTF-8-safe
// previews inline; the active column always has the full candidate list.
Columns :: struct {
	count, focus: int,
	bytes: [MAX_COLUMNS][MAX_VISIBLE_ROWS][96]u8,
	length: [MAX_COLUMNS][MAX_VISIBLE_ROWS]int,
	pinned: [MAX_COLUMNS]bool,
}

put_preview :: proc(cols: ^Columns, col, row: int, value: string) {
	if col < 0 || col >= MAX_COLUMNS || row < 0 || row >= MAX_VISIBLE_ROWS do return
	buf := cols.bytes[col][row][:]
	n := min(len(buf), len(value))
	for n > 0 && n < len(value) && (value[n] & 0xc0) == 0x80 { n -= 1 }
	cols.length[col][row] = copy(buf, transmute([]u8)value[:n])
}

set_columns :: proc(p: ^Panel, cols: ^Columns) {
	st := state_of(p)
	if st == nil || cols.count < 2 || cols.count > MAX_COLUMNS || cols.focus < 0 || cols.focus >= cols.count do return
	clear_trunc_strings(st)
	st.columns = cols^
	st.content_rev += 1
	recompute_layout(st)
}

@(private)
layout_columns :: proc(st: ^State) {
	if st.columns.count < 2 do return
	l := &st.layout
	x := f64(st.columns.focus)*SIDE_WIDTH
	extra := f64(st.columns.count-1)*SIDE_WIDTH
	l.list_box.x = x
	l.width += extra
	for i in 0 ..< l.visible_count {
		l.num_rects[i].left += f32(x)
		l.row_rects[i].left += f32(x)
		l.text_rects[i].left += f32(x)
		l.focus_rects[i].left += f32(x)
		l.anno_rects[i].left += f32(x)
	}
	l.footer_rect.width += f32(extra)
	l.status_rect.width += f32(extra)
	l.page_mark_rect.left += f32(extra)
	l.hint_bg_rect.width += f32(extra)
	l.hint_rect.width += f32(extra)
}

@(private)
cache_column_labels :: proc(st: ^State, have_fonts: bool) {
	for i in 0 ..< st.columns.count {
		if i == st.columns.focus do continue
		for j in 0 ..< st.layout.visible_count {
			size := st.columns.length[i][j]
			if size <= 0 do break
			text := string(st.columns.bytes[i][j][:size])
			if have_fonts do text = truncate_label_text(st, text, &st.font_text, SIDE_WIDTH - 16)
			st.trunc_col[i][j] = text
		}
	}
}

@(private)
column_labels :: proc(st: ^State, labels: []paint.Label) -> int {
	n := 0
	for i in 0 ..< st.columns.count {
		if i == st.columns.focus do continue
		x := f64(i)*SIDE_WIDTH
		if i > st.columns.focus do x += st.layout.list_box.w - SIDE_WIDTH
		for j in 0 ..< st.layout.visible_count {
			if st.columns.length[i][j] <= 0 || n == len(labels) do break
			text := st.trunc_col[i][j]
			if len(text) == 0 do continue
			tint := COLOR_ANNO
			if j == 0 do tint = COLOR_FOCUS_BG if st.columns.pinned[i] else COLOR_TEXT
			y := st.layout.row_tops[j]
			labels[n] = paint.Label{
				text = text, size_pt = TEXT_FONT_PT, tint = tint,
				baseline = {x+8, f64(y)+19.5},
				clip = ui.Rect{f32(x+8), y, SIDE_WIDTH-16, ROW_HEIGHT},
			}
			n += 1
		}
	}
	return n
}

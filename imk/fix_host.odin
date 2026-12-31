package imk

import "core:math"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/fix"
import "konbu:core/text"
import "konbu:correct"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:worker"

// Shortcut key for range correction: Control + Shift + R (macOS Japanese IM reconversion convention).
CHECK_SHORTCUT_KEY :: engine.Key{
	kind = .Pass_Mod,
	r    = 'r',
	mods = {.Control, .Shift},
}

// Identifies what the shared process-wide panel currently displays.
Panel_Mode :: enum u8 {
	None,
	Candidates,
	Fix,
	Predict,
}

// Per-finding document tracking owned by Fix_State.
Fix_Item :: struct {
	cur_range:       UTF16_Range, // live UTF-16 range in the document (shifted via core/text.shift_range)
	alt_choice:      int,         // selected alternative index in finding.alternatives (Left/Right)
	applied_alt:     int,         // alternative index written to the document when applied
	applied_surface: string,      // borrowed from finding.alternatives[applied_alt].surface while applied
}

// Throttle intermediate progress GPU repaints during `.Checking` to ~10 Hz so rapid batch
// completions do not stall the main thread or contend with model inference on Metal.
// Initial open and final findings presentation always draw immediately.
@(private = "file")
FIX_PROGRESS_PRESENT_INTERVAL :: 100 * time.Millisecond

// Per-session range-correction flow state (design 10.1–10.4, 11.1).
// Owned by Session_Entry and cleaned up on Escape, typing, focus loss, selection change, or close.
Fix_State :: struct {
	sm:                    fix.Fix,
	checker:               correct.Checker,
	checker_active:        bool,
	notice_open:           bool,            // status-only notice shown while sm.phase == .Idle
	selected:              string,          // owned UTF-8 copy of selected text
	left_ctx:              string,          // owned UTF-8 copy of left context
	right_ctx:             string,          // owned UTF-8 copy of right context
	sel_origin_u16:        u64,             // document UTF-16 start of `selected`
	expected_sel:          UTF16_Range,     // expected document selection; external change ends flow
	active_ticket:         u32,             // worker ticket for the currently in-flight .Check batch
	model_want:            u32,             // worker.snapshot().want captured when check started
	start_tick:            time.Tick,
	total_deadline:        time.Tick,
	last_progress_present: time.Tick,
	start_mono_ns:         i64,
	total_budget_ns:       i64,
	findings:              []correct.Finding,
	items:                 [correct.MAX_FINDINGS]Fix_Item,
	stats:                 correct.Check_Stats,
	status_msg:            string,          // owned footer/notice status text shown in the panel
	anchor_rect:           panel.Rect,
	anchor_last_rect:      panel.Rect,
	anchor_focus_rect:     panel.Rect,
	anchor_level:          i32,
	has_anchor_rect:       bool,
	has_anchor_last_rect:  bool,
	has_anchor_focus_rect: bool,
}

@(private = "package")
is_check_shortcut :: proc(key: engine.Key) -> bool {
	return key.kind == .Pass_Mod &&
		(key.r == 'r' || key.r == 'R') &&
		.Control in key.mods &&
		.Shift in key.mods &&
		!(.Command in key.mods) &&
		!(.Option in key.mods)
}

@(private = "package")
fix_is_open :: proc(entry: ^Session_Entry) -> bool {
	if entry == nil || entry.closed {
		return false
	}
	fx := &entry.fix_state
	return fx.sm.phase != .Idle || fx.notice_open
}

@(private = "file")
set_fix_status_owned :: proc(st: ^Session_Table, fx: ^Fix_State, owned_msg: string) {
	if len(fx.status_msg) > 0 {
		delete(fx.status_msg, st.allocator)
	}
	fx.status_msg = owned_msg
}

@(private = "file")
set_fix_status_copy :: proc(st: ^Session_Table, fx: ^Fix_State, msg: string) {
	if len(msg) == 0 {
		set_fix_status_owned(st, fx, "")
		return
	}
	if cloned, err := strings.clone(msg, st.allocator); err == .None {
		set_fix_status_owned(st, fx, cloned)
	}
}

@(private = "file")
write_u64_dec :: proc(b: ^strings.Builder, v: u64) {
	if v == 0 {
		strings.write_byte(b, '0')
		return
	}
	buf: [24]u8
	n := v
	i := 0
	for n > 0 && i < len(buf) {
		buf[i] = u8('0' + (n % 10))
		n /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		strings.write_byte(b, buf[j])
	}
}

@(private = "file")
fix_clear_buffers :: proc(st: ^Session_Table, fx: ^Fix_State) {
	if fx == nil || st == nil {
		return
	}
	// Destroy checker BEFORE freeing selected/left_ctx/right_ctx, which checker borrows.
	if fx.checker_active {
		correct.checker_destroy(&fx.checker)
		fx.checker_active = false
	}
	for i in 0 ..< len(fx.items) {
		fx.items[i] = Fix_Item{}
	}
	if fx.findings != nil {
		correct.free_findings(fx.findings, st.allocator)
		fx.findings = nil
	}
	if len(fx.selected) > 0 {
		delete(fx.selected, st.allocator)
		fx.selected = ""
	}
	if len(fx.left_ctx) > 0 {
		delete(fx.left_ctx, st.allocator)
		fx.left_ctx = ""
	}
	if len(fx.right_ctx) > 0 {
		delete(fx.right_ctx, st.allocator)
		fx.right_ctx = ""
	}
	if len(fx.status_msg) > 0 {
		delete(fx.status_msg, st.allocator)
		fx.status_msg = ""
	}
	fx.notice_open = false
	fx.sel_origin_u16 = 0
	fx.expected_sel = NOT_FOUND_RANGE
	fx.model_want = 0
	fx.start_tick = {}
	fx.total_deadline = {}
	fx.last_progress_present = {}
	fx.start_mono_ns = 0
	fx.total_budget_ns = 0
	fx.stats = {}
	fx.anchor_rect = {}
	fx.anchor_last_rect = {}
	fx.anchor_focus_rect = {}
	fx.anchor_level = 0
	fx.has_anchor_rect = false
	fx.has_anchor_last_rect = false
	fx.has_anchor_focus_rect = false
}

@(private = "file")
Fix_Guard_Ctx :: struct {
	st:    ^Session_Table,
	entry: ^Session_Entry,
}

// True whenever an in-flight range-correction callback must stop immediately (close, focus loss,
// commit, mode change, or secure input; H1/M1).
@(private = "file")
fix_callback_aborted :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if entry == nil || entry.closed || !entry.active ||
		deferred_queue_has_fix_abort(&entry.deferred) {
		return true
	}
	if st != nil && st.is_secure_input != nil && st.is_secure_input() {
		return true
	}
	return false
}

@(private = "file")
fix_guard_should_abort :: proc(ctx: rawptr) -> bool {
	g := (^Fix_Guard_Ctx)(ctx)
	if g == nil {
		return true
	}
	return fix_callback_aborted(g.st, g.entry)
}

@(private = "file")
fix_guarded_client :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	guard_ctx: ^Fix_Guard_Ctx,
	storage: ^Client,
) -> ^Client {
	if client == nil {
		return nil
	}
	guard_ctx^ = Fix_Guard_Ctx{st = st, entry = entry}
	storage^ = client^
	storage.abort_ctx = rawptr(guard_ctx)
	storage.should_abort = fix_guard_should_abort
	return storage
}

// Stop the core/fix state machine, cancel any in-flight worker ticket, and hide the findings
// panel immediately without freeing fx heap buffers (safe when entry.in_flight > 0; H1).
@(private = "package")
fix_stop_active :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil {
		return
	}
	fx := &entry.fix_state
	was_checking := fix.end(&fx.sm)
	if (was_checking || fx.active_ticket != 0) && st.model_worker != nil && fx.active_ticket != 0 {
		_ = worker.invalidate(st.model_worker, fx.active_ticket)
	}
	fx.active_ticket = 0
	fx.notice_open = false
	if st.panel_mode == .Fix && st.panel_owner == entry.id {
		session_hide_panel(st, entry.id)
	}
}

// End any active range-correction flow on `entry`, cancelling any in-flight check batch,
// hiding the findings panel if owned by this session, and freeing all transient buffers.
// Preserves `fx.sm.session` via `core/fix.end` so late batches from the ended check stay stale.
@(private = "package")
fix_end_session :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil {
		return
	}
	fix_stop_active(st, entry)
	fix_clear_buffers(st, &entry.fix_state)
}

@(private = "file")
is_sel_line_break :: proc "contextless" (r: rune) -> bool {
	return r == '\n' || r == '\r' || r == 0x2028 || r == 0x2029
}

// Compute the UTF-16 range of the last non-line-break character in `sel` (so selections ending
// with a trailing newline still query the last visible line rather than an empty next line).
@(private = "file")
last_visible_char_utf16_range :: proc(sel: UTF16_Range, sel_text: string) -> (req: UTF16_Range, ok: bool) {
	if !range_valid(sel) || sel.length <= 1 {
		return NOT_FOUND_RANGE, false
	}
	if len(sel_text) > 0 {
		pos := len(sel_text)
		for pos > 0 {
			r, w := utf8.decode_last_rune_in_string(sel_text[:pos])
			if w <= 0 {
				break
			}
			char_start := pos - w
			if !is_sel_line_break(r) {
				u16_off := u64(text.utf16_of_byte(transmute([]u8)sel_text, u32(char_start)))
				u16_len := u64(2) if r > 0xFFFF else u64(1)
				if u16_off == 0 || u16_off + u16_len > sel.length {
					return NOT_FOUND_RANGE, false
				}
				cand := UTF16_Range{location = sel.location + u16_off, length = u16_len}
				return cand, range_valid(cand)
			}
			pos = char_start
		}
		return NOT_FOUND_RANGE, false
	}
	cand := UTF16_Range{location = sel.location + sel.length - 1, length = 1}
	return cand, range_valid(cand)
}

@(private = "file")
query_char_cocoa_rect :: proc(client: ^Client, req: UTF16_Range) -> (rect: panel.Rect, ok: bool) {
	if client == nil || client_aborted(client) || (client.first_rect == nil && client.first_rect_inline == nil) {
		return {}, false
	}
	r, _, r_ok := client_first_rect(client, req)
	if client_aborted(client) {
		return {}, false
	}
	if (!r_ok || (r.w == 0 && r.h == 0)) && req.length > 0 {
		r0, _, r0_ok := client_first_rect(client, UTF16_Range{location = req.location, length = 0})
		if client_aborted(client) {
			return {}, false
		}
		if r0_ok {
			r = r0
			r_ok = true
		}
	}
	if !r_ok {
		return {}, false
	}
	return panel.Rect{x = r.x, y = r.y, w = r.w, h = r.h}, true
}

@(private = "file")
query_selection_cocoa_bounds :: proc(
	client: ^Client,
	sel: UTF16_Range,
	sel_text: string,
) -> (first_rect: panel.Rect, last_rect: panel.Rect, level: i32, has_first: bool, has_last: bool) {
	level = i32(101)
	if client == nil || client_aborted(client) {
		return {}, {}, level, false, false
	}
	if client.window_level != nil {
		if lvl, ok := client.window_level(client.data); ok {
			level = lvl + 1 if lvl < max(i32) else max(i32)
		}
	}
	if client_aborted(client) || (client.first_rect == nil && client.first_rect_inline == nil) {
		return {}, {}, level, false, false
	}
	first_req := UTF16_Range{location = sel.location, length = 1} if (range_valid(sel) && sel.length > 0) else UTF16_Range{location = 0, length = 0}
	if range_valid(sel) && sel.length == 0 {
		first_req = UTF16_Range{location = sel.location, length = 0}
	}
	first_rect, has_first = query_char_cocoa_rect(client, first_req)
	if client_aborted(client) {
		return {}, {}, level, false, false
	}
	if last_req, has_lr := last_visible_char_utf16_range(sel, sel_text); has_lr {
		last_rect, has_last = query_char_cocoa_rect(client, last_req)
		if client_aborted(client) {
			return {}, {}, level, false, false
		}
	}
	return first_rect, last_rect, level, has_first, has_last
}

@(private = "file")
cocoa_rect_finite_nonempty :: proc "contextless" (r: panel.Rect) -> bool {
	return !math.is_nan(r.x) && !math.is_inf(r.x, 0) &&
		!math.is_nan(r.y) && !math.is_inf(r.y, 0) &&
		!math.is_nan(r.w) && !math.is_inf(r.w, 0) &&
		!math.is_nan(r.h) && !math.is_inf(r.h, 0) &&
		r.w >= 0 && r.h >= panel.MIN_PLAUSIBLE_CHAR_HEIGHT && r.h <= panel.MAX_PLAUSIBLE_CHAR_HEIGHT
}

@(private = "file")
query_finding_cocoa_rect :: proc(client: ^Client, r: UTF16_Range) -> (rect: panel.Rect, ok: bool) {
	if client == nil || client_aborted(client) || !range_valid(r) || r.length == 0 {
		return {}, false
	}
	r0, ok0 := query_char_cocoa_rect(client, UTF16_Range{location = r.location, length = 1})
	if !ok0 || client_aborted(client) {
		return {}, false
	}
	if r.length > 1 {
		r1, ok1 := query_char_cocoa_rect(client, UTF16_Range{location = r.location + r.length - 1, length = 1})
		if client_aborted(client) {
			return {}, false
		}
		if ok1 && cocoa_rect_finite_nonempty(r0) && cocoa_rect_finite_nonempty(r1) {
			// In Cocoa coords (y up), a later character is on the same line or lower (smaller y).
			if r1.y <= r0.y + max(r0.h, r1.h) * 0.5 + 1.0 {
				x0 := min(r0.x, r1.x)
				y0 := min(r0.y, r1.y)
				x1 := max(r0.x + r0.w, r1.x + r1.w)
				y1 := max(r0.y + r0.h, r1.y + r1.h)
				return panel.Rect{x = x0, y = y0, w = max(x1 - x0, 0), h = max(y1 - y0, 0)}, true
			}
		}
	}
	return r0, true
}

@(private = "file")
fix_update_focus_rect :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	fx := &entry.fix_state
	fx.anchor_focus_rect = {}
	fx.has_anchor_focus_rect = false
	idx := int(fx.sm.cursor)
	if fx.sm.phase != .Showing || idx < 0 || idx >= len(fx.findings) {
		return
	}
	c := client
	resolved_buf: Client
	if c == nil {
		if entry.client_override != nil {
			c = entry.client_override
		} else if st.default_client_override != nil {
			c = st.default_client_override
		} else if st.resolve_client != nil {
			if rc, rok := st.resolve_client(entry.id); rok {
				resolved_buf = rc
				c = &resolved_buf
			}
		}
	}
	if c == nil || client_aborted(c) {
		return
	}
	fr, fok := query_finding_cocoa_rect(c, fx.items[idx].cur_range)
	if fok && !fix_callback_aborted(st, entry) {
		fx.anchor_focus_rect = fr
		fx.has_anchor_focus_rect = true
	}
}

@(private = "file")
fix_present_panel :: proc(st: ^Session_Table, entry: ^Session_Entry, initial_show: bool, focus_moved := false) {
	if st == nil || entry == nil || entry.closed || !st.panel_initialized {
		return
	}
	fx := &entry.fix_state
	st.panel_owner = entry.id
	st.panel_mode = .Fix
	st.panel_cands_gen = 0

	cocoa_sel := panel.Selection_Placement{
		first     = fx.anchor_rect,
		last      = fx.anchor_last_rect,
		has_last  = fx.has_anchor_last_rect,
		focus     = fx.anchor_focus_rect,
		has_focus = fx.has_anchor_focus_rect,
	}
	if focus_moved && !initial_show && panel.is_open(&st.cand_panel) {
		pf := panel.last_frame(&st.cand_panel)
		if pf.w > 0 && pf.h > 0 {
			cocoa_sel.prev_frame = pf
			cocoa_sel.has_prev_frame = true
		}
	}

	perr: panel.Error
	if st.panel_show_selection_override != nil {
		perr = st.panel_show_selection_override(&st.cand_panel, cocoa_sel, fx.anchor_level)
	} else if st.panel_show_override != nil {
		perr = st.panel_show_override(&st.cand_panel, fx.anchor_rect, fx.anchor_level)
	} else if initial_show || focus_moved || !panel.is_open(&st.cand_panel) {
		if !fx.has_anchor_rect && !fx.has_anchor_last_rect {
			perr = .Placement_Failed
		} else {
			_, perr = panel.show_selection_cocoa(&st.cand_panel, cocoa_sel, fx.anchor_level)
		}
	} else {
		perr = panel.refresh(&st.cand_panel)
	}
	if perr != .None {
		panel.hide_overlay(&st.cand_panel, clear_placement = (!fx.has_anchor_rect && !fx.has_anchor_last_rect) || perr == .Placement_Failed)
		st.last_panel_err = perr
		st.panel_draw_failures += 1
	} else {
		st.last_panel_err = .None
	}
}

@(private = "file")
fix_open_notice :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	msg: string,
	sel: UTF16_Range,
	initial_show := true,
) {
	if st == nil || entry == nil || fix_callback_aborted(st, entry) {
		return
	}
	fx := &entry.fix_state
	set_fix_status_copy(st, fx, msg)
	fx.notice_open = true
	if initial_show && client != nil {
		first_r, last_r, lvl, has_first, has_last := query_selection_cocoa_bounds(client, sel, "")
		if fix_callback_aborted(st, entry) {
			fx.notice_open = false
			return
		}
		fx.anchor_rect = first_r
		fx.anchor_last_rect = last_r
		fx.anchor_level = lvl
		fx.has_anchor_rect = has_first
		fx.has_anchor_last_rect = has_last
	}
	if !ensure_session_panel(st) {
		return
	}
	if serr := panel.set_rows(&st.cand_panel, nil, -1, fx.status_msg, TEXT_FIX_KEY_HINT_NOTICE); serr != .None {
		st.last_panel_err = serr
		st.panel_draw_failures += 1
		return
	}
	now := time.tick_now()
	need_present := initial_show ||
		!panel.is_open(&st.cand_panel) ||
		fx.last_progress_present._nsec == 0 ||
		time.tick_diff(fx.last_progress_present, now) >= FIX_PROGRESS_PRESENT_INTERVAL
	if need_present {
		fix_present_panel(st, entry, initial_show)
		fx.last_progress_present = time.tick_now()
	}
}

@(private = "file")
extract_snippet_before :: proc(src: string, byte_start: u32, max_runes: int) -> (s: string, clipped: bool) {
	end := min(int(byte_start), len(src))
	pos := end
	count := 0
	for pos > 0 && count < max_runes {
		r, w := utf8.decode_last_rune_in_string(src[:pos])
		if w <= 0 || r == '\n' || r == '\r' {
			break
		}
		pos -= w
		count += 1
	}
	return src[pos:end], pos > 0
}

@(private = "file")
extract_snippet_after :: proc(src: string, byte_end: u32, max_runes: int) -> (s: string, clipped: bool) {
	start := min(int(byte_end), len(src))
	pos := start
	count := 0
	for pos < len(src) && count < max_runes {
		r, w := utf8.decode_rune_in_string(src[pos:])
		if w <= 0 || r == '\n' || r == '\r' {
			break
		}
		pos += w
		count += 1
	}
	return src[start:pos], pos < len(src)
}

@(private = "package")
fix_has_bit :: proc "contextless" (mask: u32, idx: int) -> bool {
	if idx < 0 || idx >= 32 {
		return false
	}
	return (mask & (u32(1) << u32(idx))) != 0
}

// Rebuild panel rows for all findings in `Showing` (design 11.1: original -> proposal,
// gain as three levels, surrounding text snippet, plus applied/skipped state and key hints).
@(private = "file")
fix_sync_findings_panel :: proc(st: ^Session_Table, entry: ^Session_Entry, initial_show: bool) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	fx := &entry.fix_state
	if !ensure_session_panel(st) {
		return
	}
	n := min(len(fx.findings), int(fix.MAX_FINDINGS))
	if n == 0 {
		if serr := panel.set_rows(&st.cand_panel, nil, -1, fx.status_msg, TEXT_FIX_KEY_HINT_NOTICE); serr != .None {
			st.last_panel_err = serr
			st.panel_draw_failures += 1
			return
		}
		fix_present_panel(st, entry, initial_show)
		return
	}

	rows: [correct.MAX_FINDINGS]panel.Row
	text_builders: [correct.MAX_FINDINGS]strings.Builder
	anno_builders: [correct.MAX_FINDINGS]strings.Builder
	built_n := 0
	defer {
		for k in 0 ..< built_n {
			strings.builder_destroy(&text_builders[k])
			strings.builder_destroy(&anno_builders[k])
		}
	}

	for i in 0 ..< n {
		if _, err1 := strings.builder_init(&text_builders[i], st.allocator); err1 != .None {
			return
		}
		if _, err2 := strings.builder_init(&anno_builders[i], st.allocator); err2 != .None {
			strings.builder_destroy(&text_builders[i])
			return
		}
		built_n = i + 1

		f := &fx.findings[i]
		item := &fx.items[i]
		alt_idx := item.alt_choice
		if alt_idx < 0 || alt_idx >= len(f.alternatives) {
			alt_idx = 0
		}
		alt_surf := f.proposal
		alt_gain := f.gain
		if len(f.alternatives) > 0 {
			alt_surf = f.alternatives[alt_idx].surface
			alt_gain = f.alternatives[alt_idx].gain
		}
		if fix_has_bit(fx.sm.applied, i) && len(item.applied_surface) > 0 {
			alt_surf = item.applied_surface
		}

		tb := &text_builders[i]
		strings.write_string(tb, f.original)
		strings.write_string(tb, " → ")
		strings.write_string(tb, alt_surf)

		if len(fx.selected) > 0 {
			before, b_clip := extract_snippet_before(fx.selected, f.byte_start, 4)
			after, a_clip := extract_snippet_after(fx.selected, f.byte_end, 4)
			if len(before) > 0 || len(after) > 0 {
				strings.write_string(tb, "  （")
				if b_clip do strings.write_string(tb, "…")
				strings.write_string(tb, before)
				strings.write_string(tb, "・")
				strings.write_string(tb, after)
				if a_clip do strings.write_string(tb, "…")
				strings.write_string(tb, "）")
			}
		}

		ab := &anno_builders[i]
		if fix_has_bit(fx.sm.applied, i) {
			strings.write_string(ab, TEXT_FIX_APPLIED)
		} else if fix_has_bit(fx.sm.skipped, i) {
			strings.write_string(ab, TEXT_FIX_SKIPPED)
		} else {
			lvl := correct.gain_level(alt_gain, correct.DEFAULT_THRESHOLDS)
			strings.write_string(ab, gain_level_label(lvl))
			if len(f.alternatives) > 1 {
				strings.write_byte(ab, ' ')
				write_u64_dec(ab, u64(alt_idx + 1))
				strings.write_byte(ab, '/')
				write_u64_dec(ab, u64(len(f.alternatives)))
			}
		}

		rows[i] = panel.Row{
			text       = strings.to_string(tb^),
			annotation = strings.to_string(ab^),
		}
	}

	cursor := int(fx.sm.cursor)
	if cursor >= n {
		cursor = 0
	}
	if serr := panel.set_rows(&st.cand_panel, rows[:n], cursor, fx.status_msg, TEXT_FIX_KEY_HINT); serr != .None {
		st.last_panel_err = serr
		st.panel_draw_failures += 1
		return
	}
	fix_present_panel(st, entry, initial_show)
}

@(private = "file")
fix_update_progress_panel :: proc(st: ^Session_Table, entry: ^Session_Entry, initial_show: bool) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	fx := &entry.fix_state
	b: strings.Builder
	if _, err := strings.builder_init(&b, st.allocator); err != .None {
		return
	}
	defer strings.builder_destroy(&b)

	done_parts := u64(fx.checker.stats.parts_checked) +
		u64(fx.checker.stats.parts_partial) +
		u64(fx.checker.stats.parts_failed) +
		u64(fx.checker.stats.parts_skipped_tokens)
	total_parts := u64(fx.checker.stats.parts_total)
	write_fix_progress_text(&b, done_parts, total_parts)
	next_msg := strings.to_string(b)

	if !initial_show && next_msg == fx.status_msg {
		return
	}
	set_fix_status_copy(st, fx, next_msg)
	if !ensure_session_panel(st) {
		return
	}
	if serr := panel.set_rows(&st.cand_panel, nil, -1, fx.status_msg, TEXT_FIX_KEY_HINT_CHECKING); serr != .None {
		st.last_panel_err = serr
		st.panel_draw_failures += 1
		return
	}
	now := time.tick_now()
	need_present := initial_show ||
		!panel.is_open(&st.cand_panel) ||
		fx.last_progress_present._nsec == 0 ||
		time.tick_diff(fx.last_progress_present, now) >= FIX_PROGRESS_PRESENT_INTERVAL
	if need_present {
		fix_present_panel(st, entry, initial_show)
		fx.last_progress_present = time.tick_now()
	}
}

@(private = "file")
fix_finalize_findings :: proc(st: ^Session_Table, entry: ^Session_Entry, initial_show: bool) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	fx := &entry.fix_state
	fx.active_ticket = 0

	found_slice: []correct.Finding = nil
	if fx.checker_active {
		fx.stats = fx.checker.stats
		f_list, ferr := correct.findings(&fx.checker, st.allocator)
		if ferr == .None {
			found_slice = f_list
		}
		correct.checker_destroy(&fx.checker)
		fx.checker_active = false
	}

	if fx.findings != nil {
		correct.free_findings(fx.findings, st.allocator)
		fx.findings = nil
	}
	fx.findings = found_slice

	count := min(len(fx.findings), int(fix.MAX_FINDINGS))
	eligible_mask := u32(0)
	for i in 0 ..< count {
		f := fx.findings[i]
		if f.eligible {
			eligible_mask |= u32(1) << u32(i)
		}
		fx.items[i] = Fix_Item{
			cur_range  = UTF16_Range{location = fx.sel_origin_u16 + u64(f.utf16_start), length = u64(f.utf16_len)},
			alt_choice = 0,
		}
	}

	if msg, merr := correct.ui_status_message(fx.stats, count, st.allocator); merr == .None {
		set_fix_status_owned(st, fx, msg)
	}

	_ = fix.found(&fx.sm, u8(count), eligible_mask)
	// Context strings are no longer needed once checking has ended (design 13 privacy).
	if len(fx.left_ctx) > 0 {
		delete(fx.left_ctx, st.allocator)
		fx.left_ctx = ""
	}
	if len(fx.right_ctx) > 0 {
		delete(fx.right_ctx, st.allocator)
		fx.right_ctx = ""
	}
	if count == 0 {
		// core/fix transitioned to Idle; keep status-only notice open until Escape/typing/focus change.
		if len(fx.selected) > 0 {
			delete(fx.selected, st.allocator)
			fx.selected = ""
		}
		fx.notice_open = true
	} else {
		fix_update_focus_rect(st, entry, nil)
	}
	// Re-place cleanly when findings arrive so the full-size panel clears the selection and keeps finding 0 visible.
	fix_sync_findings_panel(st, entry, initial_show || count > 0)
}

@(private = "file")
fix_budget_expired :: proc(st: ^Session_Table, fx: ^Fix_State) -> bool {
	if fx.total_budget_ns > 0 && current_time_ns(st) - fx.start_mono_ns >= fx.total_budget_ns {
		return true
	}
	if fx.total_deadline._nsec != 0 && time.tick_diff(time.tick_now(), fx.total_deadline) <= 0 {
		return true
	}
	return false
}

@(private = "file")
fix_publish_next_batch :: proc(st: ^Session_Table, entry: ^Session_Entry, initial_show: bool) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	fx := &entry.fix_state
	if fx.sm.phase != .Checking || !fx.checker_active {
		return
	}
	if fix_budget_expired(st, fx) {
		correct.cut(&fx.checker)
		_ = fix.cut(&fx.sm)
		fix_finalize_findings(st, entry, initial_show)
		return
	}

	batch, has_batch := correct.next_batch(&fx.checker)
	if !has_batch {
		// All remaining parts had 0 alternatives (not an early stop: checker.stats.cut remains false).
		_ = fix.cut(&fx.sm)
		fix_finalize_findings(st, entry, initial_show)
		return
	}

	if st.model_worker == nil || !model_is_active(st) {
		correct.cut(&fx.checker)
		_ = fix.cut(&fx.sm)
		fix_finalize_findings(st, entry, initial_show)
		return
	}

	batch_ms := st.check_batch_deadline_ms if st.check_batch_deadline_ms > 0 else correct.BATCH_DEADLINE_MS
	now := time.tick_now()
	b_dead := time.tick_add(now, time.Duration(batch_ms) * time.Millisecond)
	deadline := b_dead
	if fx.total_deadline._nsec != 0 && time.tick_diff(deadline, fx.total_deadline) < 0 {
		deadline = fx.total_deadline
	}
	if fx.total_budget_ns > 0 {
		rem_ns := fx.total_budget_ns - (current_time_ns(st) - fx.start_mono_ns)
		if rem_ns <= 0 {
			correct.cut(&fx.checker)
			_ = fix.cut(&fx.sm)
			fix_finalize_findings(st, entry, initial_show)
			return
		}
		if rem_ns < i64(batch_ms) * 1_000_000 {
			syn_dead := time.tick_add(now, time.Duration(rem_ns))
			if time.tick_diff(deadline, syn_dead) < 0 {
				deadline = syn_dead
			}
		}
	}

	req := correct.batch_request(batch, deadline)
	meta := worker.Job_Meta{
		session_id = u64(entry.id),
		gen        = fx.sm.session,
		batch      = fx.sm.batch,
	}
	ticket, pok := worker.publish(st.model_worker, .Check, meta, req)
	if !pok {
		correct.cut(&fx.checker)
		_ = fix.cut(&fx.sm)
		fix_finalize_findings(st, entry, initial_show)
		return
	}

	fx.active_ticket = ticket
	st.check_batches_published += 1
	fix_update_progress_panel(st, entry, initial_show)
}

// Start a range correction check on the active selection (invoked from menu or shortcut).
session_start_check :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.has_sess || entry.closed || entry.closing {
		return false
	}
	if !entry.active && !entry.activating && !entry.pending_active {
		return false
	}
	if entry.in_flight > 0 || entry.activating {
		return deferred_queue_push(&entry.deferred, Deferred_Event{kind = .Start_Check})
	}
	if entry.deferred.len > 0 {
		pushed := deferred_queue_push(&entry.deferred, Deferred_Event{kind = .Start_Check})
		resume_deferred_drain(st, entry, client)
		return pushed
	}
	if !entry.active {
		return false
	}

	begin_entry_callback(entry, can_compose = true)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)

	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return false
	}
	return start_check_inside_callback(st, entry, gc)
}

@(private = "package")
start_check_inside_callback :: proc(st: ^Session_Table, entry: ^Session_Entry, gc: ^Client) -> bool {
	// End any previous check cleanly before starting a new one.
	fix_end_session(st, entry)

	if entry.input_mode == .Roman || fix_callback_aborted(st, entry) {
		return false
	}
	fg_ctx: Fix_Guard_Ctx
	fg_buf: Client
	fgc := fix_guarded_client(st, entry, gc, &fg_ctx, &fg_buf)

	if st.dict_error || st.eng == nil {
		fix_open_notice(st, entry, fgc, TEXT_FIX_NO_DICT, NOT_FOUND_RANGE)
		return true
	}
	if entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0 || entry.sess.comp.pending_insert > 0 {
		return false
	}

	// Enforces Word/Excel/PowerPoint exclusion before selectedRange is ever called (design 10.4).
	sel, supported := document_selection(fgc, st.allocator)
	if fix_callback_aborted(st, entry) {
		return false
	}
	if !supported {
		fix_open_notice(st, entry, fgc, TEXT_FIX_NO_DOC_ACCESS, NOT_FOUND_RANGE)
		return true
	}
	if sel.length == 0 {
		return false
	}

	if fgc != nil && fgc.marked_range != nil && !client_aborted(fgc) {
		mr, mr_ok := client_marked_range(fgc)
		if fix_callback_aborted(st, entry) {
			return false
		}
		if mr_ok && range_valid(mr) && mr.length > 0 {
			return false
		}
	}

	sel_text, rstat := read_range_exact(fgc, sel, st.allocator)
	if fix_callback_aborted(st, entry) {
		if len(sel_text) > 0 {
			delete(sel_text, st.allocator)
		}
		return false
	}
	if rstat != .Ok || len(sel_text) == 0 {
		if len(sel_text) > 0 {
			delete(sel_text, st.allocator)
		}
		fix_open_notice(st, entry, fgc, TEXT_FIX_READ_FAILED, sel)
		return true
	}

	first_r, last_r, lvl, has_first, has_last := query_selection_cocoa_bounds(fgc, sel, sel_text)
	if fix_callback_aborted(st, entry) {
		delete(sel_text, st.allocator)
		return false
	}

	sync_model_status_from_worker(st)
	has_model := st.model_worker != nil && model_is_active(st)
	if !has_model {
		delete(sel_text, st.allocator)
		msg, merr := correct.ui_status_message(correct.Check_Stats{no_model = true}, 0, st.allocator)
		if merr == .None {
			fix_open_notice(st, entry, fgc, msg, sel)
			delete(msg, st.allocator)
		} else {
			fix_open_notice(st, entry, fgc, TEXT_FIX_NO_MODEL, sel)
		}
		return true
	}

	ctx := Context_Result{}
	if st.use_context {
		ctx = read_context_around(fgc, sel.location, sel.location + sel.length, st.allocator, st.context_range)
		if fix_callback_aborted(st, entry) {
			delete(sel_text, st.allocator)
			destroy_context_result(&ctx, st.allocator)
			return false
		}
	}

	fx := &entry.fix_state
	fx.selected = sel_text
	fx.left_ctx = ctx.left
	fx.right_ctx = ctx.right
	fx.sel_origin_u16 = sel.location
	fx.expected_sel = sel
	fx.anchor_rect = first_r
	fx.anchor_last_rect = last_r
	fx.anchor_level = lvl
	fx.has_anchor_rect = has_first
	fx.has_anchor_last_rect = has_last

	snap := worker.snapshot(st.model_worker)
	max_toks := snap.max_tokens if snap.max_tokens > 0 else correct.DEFAULT_MAX_TOKENS
	cerr := correct.checker_init(
		&fx.checker,
		st.eng.dict,
		fx.selected,
		fx.left_ctx,
		fx.right_ctx,
		has_model = true,
		max_tokens = max_toks,
		thresholds = correct.DEFAULT_THRESHOLDS,
		allocator = st.allocator,
		defer_token_limit_to_worker = true,
		context_range = st.context_range,
	)
	if cerr != .None {
		notice := TEXT_FIX_TOO_LONG if cerr == .Text_Too_Long else TEXT_FIX_START_FAILED
		fix_clear_buffers(st, fx)
		fix_open_notice(st, entry, fgc, notice, sel)
		return true
	}
	fx.checker_active = true
	fx.model_want = snap.want

	parts := fx.checker.stats.parts_total
	if parts == 0 {
		fx.stats = fx.checker.stats
		correct.checker_destroy(&fx.checker)
		fx.checker_active = false
		msg, merr := correct.ui_status_message(fx.stats, 0, st.allocator)
		fix_clear_buffers(st, fx)
		if merr == .None {
			fix_open_notice(st, entry, fgc, msg, sel)
			delete(msg, st.allocator)
		} else {
			fix_open_notice(st, entry, fgc, TEXT_FIX_NO_FINDINGS_FALLBACK, sel)
		}
		return true
	}

	if !fix.begin(&fx.sm, parts) {
		fix_clear_buffers(st, fx)
		return false
	}

	total_ms := st.check_total_deadline_ms if st.check_total_deadline_ms > 0 else correct.TOTAL_DEADLINE_MS
	fx.start_tick = time.tick_now()
	fx.total_deadline = time.tick_add(fx.start_tick, time.Duration(total_ms) * time.Millisecond)
	fx.start_mono_ns = current_time_ns(st)
	fx.total_budget_ns = i64(total_ms) * 1_000_000

	fix_publish_next_batch(st, entry, initial_show = true)
	return true
}

// Immediately stop any active check whose model configuration changed (design 10.2).
@(private = "package")
fix_host_on_model_change :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized || st.model_worker == nil {
		return
	}
	snap := worker.snapshot(st.model_worker)
	for _, entry in st.entries {
		if entry == nil || entry.closed {
			continue
		}
		fx := &entry.fix_state
		if fx.sm.phase != .Checking {
			continue
		}
		if snap.want != fx.model_want || snap.model_state == .Off {
			if fx.active_ticket != 0 {
				_ = worker.invalidate(st.model_worker, fx.active_ticket)
				fx.active_ticket = 0
			}
			if fx.checker_active {
				correct.cut(&fx.checker)
			}
			_ = fix.cut(&fx.sm)
			fix_finalize_findings(st, entry, initial_show = false)
		}
	}
}

// Deliver one `.Check` worker result on the main thread (caller frees `res`).
@(private = "package")
fix_host_on_result :: proc(st: ^Session_Table, res: ^worker.Result) {
	if st == nil || !st.initialized || res == nil || res.kind != .Check {
		return
	}
	id := Session_ID(res.meta.session_id)
	entry, found := session_table_lookup(st, id)
	if !found || !entry.active || entry.closed || entry.in_flight > 0 {
		st.check_results_ignored += 1
		return
	}
	if st.is_secure_input != nil && st.is_secure_input() {
		fix_end_session(st, entry)
		st.check_results_ignored += 1
		return
	}

	fx := &entry.fix_state
	if fx.sm.phase != .Checking || !fx.checker_active {
		st.check_results_ignored += 1
		return
	}
	if res.meta.gen != fx.sm.session || res.meta.batch != fx.sm.batch {
		st.check_results_ignored += 1
		return
	}
	if fx.active_ticket != 0 && res.ticket != fx.active_ticket {
		st.check_results_ignored += 1
		return
	}
	if res.ticket == fx.active_ticket {
		fx.active_ticket = 0
	}

	snap := worker.snapshot(st.model_worker) if st.model_worker != nil else worker.Snapshot{}
	model_changed := (snap.want != fx.model_want)
	model_off := (st.model_worker == nil || snap.model_state == .Off)

	// Model reload/change or superseded check stops early and reports n of m parts checked (design 10.2).
	if model_changed || res.status == .Cancelled || res.delivery == .Drop || res.status == .Stale {
		correct.cut(&fx.checker)
		_ = fix.cut(&fx.sm)
		fix_finalize_findings(st, entry, initial_show = false)
		return
	}

	st.check_results_received += 1
	batch_ok := false
	last_of_part := fx.checker.cur_batch.last_of_part

	if res.status == .Too_Long {
		_, _ = correct.apply_batch_over_budget(&fx.checker)
		last_of_part = true
		batch_ok = false
	} else {
		prev_done := fx.checker.stats.batches_done
		mstat: model.Status
		scores: []model.Score = nil
		switch res.status {
		case .Scores:
			if res.delivery == .Scores {
				mstat = .Done
				scores = worker.result_scores(res)
			} else {
				mstat = .Failed
			}
		case .Deadline:
			mstat = .Deadline
		case .Cancelled:
			mstat = .Cancelled
		case .Failed, .Invalid, .Stale, .Too_Long:
			mstat = .Failed
		}
		part_fin, _ := correct.apply_batch_result(&fx.checker, mstat, scores)
		last_of_part = part_fin
		batch_ok = (fx.checker.stats.batches_done > prev_done)
	}

	next := fix.batch_done(&fx.sm, res.meta.gen, res.meta.batch, batch_ok, last_of_part)
	switch next {
	case .Ignore:
		st.check_results_ignored += 1
	case .Finished:
		fix_finalize_findings(st, entry, initial_show = false)
	case .Publish:
		if model_off || fix_budget_expired(st, fx) {
			correct.cut(&fx.checker)
			_ = fix.cut(&fx.sm)
			fix_finalize_findings(st, entry, initial_show = false)
		} else {
			fix_publish_next_batch(st, entry, initial_show = false)
		}
	}
}

@(private = "file")
set_fix_failure_status :: proc(st: ^Session_Table, fx: ^Fix_State, idx: int, is_revert: bool, reason: string) {
	b: strings.Builder
	if _, err := strings.builder_init(&b, st.allocator); err != .None {
		return
	}
	defer strings.builder_destroy(&b)
	write_fix_failure_text(&b, idx, is_revert, reason)
	set_fix_status_copy(st, fx, strings.to_string(b))
}

@(private = "file")
set_fix_summary_status :: proc(st: ^Session_Table, fx: ^Fix_State) {
	if msg, merr := correct.ui_status_message(fx.stats, len(fx.findings), st.allocator); merr == .None {
		set_fix_status_owned(st, fx, msg)
	}
}

// Shift all finding ranges in selection-relative UTF-16 coordinates (bounded by the
// 2,000-character selection << 2 * MAX_TEXT_BYTES) using Lean-verified core/text.shift_range,
// then restore `fx.sel_origin_u16` (L1).
@(private = "package")
compute_shifted_fix_ranges :: proc(
	fx: ^Fix_State,
	idx: int,
	new_text: string,
	out_ranges: ^[correct.MAX_FINDINGS]UTF16_Range,
) -> bool {
	n := min(len(fx.findings), int(fix.MAX_FINDINGS))
	if idx < 0 || idx >= n {
		return false
	}
	origin := fx.sel_origin_u16
	old_range := fx.items[idx].cur_range
	if !range_valid(old_range) || old_range.location < origin {
		return false
	}
	new_u16, len_ok := utf16_len_of_utf8(new_text)
	if !len_ok || new_u16 == 0 {
		return false
	}
	target_after := UTF16_Range{location = old_range.location, length = u64(new_u16)}
	if !range_valid(target_after) {
		return false
	}
	rel_edit := UTF16_Range{location = old_range.location - origin, length = old_range.length}
	for j in 0 ..< n {
		if j == idx {
			out_ranges[j] = target_after
			continue
		}
		cur := fx.items[j].cur_range
		if !range_valid(cur) || cur.location < origin {
			return false
		}
		rel_r := UTF16_Range{location = cur.location - origin, length = cur.length}
		sr, sok := shift_utf16_range(rel_r, rel_edit, new_text)
		if !sok {
			return false
		}
		if sr.location > (NOT_FOUND - 1) - origin {
			return false
		}
		abs_sr := UTF16_Range{location = origin + sr.location, length = sr.length}
		if !range_valid(abs_sr) {
			return false
		}
		out_ranges[j] = abs_sr
	}
	return true
}

// Execute `core/fix` Applying steps (`Verify -> Replace -> ... -> Done/Failed`) against `gc`.
// Enforces read-back verification before every write (`verify_first`), guarded replacement (`replace_exact`),
// and selection-relative range shifting through Lean-verified `core/text.shift_range` (`shift_utf16_range`).
@(private = "file")
run_fix_apply_steps :: proc(st: ^Session_Table, entry: ^Session_Entry, gc: ^Client, initial_step: fix.Step) {
	fx := &entry.fix_state
	fg_ctx: Fix_Guard_Ctx
	fg_buf: Client
	fgc := fix_guarded_client(st, entry, gc, &fg_ctx, &fg_buf)

	step := initial_step
	for step == .Verify {
		if fix_callback_aborted(st, entry) || client_aborted(fgc) {
			_ = fix.end(&fx.sm)
			return
		}
		idx := int(fx.sm.target)
		if idx < 0 || idx >= len(fx.findings) {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, max(idx, 0), fx.sm.apply_mode == .Revert, TEXT_FIX_REASON_INVALID_INDEX)
			return
		}
		f := &fx.findings[idx]
		item := &fx.items[idx]
		is_revert := (fx.sm.apply_mode == .Revert)

		expected_text: string
		new_text: string
		chosen_alt := 0
		if is_revert {
			expected_text = item.applied_surface
			new_text = f.original
		} else {
			// Offer (b) All_Eligible applies the top eligible proposal; Offer (c) One applies the user's chosen alt.
			chosen_alt = 0 if fx.sm.apply_mode == .All_Eligible else item.alt_choice
			if chosen_alt < 0 || chosen_alt >= len(f.alternatives) {
				chosen_alt = 0
			}
			expected_text = f.original
			new_text = f.alternatives[chosen_alt].surface if len(f.alternatives) > 0 else f.proposal
		}

		if len(expected_text) == 0 || len(new_text) == 0 {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, TEXT_FIX_REASON_READBACK)
			return
		}

		// Clone expected_text and new_text locally before any client call (H1).
		expected_owned, exp_err := strings.clone(expected_text, st.allocator)
		if exp_err != .None {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, TEXT_FIX_REASON_OOM)
			return
		}
		defer delete(expected_owned, st.allocator)

		new_owned, new_err := strings.clone(new_text, st.allocator)
		if new_err != .None {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, TEXT_FIX_REASON_OOM)
			return
		}
		defer delete(new_owned, st.allocator)

		// Step 1: Verify exact document read-back before replacing (`verify_first`).
		verify_ok := false
		if supports_document_access(fgc, st.allocator) {
			vstat := verify_exact(fgc, item.cur_range, expected_owned, st.allocator)
			verify_ok = (vstat == .Ok)
		}
		if fix_callback_aborted(st, entry) || client_aborted(fgc) {
			_ = fix.end(&fx.sm)
			return
		}

		if !verify_ok {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, TEXT_FIX_REASON_READBACK)
			return
		}

		// Pre-validate all selection-relative range shifts before mutating the document (L1).
		new_ranges: [correct.MAX_FINDINGS]UTF16_Range
		if !compute_shifted_fix_ranges(fx, idx, new_owned, &new_ranges) {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, TEXT_FIX_REASON_RANGE_SHIFT)
			return
		}

		step = fix.verified(&fx.sm, true)
		if step != .Replace {
			set_fix_failure_status(st, fx, idx, is_revert, TEXT_FIX_REASON_READBACK)
			return
		}

		// Step 2: Execute guarded replacement (`replace_exact` checks pre/post target, neighbors, and selection).
		rres := replace_exact(fgc, item.cur_range, expected_owned, new_owned, st.allocator)
		if fix_callback_aborted(st, entry) || client_aborted(fgc) {
			_ = fix.end(&fx.sm)
			return
		}
		replace_ok := (rres.status == .Ok)

		if replace_ok {
			n := min(len(fx.findings), int(fix.MAX_FINDINGS))
			new_ranges[idx] = rres.new_range
			for j in 0 ..< n {
				fx.items[j].cur_range = new_ranges[j]
			}
			if is_revert {
				item.applied_surface = ""
			} else {
				item.alt_choice = chosen_alt
				item.applied_alt = chosen_alt
				item.applied_surface = new_text
			}
			if post_sel, post_ok := document_selection(fgc, st.allocator); post_ok {
				fx.expected_sel = post_sel
			}
			if fix_callback_aborted(st, entry) || client_aborted(fgc) {
				_ = fix.end(&fx.sm)
				return
			}
		}

		step = fix.replaced(&fx.sm, replace_ok)
		if !replace_ok {
			set_fix_failure_status(st, fx, idx, is_revert, replace_status_reason(rres.status))
			return
		}
	}
	if step == .Done {
		set_fix_summary_status(st, fx)
	}
}

@(private = "file")
fix_move_to_index :: proc(fx: ^Fix_State, target_idx: int) {
	if fx.sm.phase != .Showing || target_idx < 0 || target_idx >= int(fx.sm.count) {
		return
	}
	for _ in 0 ..< int(fx.sm.count) {
		if int(fx.sm.cursor) == target_idx {
			break
		}
		_ = fix.move(&fx.sm, .Next)
	}
}

@(private = "file")
fix_selection_unchanged :: proc(st: ^Session_Table, fx: ^Fix_State, gc: ^Client) -> bool {
	if gc == nil || !range_valid(fx.expected_sel) {
		return false
	}
	cur_sel, sel_ok := document_selection(gc, st.allocator)
	return sel_ok && cur_sel == fx.expected_sel
}

// Handle a key event while a range-correction flow or notice is open (design 10.2, 10.3, 11.1).
// Returns `(handled = true, consumed = ...)` when the key was handled by the correction flow;
// returns `(handled = false, consumed = false)` after ending the flow so normal typing runs on the key.
@(private = "package")
fix_handle_key :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	key: engine.Key,
) -> (handled: bool, consumed: bool) {
	if st == nil || entry == nil || entry.closed {
		return false, false
	}
	fx := &entry.fix_state
	if fx.sm.phase == .Idle && !fx.notice_open {
		return false, false
	}

	// Status-only notice (no model, no findings, no doc access, too long, etc.):
	// Escape, and unmodified a/z/Return close the notice and are consumed so selected text is
	// not overwritten by a letter or line break; all other keys close and pass on as before (U4).
	if fx.sm.phase == .Idle && fx.notice_open {
		fix_end_session(st, entry)
		if key.kind == .Escape && !(.Command in key.mods) && !(.Control in key.mods) {
			return true, true
		}
		if key.mods == {} {
			if key.kind == .Enter {
				return true, true
			}
			if key.kind == .Char && (key.r == 'a' || key.r == 'A' || key.r == 'z' || key.r == 'Z') {
				return true, true
			}
		}
		return false, false
	}

	// Checking phase: Escape stops and closes; any other key ends the check and falls through to typing (design 10.2).
	if fx.sm.phase == .Checking {
		fix_end_session(st, entry)
		if key.kind == .Escape && !(.Command in key.mods) && !(.Control in key.mods) {
			return true, true
		}
		return false, false
	}

	// Showing phase: Escape always closes cleanly.
	if key.kind == .Escape && !(.Command in key.mods) && !(.Control in key.mods) {
		fix_end_session(st, entry)
		return true, true
	}

	// Detect an external selection change before handling any navigation/apply/revert command (design 10.3 edit_ends).
	sel_same := fix_selection_unchanged(st, fx, gc)
	if fix_callback_aborted(st, entry) {
		if !entry.closed {
			fix_end_session(st, entry)
		}
		return true, false
	}
	if !sel_same {
		fix_end_session(st, entry)
		return false, false
	}

	// Any Command/Control key ends the flow and falls through.
	if .Command in key.mods || .Control in key.mods {
		fix_end_session(st, entry)
		return false, false
	}

	switch key.kind {
	case .Up:
		_ = fix.move(&fx.sm, .Prev)
		if st.panel_initialized {
			_ = panel.select_index(&st.cand_panel, int(fx.sm.cursor))
			fix_update_focus_rect(st, entry, gc)
			fix_present_panel(st, entry, initial_show = false, focus_moved = true)
		}
		return true, true
	case .Down:
		_ = fix.move(&fx.sm, .Next)
		if st.panel_initialized {
			_ = panel.select_index(&st.cand_panel, int(fx.sm.cursor))
			fix_update_focus_rect(st, entry, gc)
			fix_present_panel(st, entry, initial_show = false, focus_moved = true)
		}
		return true, true
	case .Page_Up:
		if st.panel_initialized && panel.move(&st.cand_panel, .Page_Up) {
			fix_move_to_index(fx, panel.focused(&st.cand_panel))
			fix_update_focus_rect(st, entry, gc)
			fix_present_panel(st, entry, initial_show = false, focus_moved = true)
		}
		return true, true
	case .Page_Down:
		if st.panel_initialized && panel.move(&st.cand_panel, .Page_Down) {
			fix_move_to_index(fx, panel.focused(&st.cand_panel))
			fix_update_focus_rect(st, entry, gc)
			fix_present_panel(st, entry, initial_show = false, focus_moved = true)
		}
		return true, true
	case .Left:
		idx := int(fx.sm.cursor)
		if idx >= 0 && idx < len(fx.findings) && !fix_has_bit(fx.sm.applied + fx.sm.skipped, idx) {
			nalts := len(fx.findings[idx].alternatives)
			if nalts > 1 {
				fx.items[idx].alt_choice = (fx.items[idx].alt_choice + nalts - 1) % nalts
				fix_sync_findings_panel(st, entry, initial_show = false)
			}
		}
		return true, true
	case .Right:
		idx := int(fx.sm.cursor)
		if idx >= 0 && idx < len(fx.findings) && !fix_has_bit(fx.sm.applied + fx.sm.skipped, idx) {
			nalts := len(fx.findings[idx].alternatives)
			if nalts > 1 {
				fx.items[idx].alt_choice = (fx.items[idx].alt_choice + 1) % nalts
				fix_sync_findings_panel(st, entry, initial_show = false)
			}
		}
		return true, true
	case .Enter:
		step := fix.apply_one(&fx.sm)
		if step == .Verify {
			run_fix_apply_steps(st, entry, gc, step)
			if !fix_callback_aborted(st, entry) {
				fix_sync_findings_panel(st, entry, initial_show = false)
			}
		}
		return true, true
	case .Char:
		if (key.r == 'a' || key.r == 'A') && key.mods == {} {
			step := fix.apply_all_eligible(&fx.sm)
			if step == .Verify {
				run_fix_apply_steps(st, entry, gc, step)
				if !fix_callback_aborted(st, entry) {
					fix_sync_findings_panel(st, entry, initial_show = false)
				}
			} else {
				msg := TEXT_FIX_NO_ELIGIBLE if fx.sm.eligible == 0 else TEXT_FIX_ALL_ELIGIBLE_DONE
				set_fix_status_copy(st, fx, msg)
				if !fix_callback_aborted(st, entry) {
					fix_sync_findings_panel(st, entry, initial_show = false)
				}
			}
			return true, true
		}
		if (key.r == 'z' || key.r == 'Z') && key.mods == {} {
			step := fix.revert(&fx.sm)
			if step == .Verify {
				run_fix_apply_steps(st, entry, gc, step)
				if !fix_callback_aborted(st, entry) {
					fix_sync_findings_panel(st, entry, initial_show = false)
				}
			}
			return true, true
		}
		// Any other typed character ends the flow and begins normal typing.
		fix_end_session(st, entry)
		return false, false
	case .Backspace, .Space, .Escape, .Commit, .Undo, .Pass_Mod, .Take_Prediction:
		fix_end_session(st, entry)
		return false, false
	}
	fix_end_session(st, entry)
	return false, false
}

@(private = "package")
fix_panel_on_click :: proc(st: ^Session_Table, entry: ^Session_Entry, gc: ^Client, row_idx: int) {
	if st == nil || entry == nil || fix_callback_aborted(st, entry) {
		return
	}
	fx := &entry.fix_state
	if fx.sm.phase != .Showing || row_idx < 0 || row_idx >= int(fx.sm.count) {
		return
	}
	if !fix_selection_unchanged(st, fx, gc) {
		if !entry.closed {
			fix_end_session(st, entry)
		}
		return
	}
	if fix_callback_aborted(st, entry) {
		if !entry.closed {
			fix_end_session(st, entry)
		}
		return
	}
	fix_move_to_index(fx, row_idx)
	step := fix.apply_one(&fx.sm)
	if step == .Verify {
		run_fix_apply_steps(st, entry, gc, step)
	}
	if !fix_callback_aborted(st, entry) {
		fix_sync_findings_panel(st, entry, initial_show = false)
	}
}

@(private = "package")
fix_panel_on_hover :: proc(st: ^Session_Table, entry: ^Session_Entry, row_idx: int) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	fx := &entry.fix_state
	if fx.sm.phase != .Showing || row_idx < 0 || row_idx >= int(fx.sm.count) {
		return
	}
	fix_move_to_index(fx, row_idx)
	if st.panel_initialized {
		_ = panel.select_index(&st.cand_panel, int(fx.sm.cursor))
		fix_update_focus_rect(st, entry, nil)
		fix_present_panel(st, entry, initial_show = false, focus_moved = true)
	}
}

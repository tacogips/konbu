package imk

import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/fix"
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
	anchor_level:          i32,
	has_anchor_rect:       bool,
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
	fx.anchor_level = 0
	fx.has_anchor_rect = false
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
		entry.deferred_deactivate || entry.deferred_commit ||
		entry.deferred_secure_check || entry.deferred_mode_pending {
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
query_selection_cocoa_rect :: proc(client: ^Client, sel: UTF16_Range) -> (rect: panel.Rect, level: i32, has_rect: bool) {
	level = i32(101)
	if client == nil || client_aborted(client) {
		return {}, level, false
	}
	if client.window_level != nil {
		if lvl, ok := client.window_level(client.data); ok {
			level = lvl + 1 if lvl < max(i32) else max(i32)
		}
	}
	if client_aborted(client) || client.first_rect == nil {
		return {}, level, false
	}
	req := UTF16_Range{location = sel.location, length = 0} if range_valid(sel) else UTF16_Range{location = 0, length = 0}
	r, _, r_ok := client.first_rect(client.data, req)
	if client_aborted(client) || !r_ok {
		return {}, level, false
	}
	return panel.Rect{x = r.x, y = r.y, w = r.w, h = r.h}, level, true
}

@(private = "file")
fix_present_panel :: proc(st: ^Session_Table, entry: ^Session_Entry, initial_show: bool) {
	if st == nil || entry == nil || entry.closed || !st.panel_initialized {
		return
	}
	fx := &entry.fix_state
	st.panel_owner = entry.id
	st.panel_mode = .Fix
	st.panel_cands_gen = 0

	perr: panel.Error
	if st.panel_show_override != nil {
		perr = st.panel_show_override(&st.cand_panel, fx.anchor_rect, fx.anchor_level)
	} else if initial_show || !panel.is_open(&st.cand_panel) {
		if !fx.has_anchor_rect {
			perr = .Placement_Failed
		} else {
			_, perr = panel.show_cocoa(&st.cand_panel, fx.anchor_rect, fx.anchor_level)
		}
	} else {
		perr = panel.refresh(&st.cand_panel)
	}
	if perr != .None {
		panel.hide_overlay(&st.cand_panel, clear_placement = !fx.has_anchor_rect || perr == .Placement_Failed)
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
		rect, lvl, has_r := query_selection_cocoa_rect(client, sel)
		if fix_callback_aborted(st, entry) {
			fx.notice_open = false
			return
		}
		fx.anchor_rect = rect
		fx.anchor_level = lvl
		fx.has_anchor_rect = has_r
	}
	if !ensure_session_panel(st) {
		return
	}
	if serr := panel.set_rows(&st.cand_panel, nil, -1, fx.status_msg); serr != .None {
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

@(private = "file")
gain_level_label :: proc "contextless" (lvl: correct.Gain_Level) -> string {
	switch lvl {
	case .High:
		return "High"
	case .Medium:
		return "Med"
	case .Low:
		return "Low"
	}
	return "Low"
}

@(private = "package")
fix_has_bit :: proc "contextless" (mask: u32, idx: int) -> bool {
	if idx < 0 || idx >= 32 {
		return false
	}
	return (mask & (u32(1) << u32(idx))) != 0
}

// Rebuild panel rows for all findings in `Showing` (design 11.1: original -> proposal,
// gain as three levels, surrounding text snippet, plus [Applied] / [Skipped] state).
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
		if serr := panel.set_rows(&st.cand_panel, nil, -1, fx.status_msg); serr != .None {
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
				strings.write_string(tb, "  (")
				if b_clip do strings.write_string(tb, "…")
				strings.write_string(tb, before)
				strings.write_string(tb, "·")
				strings.write_string(tb, after)
				if a_clip do strings.write_string(tb, "…")
				strings.write_byte(tb, ')')
			}
		}

		ab := &anno_builders[i]
		if fix_has_bit(fx.sm.applied, i) {
			strings.write_string(ab, "Applied")
		} else if fix_has_bit(fx.sm.skipped, i) {
			strings.write_string(ab, "Skipped")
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
	if serr := panel.set_rows(&st.cand_panel, rows[:n], cursor, fx.status_msg); serr != .None {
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
	strings.write_string(&b, "Checking ")
	write_u64_dec(&b, done_parts)
	strings.write_string(&b, " of ")
	write_u64_dec(&b, total_parts)
	strings.write_string(&b, " parts...")
	next_msg := strings.to_string(b)

	if !initial_show && next_msg == fx.status_msg {
		return
	}
	set_fix_status_copy(st, fx, next_msg)
	if !ensure_session_panel(st) {
		return
	}
	if serr := panel.set_rows(&st.cand_panel, nil, -1, fx.status_msg); serr != .None {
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

	if msg, merr := correct.status_message(fx.stats, count, st.allocator); merr == .None {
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
	}
	fix_sync_findings_panel(st, entry, initial_show)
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
	if !ok || !entry.active || !entry.has_sess || entry.closed {
		return false
	}
	if entry.in_flight > 0 {
		return false
	}

	begin_entry_callback(entry)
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
		fix_open_notice(st, entry, fgc, "Dictionary unavailable; check is not possible.", NOT_FOUND_RANGE)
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
		fix_open_notice(st, entry, fgc, "Document access unavailable; no check is possible here.", NOT_FOUND_RANGE)
		return true
	}
	if sel.length == 0 {
		return false
	}

	if fgc != nil && fgc.marked_range != nil && !client_aborted(fgc) {
		mr, mr_ok := fgc.marked_range(fgc.data)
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
		fix_open_notice(st, entry, fgc, "Could not read selected text safely.", sel)
		return true
	}

	rect, lvl, has_rect := query_selection_cocoa_rect(fgc, sel)
	if fix_callback_aborted(st, entry) {
		delete(sel_text, st.allocator)
		return false
	}

	sync_model_status_from_worker(st)
	has_model := st.model_worker != nil && model_is_active(st)
	if !has_model {
		delete(sel_text, st.allocator)
		msg, merr := correct.status_message(correct.Check_Stats{no_model = true}, 0, st.allocator)
		if merr == .None {
			fix_open_notice(st, entry, fgc, msg, sel)
			delete(msg, st.allocator)
		} else {
			fix_open_notice(st, entry, fgc, "No model available; check is not possible.", sel)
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
	fx.anchor_rect = rect
	fx.anchor_level = lvl
	fx.has_anchor_rect = has_rect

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
		notice := "Selection exceeds 2,000-character limit." if cerr == .Text_Too_Long else "Check could not be started."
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
		msg, merr := correct.status_message(fx.stats, 0, st.allocator)
		fix_clear_buffers(st, fx)
		if merr == .None {
			fix_open_notice(st, entry, fgc, msg, sel)
			delete(msg, st.allocator)
		} else {
			fix_open_notice(st, entry, fgc, "No findings (0 skipped characters)", sel)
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
replace_status_reason :: proc "contextless" (s: Replace_Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .No_Document_Access:
		return "no document access"
	case .Invalid_Range:
		return "invalid range"
	case .Pre_Read_Failed:
		return "pre-read failed"
	case .Pre_Text_Mismatch:
		return "text changed"
	case .Insert_Failed:
		return "insert failed"
	case .Post_Read_Failed:
		return "post-read failed"
	case .Post_Text_Mismatch:
		return "replacement range not honoured"
	}
	return "replacement failed"
}

@(private = "file")
set_fix_failure_status :: proc(st: ^Session_Table, fx: ^Fix_State, idx: int, is_revert: bool, reason: string) {
	b: strings.Builder
	if _, err := strings.builder_init(&b, st.allocator); err != .None {
		return
	}
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "Failed to revert finding " if is_revert else "Failed to replace finding ")
	write_u64_dec(&b, u64(idx + 1))
	strings.write_string(&b, " (")
	strings.write_string(&b, reason)
	strings.write_byte(&b, ')')
	set_fix_status_copy(st, fx, strings.to_string(b))
}

@(private = "file")
set_fix_summary_status :: proc(st: ^Session_Table, fx: ^Fix_State) {
	if msg, merr := correct.status_message(fx.stats, len(fx.findings), st.allocator); merr == .None {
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
			set_fix_failure_status(st, fx, max(idx, 0), fx.sm.apply_mode == .Revert, "invalid index")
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
			set_fix_failure_status(st, fx, idx, is_revert, "text changed or read-back failed")
			return
		}

		// Clone expected_text and new_text locally before any client call (H1).
		expected_owned, exp_err := strings.clone(expected_text, st.allocator)
		if exp_err != .None {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, "out of memory")
			return
		}
		defer delete(expected_owned, st.allocator)

		new_owned, new_err := strings.clone(new_text, st.allocator)
		if new_err != .None {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, "out of memory")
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
			set_fix_failure_status(st, fx, idx, is_revert, "text changed or read-back failed")
			return
		}

		// Pre-validate all selection-relative range shifts before mutating the document (L1).
		new_ranges: [correct.MAX_FINDINGS]UTF16_Range
		if !compute_shifted_fix_ranges(fx, idx, new_owned, &new_ranges) {
			_ = fix.verified(&fx.sm, false)
			set_fix_failure_status(st, fx, idx, is_revert, "range shift failed")
			return
		}

		step = fix.verified(&fx.sm, true)
		if step != .Replace {
			set_fix_failure_status(st, fx, idx, is_revert, "text changed or read-back failed")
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

	// Status-only notice (no model, no findings, no doc access, etc.): Escape closes, other keys end & fall through.
	if fx.sm.phase == .Idle && fx.notice_open {
		fix_end_session(st, entry)
		if key.kind == .Escape && !(.Command in key.mods) && !(.Control in key.mods) {
			return true, true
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
			fix_present_panel(st, entry, initial_show = false)
		}
		return true, true
	case .Down:
		_ = fix.move(&fx.sm, .Next)
		if st.panel_initialized {
			_ = panel.select_index(&st.cand_panel, int(fx.sm.cursor))
			fix_present_panel(st, entry, initial_show = false)
		}
		return true, true
	case .Page_Up:
		if st.panel_initialized && panel.move(&st.cand_panel, .Page_Up) {
			fix_move_to_index(fx, panel.focused(&st.cand_panel))
			fix_present_panel(st, entry, initial_show = false)
		}
		return true, true
	case .Page_Down:
		if st.panel_initialized && panel.move(&st.cand_panel, .Page_Down) {
			fix_move_to_index(fx, panel.focused(&st.cand_panel))
			fix_present_panel(st, entry, initial_show = false)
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
	case .Backspace, .Space, .Escape, .Commit, .Undo, .Pass_Mod:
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
		fix_present_panel(st, entry, initial_show = false)
	}
}

// Owns the candidate window and synchronizes its visible rows, caret placement, and interactions
// with the active session.
package imk

import "konbu:engine"
import "konbu:panel"

@(private = "package")
FALLBACK_WINDOW_LEVEL :: i32(101)

// Hide the shared candidate/findings panel when owned by `id` (or unconditionally when `id == 0`).
session_hide_panel :: proc(st: ^Session_Table, id: Session_ID) {
	if st == nil {
		return
	}
	if id == 0 || st.panel_owner == id {
		if st.panel_initialized {
			panel.hide(&st.cand_panel)
		}
		st.panel_owner = 0
		st.panel_mode = .None
		st.panel_cands_gen = 0
	}
}

@(private = "package")
sync_panel_for_session :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	move_key: engine.Key_Kind,
) {
	if st == nil || entry == nil || !entry.has_sess {
		return
	}
	if entry.sess.comp.mode != .Choose {
		if st.panel_mode != .Fix && !(st.panel_mode == .Predict && entry.predict_display == .Panel) {
			session_hide_panel(st, entry.id)
		}
		return
	}
	seg_cands, focused_cand := engine.session_seg_candidates(&entry.sess)
	if len(seg_cands) == 0 {
		if st.panel_mode != .Fix {
			session_hide_panel(st, entry.id)
		}
		return
	}
	if !ensure_session_panel(st) {
		return
	}

	need_reload := st.panel_owner != entry.id || st.panel_mode != .Candidates || st.panel_cands_gen != entry.sess.seg_cands_gen
	if need_reload {
		stack_rows: [64]panel.Row
		rows: []panel.Row
		heap_rows: []panel.Row
		if len(seg_cands) <= len(stack_rows) {
			rows = stack_rows[:len(seg_cands)]
		} else {
			alloc_rows, aerr := make([]panel.Row, len(seg_cands), st.allocator)
			if aerr != .None {
				session_hide_panel(st, entry.id)
				st.last_panel_err = .Out_Of_Memory
				st.panel_draw_failures += 1
				return
			}
			heap_rows = alloc_rows
			rows = alloc_rows
		}
		defer if heap_rows != nil {
			delete(heap_rows, st.allocator)
		}
		for c, i in seg_cands {
			rows[i] = panel.Row{
				text       = c.surface,
				annotation = seg_cand_annotation(c.kind),
				show_whole = c.kind == .User_Dict,
			}
		}
		status, hint := "", ""
		if entry.sess.words.count > 1 {
			status = entry.sess.display_segs[entry.sess.focused_seg].reading
			hint = "← → 文節　⌥← → 単語　↑ ↓ 候補　↩ 確定"
			if entry.sess.words.by_word do hint = "← → 単語　↑ ↓ 候補　↩ 確定"
		}
		if serr := panel.set_rows(&st.cand_panel, rows, focused_cand, status, hint); serr != .None {
			session_hide_panel(st, entry.id)
			st.last_panel_err = serr
			st.panel_draw_failures += 1
			return
		}
		st.panel_owner = entry.id
		st.panel_mode = .Candidates
		show_word_columns(&st.cand_panel, &entry.sess)
		st.panel_cands_gen = entry.sess.seg_cands_gen
		engine.session_set_cand_scroll(&entry.sess, panel.current_page(&st.cand_panel).first_visible)

		cocoa_rect, level, has_rect := query_caret_cocoa_rect(entry, client)
		perr: panel.Error
		if st.panel_show_override != nil {
			perr = st.panel_show_override(&st.cand_panel, cocoa_rect, level)
		} else if !has_rect {
			perr = .Placement_Failed
		} else {
			_, perr = panel.show_cocoa(&st.cand_panel, cocoa_rect, level)
		}
		if perr != .None {
			panel.hide_overlay(&st.cand_panel, clear_placement = !has_rect || perr == .Placement_Failed)
			st.last_panel_err = perr
			st.panel_draw_failures += 1
		} else {
			st.last_panel_err = .None
		}
		return
	}

	// Same candidate list: step popup.List in lockstep with engine.Session so paging and
	// visible digit mapping stay exact even if drawing fails.
	switch move_key {
	case .Down, .Space:
		_ = panel.move(&st.cand_panel, .Down)
	case .Up:
		_ = panel.move(&st.cand_panel, .Up)
	case .Page_Down:
		_ = panel.move(&st.cand_panel, .Page_Down)
	case .Page_Up:
		_ = panel.move(&st.cand_panel, .Page_Up)
	case .Char, .Backspace, .Enter, .Escape, .Left, .Right, .Commit, .Undo, .Pass_Mod, .Take_Prediction:
	}
	if panel.focused(&st.cand_panel) != focused_cand {
		_ = panel.select_index(&st.cand_panel, focused_cand)
	}
	engine.session_set_cand_scroll(&entry.sess, panel.current_page(&st.cand_panel).first_visible)

	rerr: panel.Error
	if st.panel_show_override != nil {
		cocoa_rect, level, _ := query_caret_cocoa_rect(entry, client)
		rerr = st.panel_show_override(&st.cand_panel, cocoa_rect, level)
	} else if panel.is_open(&st.cand_panel) {
		rerr = panel.refresh(&st.cand_panel)
	} else {
		rerr = .Placement_Failed
	}
	if rerr != .None {
		panel.hide_overlay(&st.cand_panel, clear_placement = rerr == .Placement_Failed)
		st.last_panel_err = rerr
		st.panel_draw_failures += 1
	} else {
		st.last_panel_err = .None
	}
}

@(private = "file")
panel_on_click :: proc(user: rawptr, row_idx: int) {
	st := (^Session_Table)(user)
	if st == nil || !st.initialized || st.panel_owner == 0 {
		return
	}
	id := st.panel_owner
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess {
		session_hide_panel(st, id)
		return
	}
	if entry.in_flight > 0 {
		return
	}
	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return
	}
	if st.panel_mode == .Fix {
		fix_panel_on_click(st, entry, gc, row_idx)
		return
	}
	if st.panel_mode == .Predict {
		if row_idx == 0 && entry.sess.predict.visible && entry.predict_display == .Panel &&
		   predict_verify_client(st, entry, gc) {
			entry.predict_display = .None
			clear_entry_predict_watch(entry)
			session_hide_panel(st, id)
			out, err := engine.session_key(&entry.sess, engine.Key{kind = .Take_Prediction})
			if err == .None && !out.pass {
				st.predict_accepted_count += 1
				entry.path_ok_failures += u64(out.path_ok_failures)
				st.total_path_ok_failures += u64(out.path_ok_failures)
				apply_step_to_client(st, entry, gc, out, true, .Take_Prediction)
				if !entry.closed {
					engine.session_scrub_buffers(&entry.sess)
				}
			} else {
				engine.session_predict_set_visible(&entry.sess, false)
			}
			sync_calm_timer(st)
		} else if !entry.closed {
			dismiss_entry_prediction(st, entry, hide_panel = true)
		}
		return
	}
	if entry.sess.comp.mode != .Choose || st.panel_cands_gen != entry.sess.seg_cands_gen {
		session_hide_panel(st, id)
		return
	}
	if entry.sess.comp.pending_insert > 0 && !same_pending_client(entry, gc) {
		session_hide_panel(st, id)
		return
	}
	out, err := engine.session_choose(&entry.sess, row_idx)
	if err != .None {
		return
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	apply_step_to_client(st, entry, gc, out, true, .Char)
	if !entry.closed {
		engine.session_scrub_buffers(&entry.sess)
	}
}

@(private = "file")
panel_on_hover :: proc(user: rawptr, row_idx: int) {
	st := (^Session_Table)(user)
	if st == nil || !st.initialized || !st.panel_initialized || st.panel_owner == 0 {
		return
	}
	id := st.panel_owner
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess {
		session_hide_panel(st, id)
		return
	}
	if entry.in_flight > 0 {
		return
	}
	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return
	}
	if st.panel_mode == .Fix {
		fix_panel_on_hover(st, entry, row_idx)
		return
	}
	if entry.sess.comp.mode != .Choose {
		session_hide_panel(st, id)
		return
	}
	if st.panel_cands_gen != entry.sess.seg_cands_gen {
		return
	}
	if entry.sess.comp.pending_insert > 0 && !same_pending_client(entry, gc) {
		session_hide_panel(st, id)
		return
	}
	out, err := engine.session_focus_candidate(&entry.sess, row_idx)
	if err != .None {
		return
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	apply_step_to_client(st, entry, gc, out, true, .Char)
	if !entry.closed {
		engine.session_scrub_buffers(&entry.sess)
	}
}

@(private = "package")
panel_on_scroll :: proc(user: rawptr, first_visible: int) {
	st := (^Session_Table)(user)
	if st == nil || !st.initialized || !st.panel_initialized || st.panel_owner == 0 {
		return
	}
	id := st.panel_owner
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess {
		return
	}
	if st.panel_mode == .Fix {
		return
	}
	if entry.sess.comp.mode != .Choose || st.panel_cands_gen != entry.sess.seg_cands_gen {
		return
	}
	engine.session_set_cand_scroll(&entry.sess, first_visible)
	engine.session_mark_choose_touched(&entry.sess)
	if entry.active_ticket != 0 && (entry.active_round == ENGLISH_ROUND || entry.active_round == ENGLISH_BASE_ROUND) {
		invalidate_entry_request(st, entry)
	}
}

@(private = "package")
ensure_session_panel :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if st.panel_initialized {
		return true
	}
	cfg := panel.Config{
		unattended = st.panel_unattended,
		callbacks  = panel.Callbacks{
			user      = rawptr(st),
			on_click  = panel_on_click,
			on_hover  = panel_on_hover,
			on_scroll = panel_on_scroll,
		},
	}
	if err := panel.init(&st.cand_panel, cfg, st.allocator); err != .None {
		st.last_panel_err = err
		st.panel_draw_failures += 1
		return false
	}
	st.panel_initialized = true
	return true
}

@(private = "package")
query_caret_cocoa_rect :: proc(entry: ^Session_Entry, client: ^Client) -> (rect: panel.Rect, level: i32, has_rect: bool) {
	level = FALLBACK_WINDOW_LEVEL
	if client_aborted(client) {
		return {}, level, false
	}
	if client.window_level != nil {
		if lvl, ok := client.window_level(client.data); ok {
			level = lvl + 1 if lvl < max(i32) else max(i32)
		}
	}
	if client_aborted(client) || (client.first_rect == nil && client.first_rect_inline == nil) {
		return {}, level, false
	}
	req := UTF16_Range{location = 0, length = 0}
	if client.marked_range != nil {
		if mr, mr_ok := client_marked_range(client); !client_aborted(client) && mr_ok && range_valid(mr) {
			seg_u16: u64 = 0
			if entry != nil && !entry.closed && entry.has_sess {
				segs := engine.session_display_segs(&entry.sess)
				fseg := entry.sess.focused_seg
				if fseg > 0 && fseg < len(segs) {
					for i in 0 ..< fseg {
						if u16_n, u_ok := utf16_len_of_utf8(segs[i].surface); u_ok {
							seg_u16 += u64(u16_n)
						}
					}
				}
			}
			// Ask for the first line of the marked suffix at the focused segment.
			// A zero-length caret can have no line height in TextEdit.
			if seg_u16 <= mr.length {
				req = UTF16_Range{location = mr.location + seg_u16, length = mr.length - seg_u16}
			}
		}
	}
	if client_aborted(client) {
		return {}, level, false
	}
	r, _, r_ok := client_first_rect(client, req)
	if client_aborted(client) || !r_ok {
		return {}, level, false
	}
	return panel.Rect{x = r.x, y = r.y, w = r.w, h = r.h}, level, true
}

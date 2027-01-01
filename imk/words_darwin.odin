package imk

import "core:strings"
import "core:time"
import "konbu:worker"
import "konbu:model"
import "konbu:engine"
import "konbu:panel"

@(private)
word_selection :: proc(s: ^engine.Session, total: u64) -> UTF16_Range {
	caret := UTF16_Range{location = total}
	if s.comp.mode != .Choose do return caret
	if s.whole_comp_preview || s.mixed_span_preview do return UTF16_Range{0, total}
	start: u64
	for sg, i in s.display_segs {
		n, ok := utf16_len_of_utf8(sg.surface)
		if !ok || u64(n) > total-start do return caret
		if i == s.focused_seg do return UTF16_Range{start, u64(n)}
		start += u64(n)
	}
	return caret
}

@(private)
show_word_columns :: proc(p: ^panel.Panel, s: ^engine.Session) {
	if s.words.count < 2 do return
	count := min(panel.MAX_COLUMNS, s.words.count)
	first := clamp(s.focused_seg-count/2, 0, s.words.count-count)
	cols := panel.Columns{count = count, focus = s.focused_seg-first}
	for i in 0 ..< count {
		if i == cols.focus do continue
		cols.pinned[i] = s.display_segs[first+i].fixed
		list := engine.word_candidates(s, first+i)
		for c,j in list[:min(len(list),panel.MAX_VISIBLE_ROWS)] {
			panel.put_preview(&cols,i,j,c.surface)
		}
	}
	panel.set_columns(p, &cols)
}

@(private)
WORD_ROUND :: 3

// Serialize word requests on the existing latest-ticket worker. No document
// reads while marked. Each request sees both sides, including previous choices.
@(private)
request_word_scores :: proc(st: ^Session_Table, entry: ^Session_Entry, first: int) {
	s := &entry.sess
	if !model_is_active(st) || st.model_worker == nil || st.dict_error || s.comp.secure ||
	   s.comp.pending_insert != 0 || s.comp.mode != .Choose || s.words.count != len(s.display_segs) { return }
	for index := first; index < s.words.count; index += 1 {
		list := engine.word_candidates(s,index)
		limit := min(len(list), model.MAX_CANDIDATES)
		surfaces: [model.MAX_CANDIDATES]string
		n := 0
		for c in list[:limit] {
			if c.span_end > c.span_start || c.whole_comp do continue
			surfaces[n] = c.surface
			n += 1
		}
		if n < 2 do continue
		parts: [66]string
		end := s.words.count+1
		if st.use_context && entry.has_context {
			parts[0], parts[end] = entry.ctx_left, entry.ctx_right
		}
		for sg,i in s.display_segs {
			parts[i+1] = sg.surface
			if i == s.focused_seg && s.pre_list_valid do parts[i+1] = s.pre_list_surface
		}
		left, le := strings.concatenate(parts[:index+1], st.allocator)
		if le != .None do return
		defer if left != "" do delete(left, st.allocator)
		right, re := strings.concatenate(parts[index+2:end+1], st.allocator)
		if re != .None do return
		defer if right != "" do delete(right, st.allocator)
		req := model.Request{
			reading = s.display_segs[index].reading, left = left, right = right,
			candidates = surfaces[:n], context_range = model.resolve_context_range(st.context_range),
			deadline = time.tick_add(time.tick_now(),time.Duration(worker.rank_deadline_ms(st.model_worker))*time.Millisecond),
		}
		meta := worker.Job_Meta{session_id = u64(entry.id), gen = s.comp.gen, round = WORD_ROUND, batch = u16(index)}
		ticket, ok := worker.publish(st.model_worker, .Rank, meta, req)
		if ok {
			entry.active_ticket = ticket
			entry.active_round = WORD_ROUND
			entry.word_round_doc_context = st.use_context && entry.has_context && engine.has_context_text(entry.ctx_left, entry.ctx_right, req.context_range)
			st.model_requests_published += 1
		}
		return
	}
}

@(private)
deliver_word_scores :: proc(st: ^Session_Table, entry: ^Session_Entry, gc: ^Client, res: ^worker.Result) {
	s := &entry.sess
	index := int(res.meta.batch)
	if res.job == nil || s.comp.mode != .Choose || s.comp.secure || index >= s.words.count ||
	   s.words.count != len(s.display_segs) || s.display_segs[index].reading != res.job.reading { return }
	if res.delivery == .Scores && res.status == .Scores {
		lp: [model.MAX_CANDIDATES]i32
		n, ok := engine.quantize_scores(worker.result_scores(res), lp[:])
		if ok && engine.apply_word_scores(s, index, res.job.candidates, lp[:n], entry.word_round_doc_context) {
			buf: [4096]u8
			if text, valid := capture_real_marked(entry, buf[:]); valid {
				mstat, accepted, _ := set_client_marked_combined_ex(st, entry, gc, text)
				if entry.closed || entry_has_deferred_stop(entry) do return
				if accepted && mstat != .Refused {
					_ = calm_sync_from_real(st, entry)
				}
				sync_panel_for_session(st, entry, gc, .Char)
			}
		}
	}
	if !entry.closed do request_word_scores(st, entry, index+1)
}

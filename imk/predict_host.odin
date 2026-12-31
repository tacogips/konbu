package imk

import "core:strings"
import "core:time"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:worker"

// Host-side word prediction lifecycle (TASK points 4–7):
// - Runs strictly on calm pause (never while keys arrive), at most once per generation.
// - Offloads 24-candidate Self-LM scoring + high-certainty ending check to the resident worker.
// - Displays top-1 as styled light ghost text after the cursor inside marked text when the
//   client safely honors mid-marked selection; otherwise falls back to a single-line candidate
//   window (`Panel_Mode.Predict`) with zero flicker.
// - Dismisses immediately on any interrupting event (typing, Backspace, Escape, Return, Space,
//   focus loss, mode switch, session close, secure input, passthrough key) so an unaccepted
//   prediction is never committed by accident.
// - Persists count-only chosen-word learning atomically on deactivate/shutdown when configured.

@(private = "package")
PREDICT_ROUND :: u8(7)

Predict_Display_Mode :: enum u8 {
	None,
	Inline_Ghost,
	Panel_Fallback,
}

@(private = "package")
Predict_Pending :: struct {
	drafts:            [engine.MAX_PREDICT_CANDIDATES]engine.Predict_Draft,
	count:             int,
	gen:               u32,
	replace_start:     u16,
	complete_kana:     u16,
	typed_letters_len: u16,
	keys_scanned:      u32,
	params:            engine.Predict_Params,
}

// Lazily initialize `st.predict_index` (immutable over `st.eng.dict`) and `st.predict_learning`.
// Safe to call repeatedly; performs work at most once per Session_Table lifetime.
ensure_predict_ready :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if !st.predict_learning_ready {
		st.predict_learning = engine.predict_learning_init(st.allocator)
		st.predict_learning_ready = true
		if len(st.predict_learning_path) > 0 {
			_ = engine.predict_learning_load(&st.predict_learning, st.predict_learning_path)
		}
	}
	if !st.predict_index_ready && st.eng != nil && engine.dict_loaded(st.eng.dict) {
		idx, ierr := engine.predict_index_init(st.eng.dict, st.allocator)
		if ierr != .None {
			return false
		}
		st.predict_index = idx
		st.predict_index_ready = true
	}
	return st.predict_index_ready || st.predict_learning_ready
}

// Configure optional persistent count-only learning file path (empty disables disk I/O in tests/evals).
session_table_set_predict_learning_path :: proc(st: ^Session_Table, path: string) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	next := ""
	if len(path) > 0 {
		cl, err := strings.clone(path, st.allocator)
		if err != .None {
			return false
		}
		next = cl
	}
	if len(st.predict_learning_path) > 0 {
		delete(st.predict_learning_path, st.allocator)
	}
	st.predict_learning_path = next
	if st.predict_learning_ready && len(next) > 0 {
		_ = engine.predict_learning_load(&st.predict_learning, next)
	}
	return true
}

// Enable or disable word prediction on `st` at runtime.
session_table_set_predict_enabled :: proc(st: ^Session_Table, enabled: bool) {
	if st == nil || !st.initialized {
		return
	}
	st.predict_enabled = enabled
	if !enabled {
		for _, entry in st.entries {
			if entry != nil && !entry.closed {
				dismiss_entry_prediction(st, entry, hide_panel = true)
			}
		}
	}
}

// Flush dirty count-only chosen-word learning to disk (only on deactivate / shutdown, never per keystroke).
@(private = "package")
predict_learning_flush_if_dirty :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized || !st.predict_learning_ready {
		return
	}
	if len(st.predict_learning_path) == 0 || !st.predict_learning.dirty {
		return
	}
	_ = engine.predict_learning_save(&st.predict_learning, st.predict_learning_path)
}

@(private = "package")
destroy_table_prediction_state :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	predict_learning_flush_if_dirty(st)
	if st.predict_index_ready {
		engine.predict_index_destroy(&st.predict_index)
		st.predict_index_ready = false
	}
	if st.predict_learning_ready {
		engine.predict_learning_destroy(&st.predict_learning)
		st.predict_learning_ready = false
	}
	if len(st.predict_learning_path) > 0 {
		delete(st.predict_learning_path, st.allocator)
		st.predict_learning_path = ""
	}
}

@(private = "package")
clear_entry_predict_pending :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil || entry.predict_pending == nil {
		return
	}
	alloc := st.allocator if st != nil else context.allocator
	free(entry.predict_pending, alloc)
	entry.predict_pending = nil
}

// Dismiss any active prediction display/state on `entry` and cancel any in-flight PREDICT_ROUND.
@(private = "package")
dismiss_entry_prediction :: proc(st: ^Session_Table, entry: ^Session_Entry, hide_panel := true) {
	if entry == nil {
		return
	}
	entry.predict_display = .None
	entry.predict_ghost_len_u16 = 0
	clear_entry_predict_pending(st, entry)
	if entry.has_sess {
		engine.session_predict_clear(&entry.sess)
	}
	if st != nil && st.model_worker != nil && entry.active_ticket != 0 && entry.active_round == PREDICT_ROUND {
		_ = worker.invalidate(st.model_worker, entry.active_ticket)
		entry.active_ticket = 0
		entry.active_round = 0
	}
	if hide_panel && st != nil && st.panel_mode == .Predict && st.panel_owner == entry.id {
		session_hide_panel(st, entry.id)
	}
}

// Immediately strip any inline ghost text drawn inside the client's marked range by redrawing
// the plain base marked text, and clear all prediction display/panel state.
@(private = "package")
strip_ghost_text_from_client :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, force_redraw := false) {
	if entry == nil {
		return
	}
	was_inline := force_redraw || entry.predict_display == .Inline_Ghost
	dismiss_entry_prediction(st, entry, hide_panel = true)
	if !was_inline || entry.closed || !entry.has_sess || client == nil || client_aborted(client) {
		return
	}
	if entry.mark_state != .Active || (entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0) {
		return
	}
	base_buf: [2048]u8
	base_txt: string
	base_ok := false
	if entry_in_calm_live_edit(entry) {
		base_txt, base_ok = calm_render_current(entry, base_buf[:])
	}
	if !base_ok || len(base_txt) == 0 {
		base_txt, base_ok = capture_real_marked(entry, base_buf[:])
	}
	if base_ok && len(base_txt) > 0 {
		_, _, _ = set_client_marked_combined_ex(st, entry, client, base_txt)
	}
}

// Record confirmed chosen words into count-only own learning (called ONLY after confirmed insert).
@(private = "package")
predict_record_confirmed_chosen_words :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || !entry.has_sess {
		return
	}
	batch := engine.session_take_chosen_words(&entry.sess)
	if batch.count == 0 || !st.predict_enabled || entry.sess.comp.secure {
		return
	}
	if !ensure_predict_ready(st) || !st.predict_learning_ready {
		return
	}
	for i in 0 ..< batch.count {
		rec := &batch.items[i]
		surf := engine.chosen_word_surface(rec)
		if rec.is_english {
			_ = engine.predict_learning_record_english(&st.predict_learning, surf)
		} else {
			rd := engine.chosen_word_reading(rec)
			_ = engine.predict_learning_record_word(&st.predict_learning, rd, surf)
		}
	}
}

@(private = "file")
table_has_predict_model :: proc(st: ^Session_Table) -> bool {
	return st != nil && st.model_worker != nil && model_is_active(st) && st.active_model_cfg.adapter.score_lm != nil
}

// True iff `entry` is eligible for a calm-pause prediction request (live or classic Edit,
// resident model supporting `score_lm`, not immediately after Backspace, k >= 2 complete
// kana or learned English >= 2 letters, and not yet attempted for `entry.sess.comp.gen`).
@(private = "package")
entry_needs_pause_predict :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || !st.initialized || !st.predict_enabled || st.dict_error {
		return false
	}
	if !table_has_predict_model(st) {
		return false
	}
	if entry == nil || entry.closed || !entry.has_sess {
		return false
	}
	s := &entry.sess
	if s.comp.mode != .Edit || s.comp.escaped || s.comp.secure || s.comp.pending_insert != 0 {
		return false
	}
	if s.raw_last_seg || entry.mark_state != .Active || entry.predict_attempt_gen == s.comp.gen {
		return false
	}
	if s.comp.reading >= engine.PREDICT_MIN_COMPLETE_KANA {
		return true
	}
	if st.predict_learning_ready && len(st.predict_learning.english) > 0 && s.typed.count >= 2 {
		return true
	}
	return false
}

// Draw `base_marked + ghost_text` inside the client's marked text with light ghost style
// and selection placed strictly at the end of `base_marked` (`{base_u16, 0}`).
// Returns `(safe_inline, drew)` where `safe_inline == false` means the client did not honor
// mid-marked selection safely and the caller must fall back to the candidate window.
@(private = "file")
set_client_marked_with_ghost :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	base_marked: string,
	ghost_text: string,
) -> (safe_inline: bool, ghost_u16: u64) {
	if client == nil || client_aborted(client) || len(base_marked) == 0 || len(ghost_text) == 0 {
		return false, 0
	}
	if client.selected_range == nil || client.marked_range == nil {
		return false, 0
	}
	// If the client explicitly reports no document access (e.g. Terminal), skip inline ghost immediately.
	if client.supports_property != nil {
		if sup, ok := client.supports_property(client.data, TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS); ok && !sup {
			return false, 0
		}
		if entry.closed || client_aborted(client) {
			return false, 0
		}
	}

	base_u16_32, bok := utf16_len_of_utf8(base_marked)
	ghost_u16_32, gok := utf16_len_of_utf8(ghost_text)
	if !bok || !gok || base_u16_32 == 0 || ghost_u16_32 == 0 {
		return false, 0
	}
	base_u16 := u64(base_u16_32)
	g_u16 := u64(ghost_u16_32)

	comb_buf: [2560]u8
	if len(base_marked) + len(ghost_text) > len(comb_buf) {
		return false, 0
	}
	copy(comb_buf[:len(base_marked)], transmute([]u8)base_marked)
	copy(comb_buf[len(base_marked) : len(base_marked) + len(ghost_text)], transmute([]u8)ghost_text)
	full_text := string(comb_buf[:len(base_marked) + len(ghost_text)])

	sel := UTF16_Range{location = base_u16, length = 0}
	ok := false
	if client.set_marked_text_ghost != nil {
		ok = client.set_marked_text_ghost(client.data, full_text, sel, NOT_FOUND_RANGE, base_u16, g_u16)
	} else if client.set_marked_text != nil {
		ok = client.set_marked_text(client.data, full_text, sel, NOT_FOUND_RANGE)
	}
	if entry.closed || client_aborted(client) || !ok {
		return false, 0
	}

	// Verify the client honored mid-marked selection (selection strictly at base_u16, NOT clamped to end).
	mr, mr_ok := client_marked_range(client)
	if entry.closed || client_aborted(client) {
		return false, 0
	}
	sr, sr_ok := document_selection(client, st.allocator)
	if entry.closed || client_aborted(client) {
		return false, 0
	}

	safe := mr_ok && range_valid(mr) && mr.length == base_u16 + g_u16 &&
		sr_ok && range_valid(sr) && sr.length == 0 && sr.location == mr.location + base_u16
	if !safe {
		// Client did not draw mid-marked selection safely: immediately restore plain base_marked!
		clear_entry_last_marked(entry)
		_ = set_client_marked_combined(st, entry, client, base_marked)
		return false, 0
	}

	set_entry_mark(entry, client, .Active)
	set_entry_last_marked(entry, full_text, sel)
	return true, g_u16
}

// Show the top prediction as a single line in the candidate window when inline ghost text
// cannot be drawn safely on the current client (TASK point 4).
@(private = "file")
show_predict_panel :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	top_surface: string,
) -> bool {
	if st == nil || entry == nil || entry.closed || !entry.has_sess || len(top_surface) == 0 {
		return false
	}
	if !ensure_session_panel(st) {
		return false
	}
	row := [1]panel.Row{{
		text       = top_surface,
		annotation = "予測",
	}}
	if serr := panel.set_rows(&st.cand_panel, row[:], 0, "", "Tab 確定　Space 候補"); serr != .None {
		st.last_panel_err = serr
		st.panel_draw_failures += 1
		return false
	}
	st.panel_owner = entry.id
	st.panel_mode = .Predict
	st.panel_cands_gen = u64(entry.sess.comp.gen)

	cocoa_rect, level, has_rect := query_caret_cocoa_rect(entry, client)
	if entry.closed || client_aborted(client) {
		session_hide_panel(st, entry.id)
		return false
	}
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
		session_hide_panel(st, entry.id)
		st.last_panel_err = perr
		st.panel_draw_failures += 1
		entry.predict_display = .None
		entry.predict_ghost_len_u16 = 0
		engine.session_predict_set_visible(&entry.sess, false)
		return false
	}
	st.last_panel_err = .None
	entry.predict_display = .Panel_Fallback
	entry.predict_ghost_len_u16 = 0
	engine.session_predict_set_visible(&entry.sess, true)
	st.predict_fallback_shown += 1
	st.predict_results_applied += 1
	return true
}

// Install a finalized Predict_Result on `entry`, displaying inline ghost text (or safe
// candidate-window fallback) iff `show_top1` holds and the session is still at `gen`.
@(private = "file")
apply_prediction_result :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	gen: u32,
	pred_res: ^engine.Predict_Result,
	replace_start: u16,
	complete_kana: u16,
	typed_letters_len: u16,
	params: engine.Predict_Params,
) {
	if st == nil || entry == nil || entry.closed || !entry.has_sess || gc == nil || client_aborted(gc) {
		return
	}
	if !st.predict_enabled || entry.sess.comp.mode != .Edit || entry.sess.comp.secure ||
	   entry.sess.comp.escaped || entry.sess.comp.pending_insert > 0 || entry.sess.comp.gen != gen ||
	   entry.deferred_commit || entry.deferred_deactivate || entry.mark_state != .Active {
		st.predict_results_ignored += 1
		return
	}

	if !engine.session_predict_set(&entry.sess, gen, replace_start, complete_kana, typed_letters_len, pred_res, make_visible = false, params = params) {
		return
	}
	if !entry.sess.predict.show_top1 || len(entry.sess.predict.candidates) == 0 {
		return
	}
	// Without a calibrated language model (`used_model == false`), never show unlearned
	// dictionary completions as inline ghost text; only own-learned chosen words may display.
	if !pred_res.used_model && (len(pred_res.candidates) == 0 || pred_res.candidates[0].learn_count == 0) {
		return
	}

	base_buf: [2048]u8
	base_marked: string
	base_ok := false
	if entry_in_calm_live_edit(entry) {
		base_marked, base_ok = calm_render_current(entry, base_buf[:])
	}
	if !base_ok || len(base_marked) == 0 {
		base_marked, base_ok = capture_real_marked(entry, base_buf[:])
	}
	if !base_ok || len(base_marked) == 0 {
		return
	}

	word_buf: [512]u8
	word_disp, wok := engine.session_predict_word_display(&entry.sess, replace_start, word_buf[:])
	if !wok {
		return
	}
	ghost_buf: [512]u8
	ghost_txt, gok := engine.session_predict_ghost_text(&entry.sess, word_disp, ghost_buf[:])
	if !gok || len(ghost_txt) == 0 {
		return
	}

	known_unsafe := entry.ghost_inline_unsafe && entry.ghost_unsafe_client_data == gc.data
	if !known_unsafe {
		safe_ok, ghost_u16 := set_client_marked_with_ghost(st, entry, gc, base_marked, ghost_txt)
		if entry.closed {
			return
		}
		if safe_ok && ghost_u16 > 0 {
			entry.predict_display = .Inline_Ghost
			entry.predict_ghost_len_u16 = ghost_u16
			engine.session_predict_set_visible(&entry.sess, true)
			st.predict_results_applied += 1
			return
		}
		entry.ghost_inline_unsafe = true
		entry.ghost_unsafe_client_data = gc.data
	}

	// Client does not draw mid-marked selection safely: display top prediction as a line in candidate window.
	_ = show_predict_panel(st, entry, gc, entry.sess.predict.candidates[0].surface)
}

// Launch at most ONE prediction request for `gen` when the calm pause elapses (TASK points 4, 6).
// Never called while keys arrive; runs Self-LM scoring asynchronously on the resident worker.
@(private = "package")
publish_pause_prediction :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	gen: u32,
) -> bool {
	if !entry_needs_pause_predict(st, entry) || gen == 0 || entry.sess.comp.gen != gen {
		return false
	}
	if entry.active_ticket != 0 || entry.deferred_commit || entry.deferred_deactivate {
		return false
	}
	if gc == nil || client_aborted(gc) {
		return false
	}

	entry.predict_attempt_gen = gen
	if !ensure_predict_ready(st) {
		return false
	}

	idx_ptr: ^engine.Predict_Index = &st.predict_index if st.predict_index_ready else nil
	lrn_ptr: ^engine.Predict_Learning = &st.predict_learning if st.predict_learning_ready else nil

	rd_buf: [256]u8
	pend_buf: [16]u8
	typed_buf: [engine.MAX_TYPED_KEYS]u8
	seg_left_buf: [1024]u8
	rep_start, rd_pref, pend_rom, typed_let, seg_left, comp_kana, ext_ok := engine.session_predict_extract_span(
		&entry.sess, idx_ptr, lrn_ptr, rd_buf[:], pend_buf[:], typed_buf[:], seg_left_buf[:],
	)
	if !ext_ok {
		return false
	}

	// Enforce Round 2 k >= 2 complete-kana gate before assembling candidates or waking the worker!
	has_en_learn := lrn_ptr != nil && len(lrn_ptr.english) > 0 && len(typed_let) >= 2
	if int(comp_kana) < engine.PREDICT_MIN_COMPLETE_KANA && !has_en_learn {
		return false
	}

	params := engine.default_predict_params()
	ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
	params.context_range = ctx_range

	// Build combined left context (document/own_left context + preceding composition segments).
	left_buf: [2048]u8
	doc_left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	lpos := 0
	if len(doc_left) > 0 {
		l_keep := doc_left
		max_doc := len(left_buf) - len(seg_left)
		if max_doc > 0 && len(l_keep) > max_doc {
			cut := len(l_keep) - max_doc
			for cut < len(l_keep) && (l_keep[cut] & 0xC0) == 0x80 {
				cut += 1
			}
			l_keep = l_keep[cut:]
		}
		if len(l_keep) <= len(left_buf) - len(seg_left) {
			lpos = copy(left_buf[:], transmute([]u8)l_keep)
		}
	}
	if len(seg_left) > 0 && lpos + len(seg_left) <= len(left_buf) {
		lpos += copy(left_buf[lpos:], transmute([]u8)seg_left)
	}
	left_ctx := string(left_buf[:lpos])
	right_ctx := entry.ctx_right if (st.use_context && entry.has_context) else ""

	req := engine.Predict_Request{
		reading_prefix = rd_pref,
		pending_romaji = pend_rom,
		typed_letters  = typed_let,
		left_context   = left_ctx,
		right_context  = right_ctx,
	}

	sync_model_status_from_worker(st)
	use_worker_model := st.model_worker != nil && model_is_active(st) && st.active_model_cfg.adapter.score_lm != nil
	if !use_worker_model {
		params.mode = .Dict_And_Learning
	}

	drafts: [engine.MAX_PREDICT_CANDIDATES]engine.Predict_Draft
	n_drafts, scanned, aerr := engine.predict_assemble_drafts(idx_ptr, lrn_ptr, req, params, drafts[:])
	if aerr != .None || n_drafts == 0 {
		return false
	}

	if use_worker_model {
		pend, perr := new(Predict_Pending, st.allocator)
		if perr != .None {
			return false
		}
		pend.count = n_drafts
		pend.gen = gen
		pend.replace_start = rep_start
		pend.complete_kana = comp_kana
		pend.typed_letters_len = u16(len(typed_let))
		pend.keys_scanned = scanned
		pend.params = params
		for i in 0 ..< n_drafts {
			pend.drafts[i] = drafts[i]
		}

		cand_strs: [engine.MAX_PREDICT_CANDIDATES]string
		cfg := worker.Predict_Job_Config{
			allow_ending        = params.allow_ending,
			ending_min_prob     = params.ending_min_prob,
			ending_max_tokens   = u8(clamp(params.ending_max_tokens, 1, 4)),
			lm_left_weight      = params.lm_left_weight,
			lm_right_weight     = params.lm_right_weight,
			length_norm_alpha   = params.length_norm_alpha,
			other_prior_score   = params.other_prior_score,
			certainty_threshold = params.certainty_threshold,
		}
		for i in 0 ..< n_drafts {
			cand_strs[i] = engine.predict_draft_surface(&pend.drafts[i])
			cfg.base_scores[i] = engine.predict_draft_base_score(&pend.drafts[i], params)
			cfg.is_english[i] = pend.drafts[i].source == .Learned_English
		}

		deadline_ms := max(worker.rank_deadline_ms(st.model_worker), params.deadline_ms)
		deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)
		lm_req := model.LM_Request{
			left                   = left_ctx,
			right                  = right_ctx,
			candidates             = cand_strs[:n_drafts],
			deadline               = deadline,
			context_range          = ctx_range,
			context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
		}
		meta := worker.Job_Meta{
			session_id = u64(entry.id),
			gen        = gen,
			round      = PREDICT_ROUND,
			live       = entry.sess.comp.live,
		}
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		clear_entry_predict_pending(st, entry)

		ticket, pok := worker.publish_predict(st.model_worker, meta, lm_req, cfg)
		if !pok {
			free(pend, st.allocator)
			return false
		}
		entry.predict_pending = pend
		entry.active_ticket = ticket
		entry.active_round = PREDICT_ROUND
		entry.rank_gen = gen
		entry.rank_deadline = deadline
		st.predict_requests_published += 1
		return true
	}

	// Model Off / no score_lm: finalize fast dictionary + own-learning predictions synchronously.
	res, ferr := engine.predict_finalize_drafts(
		drafts[:n_drafts],
		int(comp_kana),
		len(typed_let),
		params,
		keys_scanned = scanned,
		allocator = st.allocator,
	)
	if ferr != .None {
		return false
	}
	defer engine.free_predict_result(&res, st.allocator)
	apply_prediction_result(st, entry, gc, gen, &res, rep_start, comp_kana, u16(len(typed_let)), params)
	return true
}

// Handle a completed PREDICT_ROUND worker result on the main thread.
@(private = "package")
deliver_predict_result :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	res: ^worker.Result,
) {
	if entry.predict_pending == nil || entry.predict_pending.gen != res.meta.gen {
		clear_entry_predict_pending(st, entry)
		st.predict_results_ignored += 1
		return
	}
	pend := entry.predict_pending
	entry.predict_pending = nil
	defer free(pend, st.allocator)

	if res.delivery != .Scores || res.status != .Scores || !res.is_predict {
		st.predict_results_ignored += 1
		return
	}
	lm_sc := worker.result_lm_scores(res)
	if len(lm_sc) != pend.count {
		st.predict_results_ignored += 1
		return
	}
	ending_str, ending_idx := worker.result_predict_ending(res)
	ending_for_surf := ""
	if len(ending_str) > 0 && ending_idx >= 0 && ending_idx < pend.count {
		ending_for_surf = engine.predict_draft_surface(&pend.drafts[ending_idx])
	}

	pred_res, ferr := engine.predict_finalize_drafts(
		pend.drafts[:pend.count],
		int(pend.complete_kana),
		int(pend.typed_letters_len),
		pend.params,
		lm_sc,
		.Done,
		pend.keys_scanned,
		ending_str,
		ending_for_surf,
		st.allocator,
	)
	if ferr != .None {
		st.predict_results_ignored += 1
		return
	}
	defer engine.free_predict_result(&pred_res, st.allocator)

	apply_prediction_result(
		st, entry, gc, res.meta.gen, &pred_res,
		pend.replace_start, pend.complete_kana, pend.typed_letters_len, pend.params,
	)
}

// Before Space opens `.Choose`, ensure up to 5 predictions are staged on `entry.sess.predict`
// (reusing calm-pause model-scored predictions when already present for `gen`, or fast
// dict+learning lookup otherwise) and dismiss any inline ghost text / fallback panel.
@(private = "package")
prepare_space_predictions_before_choose :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || !entry.has_sess || entry.sess.comp.mode == .Choose {
		return
	}
	entry.predict_display = .None
	entry.predict_ghost_len_u16 = 0
	clear_entry_predict_pending(st, entry)
	if st.model_worker != nil && entry.active_ticket != 0 && entry.active_round == PREDICT_ROUND {
		_ = worker.invalidate(st.model_worker, entry.active_ticket)
		entry.active_ticket = 0
		entry.active_round = 0
	}
	if st.panel_mode == .Predict && st.panel_owner == entry.id {
		session_hide_panel(st, entry.id)
	}
	if !st.predict_enabled || st.dict_error || entry.sess.comp.secure || entry.sess.comp.escaped {
		engine.session_predict_clear(&entry.sess)
		return
	}
	// Keep model-scored pause predictions if already populated for this exact generation!
	if len(entry.sess.predict.candidates) > 0 && entry.sess.predict.gen == entry.sess.comp.gen {
		engine.session_predict_set_visible(&entry.sess, false)
		return
	}
	engine.session_predict_clear(&entry.sess)
	if entry.sess.comp.mode != .Edit || entry.sess.comp.pending_insert > 0 {
		return
	}
	if !ensure_predict_ready(st) {
		return
	}
	idx_ptr: ^engine.Predict_Index = &st.predict_index if st.predict_index_ready else nil
	lrn_ptr: ^engine.Predict_Learning = &st.predict_learning if st.predict_learning_ready else nil

	rd_buf: [256]u8
	pend_buf: [16]u8
	typed_buf: [engine.MAX_TYPED_KEYS]u8
	seg_left_buf: [1024]u8
	rep_start, rd_pref, pend_rom, typed_let, _, comp_kana, ext_ok := engine.session_predict_extract_span(
		&entry.sess, idx_ptr, lrn_ptr, rd_buf[:], pend_buf[:], typed_buf[:], seg_left_buf[:],
	)
	if !ext_ok {
		return
	}
	has_en_learn := lrn_ptr != nil && len(lrn_ptr.english) > 0 && len(typed_let) >= 2
	if int(comp_kana) < engine.PREDICT_MIN_COMPLETE_KANA && !has_en_learn {
		return
	}
	params := engine.default_predict_params()
	params.mode = .Dict_And_Learning
	params.allow_ending = false
	res, err := engine.predict_words(idx_ptr, lrn_ptr, {}, nil, engine.Predict_Request{
		reading_prefix = rd_pref,
		pending_romaji = pend_rom,
		typed_letters  = typed_let,
	}, params, allocator = st.allocator)
	if err != .None {
		return
	}
	defer engine.free_predict_result(&res, st.allocator)
	_ = engine.session_predict_set(&entry.sess, entry.sess.comp.gen, rep_start, comp_kana, u16(len(typed_let)), &res, make_visible = false, params = params)
}

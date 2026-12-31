package imk

import "core:strings"
import "core:time"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:worker"

// Host-side word prediction lifecycle:
// - Runs strictly on calm pause (never while keys arrive), at most once per generation.
// - Offloads 24-candidate Self-LM scoring + high-certainty ending check to the resident worker.
// - Displays top-1 exclusively in the one-line candidate window (`Panel_Mode.Predict`) beside
//   the text with `Tab` as its hint. Marked text NEVER contains anything that was not typed.
// - Dismisses immediately on every interrupting event (typing, Backspace, Escape, Return, Space,
//   focus loss, mode switch, commitComposition, session close, secure input, passthrough key,
//   live/classic toggle), whenever the client changes its selection or marked range, and after a
//   bounded time without the client answering.
// - Persists count-only chosen-word learning atomically on deactivate/shutdown when configured.

@(private = "package")
PREDICT_ROUND :: u8(7)

// Poll interval while the prediction window is open to detect client-side selection or
// marked-range changes (e.g. clicking inside or outside marked text).
PREDICT_WATCH_INTERVAL_MS :: i64(150)

// Bounded lifetime for the prediction window when the client does not answer marked-range
// or selection queries (e.g. no document access, excluded apps, or unresponsive client).
PREDICT_UNANSWERED_TIMEOUT_MS :: i64(3000)

Predict_Display_Mode :: enum u8 {
	None,
	Panel,
}

@(private = "package")
effective_predict_watch_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.predict_watch_ns > 0 {
		return st.predict_watch_ns
	}
	return PREDICT_WATCH_INTERVAL_MS * 1_000_000
}

@(private = "package")
effective_predict_unanswered_timeout_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.predict_timeout_ns > 0 {
		return st.predict_timeout_ns
	}
	return PREDICT_UNANSWERED_TIMEOUT_MS * 1_000_000
}

@(private = "package")
Predict_Pending :: struct {
	drafts:              [engine.MAX_PREDICT_CANDIDATES]engine.Predict_Draft,
	count:               int,
	gen:                 u32,
	replace_start:       u16,
	complete_kana:       u16,
	typed_letters_len:   u16,
	keys_scanned:        u32,
	params:              engine.Predict_Params,
	has_expected_marked: bool,
	expected_marked:     UTF16_Range,
	has_expected_sel:    bool,
	expected_sel:        UTF16_Range,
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

// Clear only the prediction panel watch/snapshot tracking fields on `entry`.
@(private = "package")
clear_entry_predict_watch :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.predict_has_expected_marked = false
	entry.predict_expected_marked = NOT_FOUND_RANGE
	entry.predict_has_expected_sel = false
	entry.predict_expected_sel = NOT_FOUND_RANGE
	entry.predict_shown_ns = 0
	entry.predict_last_answer_ns = 0
	entry.predict_watch_deadline_ns = 0
}

// Dismiss any active prediction display/state on `entry` and cancel any in-flight PREDICT_ROUND.
@(private = "package")
dismiss_entry_prediction :: proc(st: ^Session_Table, entry: ^Session_Entry, hide_panel := true) {
	if entry == nil {
		return
	}
	had_watch := entry.predict_watch_deadline_ns > 0
	entry.predict_display = .None
	clear_entry_predict_watch(entry)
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
	if had_watch && st != nil && st.initialized {
		sync_calm_timer(st)
	}
}

// Check whether the client's marked range and selection still match the snapshot taken when
// the prediction window opened, and enforce the bounded timeout when the client does not
// answer. Returns `true` iff the prediction remains valid and visible.
@(private = "package")
predict_poll_or_verify_client :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
) -> bool {
	if st == nil || entry == nil || entry.closed || !entry.has_sess ||
	   entry.predict_display != .Panel || !entry.sess.predict.visible {
		return false
	}
	if st.panel_mode != .Predict || st.panel_owner != entry.id {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	now := current_time_ns(st)
	timeout_ns := effective_predict_unanswered_timeout_ns(st)
	watch_ns := effective_predict_watch_ns(st)

	mr_answered := false
	if gc != nil && !client_aborted(gc) && gc.marked_range != nil {
		mr, mr_ok := client_marked_range(gc)
		if entry.closed {
			return false
		}
		if mr_ok {
			if !range_valid(mr) || mr.length == 0 {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return false
			}
			if entry.predict_has_expected_marked && mr != entry.predict_expected_marked {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return false
			}
			if !entry.predict_has_expected_marked {
				entry.predict_has_expected_marked = true
				entry.predict_expected_marked = mr
			}
			mr_answered = true
		}
	}

	sr_answered := false
	if gc != nil && !client_aborted(gc) {
		sr, sr_ok := document_selection(gc, st.allocator)
		if entry.closed {
			return false
		}
		if sr_ok && range_valid(sr) {
			if entry.predict_has_expected_sel && sr != entry.predict_expected_sel {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return false
			}
			if !entry.predict_has_expected_sel {
				entry.predict_has_expected_sel = true
				entry.predict_expected_sel = sr
			}
			sr_answered = true
		}
	}

	if mr_answered && sr_answered {
		entry.predict_last_answer_ns = now
		entry.predict_watch_deadline_ns = now + watch_ns
		return true
	}

	if entry.predict_last_answer_ns == 0 {
		entry.predict_last_answer_ns = now
	}
	elapsed := now - entry.predict_last_answer_ns
	if elapsed >= timeout_ns {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	rem := timeout_ns - elapsed
	entry.predict_watch_deadline_ns = now + min(watch_ns, rem)
	return true
}

// Guarded entry point used before translating a key event so any selection/marked-range
// change or unanswered timeout dismisses the prediction window before Tab is interpreted.
@(private = "package")
session_verify_predict_client :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) -> bool {
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess || entry.in_flight > 0 {
		return false
	}
	if entry.predict_display != .Panel || !entry.sess.predict.visible {
		return false
	}
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	valid := false
	if !enter_secure_if_needed_entry(st, entry, gc) && !entry.closed {
		valid = predict_poll_or_verify_client(st, entry, gc)
	}
	finish_entry_callback(st, entry, gc)
	sync_calm_timer(st)
	return valid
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

// Show the top prediction as a single line in the candidate window beside the text,
// with `Tab` as its hint. Never modifies the client's marked text.
@(private = "file")
show_predict_panel :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	top_surface: string,
) -> bool {
	if st == nil || entry == nil || entry.closed || !entry.has_sess || len(top_surface) == 0 || fix_is_open(entry) {
		return false
	}
	if client == nil || client_aborted(client) {
		return false
	}

	// Snapshot the client's marked range and selection before opening the window.
	// If the client affirmatively reports no marked text, refuse to show.
	mr := NOT_FOUND_RANGE
	mr_ok := false
	if client.marked_range != nil {
		mr, mr_ok = client_marked_range(client)
		if entry.closed || client_aborted(client) {
			return false
		}
		if mr_ok && (!range_valid(mr) || mr.length == 0) {
			return false
		}
	}
	sr, sr_ok := document_selection(client, st.allocator)
	if entry.closed || client_aborted(client) {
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
		clear_entry_predict_watch(entry)
		engine.session_predict_set_visible(&entry.sess, false)
		return false
	}
	st.last_panel_err = .None
	entry.predict_display = .Panel
	entry.predict_has_expected_marked = mr_ok && range_valid(mr) && mr.length > 0
	entry.predict_expected_marked = mr if entry.predict_has_expected_marked else NOT_FOUND_RANGE
	entry.predict_has_expected_sel = sr_ok && range_valid(sr)
	entry.predict_expected_sel = sr if entry.predict_has_expected_sel else NOT_FOUND_RANGE
	now := current_time_ns(st)
	entry.predict_shown_ns = now
	entry.predict_last_answer_ns = now
	entry.predict_watch_deadline_ns = now + effective_predict_watch_ns(st)
	engine.session_predict_set_visible(&entry.sess, true)
	st.predict_panel_shown += 1
	st.predict_results_applied += 1
	sync_calm_timer(st)
	return true
}

// Install a finalized Predict_Result on `entry`, displaying the top prediction exclusively
// in the one-line candidate window iff `show_top1` holds and the session is still at `gen`.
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
	   entry.deferred_commit || entry.deferred_deactivate || entry.mark_state != .Active ||
	   fix_is_open(entry) {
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
	// dictionary completions; only own-learned chosen words may display.
	if !pred_res.used_model && (len(pred_res.candidates) == 0 || pred_res.candidates[0].learn_count == 0) {
		return
	}

	word_buf: [512]u8
	word_disp, wok := engine.session_predict_word_display(&entry.sess, replace_start, word_buf[:])
	if !wok {
		return
	}
	top_surface := entry.sess.predict.candidates[0].surface
	if len(top_surface) == 0 || top_surface == word_disp {
		return
	}

	_ = show_predict_panel(st, entry, gc, top_surface)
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
		// Snapshot client marked/selection ranges before handing off to the worker so any
		// click inside or outside while the worker runs suppresses the stale prediction.
		snap_mr := NOT_FOUND_RANGE
		snap_mr_ok := false
		if gc.marked_range != nil {
			snap_mr, snap_mr_ok = client_marked_range(gc)
			if entry.closed || client_aborted(gc) {
				return false
			}
			if snap_mr_ok && (!range_valid(snap_mr) || snap_mr.length == 0) {
				return false
			}
		}
		snap_sr, snap_sr_ok := document_selection(gc, st.allocator)
		if entry.closed || client_aborted(gc) {
			return false
		}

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
		pend.has_expected_marked = snap_mr_ok && range_valid(snap_mr) && snap_mr.length > 0
		pend.expected_marked = snap_mr if pend.has_expected_marked else NOT_FOUND_RANGE
		pend.has_expected_sel = snap_sr_ok && range_valid(snap_sr)
		pend.expected_sel = snap_sr if pend.has_expected_sel else NOT_FOUND_RANGE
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
	// If the client changed marked range or selection while the worker ran, ignore this result.
	if gc != nil && !client_aborted(gc) {
		if pend.has_expected_marked && gc.marked_range != nil {
			cur_mr, mr_ok := client_marked_range(gc)
			if entry.closed {
				return
			}
			if mr_ok && (!range_valid(cur_mr) || cur_mr.length == 0 || cur_mr != pend.expected_marked) {
				st.predict_results_ignored += 1
				return
			}
		}
		if pend.has_expected_sel {
			cur_sr, sr_ok := document_selection(gc, st.allocator)
			if entry.closed {
				return
			}
			if sr_ok && (!range_valid(cur_sr) || cur_sr != pend.expected_sel) {
				st.predict_results_ignored += 1
				return
			}
		}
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
// dict+learning lookup otherwise) and dismiss the prediction window.
@(private = "package")
prepare_space_predictions_before_choose :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || !entry.has_sess || entry.sess.comp.mode == .Choose {
		return
	}
	entry.predict_display = .None
	clear_entry_predict_watch(entry)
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

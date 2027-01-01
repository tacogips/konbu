// Publishes and cancels ranking work after an engine step. It owns the pending candidates
// retained for the second round.
package imk

import "base:runtime"
import "core:time"
import "konbu:engine"
import "konbu:model"
import "konbu:worker"

// Step 4 of `apply_step_to_client` (design 12): cancel stale requests and publish a new
// Rank request to the background worker whenever `core/compose` asks for one.
@(private = "package")
model_host_after_step :: proc(st: ^Session_Table, entry: ^Session_Entry, out: engine.Step_Output) {
	if st == nil || !st.initialized || entry == nil || entry.closed || !entry.has_sess {
		return
	}
	if st.model_worker == nil {
		return
	}
	if entry.sess.english.visible {
		invalidate_entry_request(st, entry)
		return
	}

	if entry.sess.words.refresh && entry.sess.comp.mode == .Choose {
		entry.sess.words.refresh = false
		invalidate_entry_request(st, entry)
		request_word_scores(st, entry, 0)
		return
	}

	if entry.sess.comp.mode == .Choose {
		if entry.sess.choose_touched {
			if entry.active_ticket != 0 && (entry.active_round == ENGLISH_ROUND || entry.active_round == ENGLISH_BASE_ROUND) {
				invalidate_entry_request(st, entry)
			}
			return
		}
		if !entry.sess.kana_list_reordered &&
		   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != entry.sess.comp.gen) {
			if entry.active_ticket != 0 && entry.active_round == ENGLISH_ROUND && entry.rank_gen == entry.sess.comp.gen {
				clear_entry_round2_cands(st, entry)
				clear_entry_english_pending(entry)
				clear_entry_mixed_pending(entry)
				return
			}
			if entry.active_ticket != 0 && entry.active_round == ENGLISH_BASE_ROUND && entry.rank_gen == entry.sess.comp.gen {
				clear_entry_round2_cands(st, entry)
				// Keep entry.english_pending_* intact so Space pressed while ENGLISH_BASE_ROUND
				// runs still delivers the 95% leader decision once while the list is untouched.
				return
			}
			wait_for_r1 := !entry.sess.kana_mode && !out.effect.cancel &&
				entry.active_ticket != 0 && entry.active_round == 1 && entry.rank_gen == entry.sess.comp.gen
			if !wait_for_r1 && entry.kana_english_attempt_gen != entry.sess.comp.gen &&
			   (entry.sess.comp.refined != entry.sess.comp.gen || entry.sess.comp.has_result) {
				if out.effect.cancel && entry.active_ticket != 0 {
					invalidate_entry_request(st, entry)
				}
				if publish_pause_english_decision(st, entry, entry.sess.comp.gen, for_choose = true) {
					return
				}
			}
		}
		if out.effect.cancel {
			invalidate_entry_request(st, entry)
		}
		return
	}

	if out.effect.cancel || entry.sess.comp.mode == .Empty || entry.sess.comp.secure {
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		if !out.effect.request && entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
	}

	if !out.effect.request {
		// Point 6: live Edit English/symbol/pair judgement is requested at most once per calm pause
		// (never immediately on every keystroke). Ensure the pause timer is armed if eligible.
		if entry_in_calm_live_edit(entry) {
			calm_sync_entry_pause(st, entry)
		}
		return
	}
	if st.dict_error || entry.sess.comp.secure || entry.sess.comp.pending_insert > 0 {
		return
	}
	if entry.sess.comp.mode == .Empty || entry.sess.comp.mode == .Choose {
		return
	}

	sync_model_status_from_worker(st)
	if !model_is_active(st) {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		return
	}

	cands := engine.session_candidates(&entry.sess)
	rd := out.reading
	if len(cands) == 0 || len(rd) == 0 {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		return
	}

	left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	right := entry.ctx_right if (st.use_context && entry.has_context) else ""
	ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)

	deadline_ms := worker.rank_deadline_ms(st.model_worker)
	deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

	surf_buf: [model.MAX_CANDIDATES]string
	model_rd_buf: [engine.MAX_MIXED_SURF_BYTES]u8
	model_rd := engine.session_model_reading(&entry.sess, model_rd_buf[:])
	if len(model_rd) == 0 {
		model_rd = rd
	}
	req, rok := engine.build_request(left, right, model_rd, cands, deadline, surf_buf[:], ctx_range, model.COMPOSITION_RESERVE_TOKENS)
	if !rok {
		return
	}
	req.allow_self_lm_skip = true

	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)
	is_live := entry.sess.comp.live && entry.sess.comp.mode == .Edit
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = entry.sess.comp.gen,
		round           = 1,
		allow_generate  = true,
		live            = is_live,
		has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if pok {
		entry.active_ticket = ticket
		entry.active_round = 1
		entry.rank_gen = entry.sess.comp.gen
		entry.rank_deadline = deadline
		st.model_requests_published += 1
	} else {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
	}
}

@(private = "package")
invalidate_entry_request :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)
	if st != nil && st.model_worker != nil && entry.active_ticket != 0 {
		_ = worker.invalidate(st.model_worker, entry.active_ticket)
	}
	entry.active_ticket = 0
	entry.active_round = 0
}

@(private = "package")
clear_entry_round2_cands :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil || entry.round2_cands == nil {
		return
	}
	for &c in entry.round2_cands {
		engine.free_candidate_output(&c, st.allocator)
	}
	delete(entry.round2_cands, st.allocator)
	entry.round2_cands = nil
	entry.round2_gen = 0
}

@(private = "package")
free_candidate_slice :: proc(cands: []engine.Candidate_Output, allocator: runtime.Allocator) {
	if cands == nil {
		return
	}
	for &c in cands {
		engine.free_candidate_output(&c, allocator)
	}
	delete(cands, allocator)
}

// Worker-thread hook delegating Pass-1 generation gating and speculative draft selection
// directly to the single shared `engine.decide_generation` (`core/rank`).
@(private = "package")
allow_worker_generation :: proc(
	user: rawptr,
	meta: worker.Job_Meta,
	candidates: []string,
	scores: []model.Score,
	deadline: time.Tick,
	has_generator: bool,
) -> worker.Generate_Gate_Decision {
	_ = user
	fallback := candidates[0] if len(candidates) > 0 else ""
	dec := engine.decide_generation(
		meta.live,
		has_generator,
		meta.has_constraints,
		deadline,
		candidates,
		scores,
		fallback,
	)
	return worker.Generate_Gate_Decision{
		run           = dec.run,
		num_beams     = dec.num_beams,
		draft_surface = dec.draft_surface,
	}
}

// Worker-thread hook delegating generated-candidate deduplication and reading verification
// directly to the single shared `engine.filter_verified_generated` (`core/verify`).
// Reads only immutable `eng.dict` (outlives the worker because `session_table_destroy` joins
// the worker thread before tearing down the table).
@(private = "package")
verify_worker_generated_reading :: proc(
	user: rawptr,
	reading: string,
	existing_surfaces: []string,
	gen_cands: []model.Generated_Candidate,
	out_indices: []int,
) -> int {
	eng := (^engine.Engine)(user)
	if eng == nil {
		return 0
	}
	return engine.filter_verified_generated(eng.dict, reading, existing_surfaces, "", gen_cands, out_indices)
}

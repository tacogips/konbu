// Applies conversion and mixed-span scores to the current session. It applies accepted ranking
// changes to the calm display and candidate window.
package imk

import "konbu:engine"
import "konbu:model"
import "konbu:worker"

@(private = "package")
apply_conversion_rank_result :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, res: ^worker.Result) {
	if (res.meta.round != 1 && res.meta.round != 2) || res.meta.round != entry.active_round {
		st.model_results_ignored += 1
		return
	}
	entry.active_ticket = 0
	entry.active_round = 0

	params := effective_rank_params(st)
	req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
	req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
	req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))
	eff_params := engine.effective_rank_params(params, req_left, req_right, req_ctx_range)
	prev_buf: [1024]u8
	prev_marked, has_prev := capture_real_marked(entry, prev_buf[:])

	if res.meta.round == 2 {
		apply_second_rank_result(st, entry, client, res, params, req_left, req_right, req_ctx_range, prev_marked, has_prev)
		return
	}

	// Round 1 result.
	clear_entry_round2_cands(st, entry)
	scores: []model.Score
	lp1: [model.MAX_CANDIDATES]i32
	qn1: int
	qok1 := false
	if res.delivery == .Scores && res.status == .Scores {
		scores = worker.result_scores(res)
		qn1, qok1 = engine.quantize_scores(scores, lp1[:])
	} else {
		entry.last_failed_gen = res.meta.gen
	}
	if !qok1 || qn1 == 0 {
		_, _ = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		st.model_results_ignored += 1
		if !entry.closed && entry.active_ticket == 0 && entry.sess.comp.mode == .Choose &&
		   !entry.sess.choose_touched && !entry.sess.kana_list_reordered &&
		   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != res.meta.gen) {
			_ = publish_pause_english_decision(st, entry, res.meta.gen, for_choose = true)
		} else if entry_in_calm_live_edit(entry) {
			_, _ = calm_apply_nonfinal_to_client(st, entry, client, res.meta.gen, is_fallback = true)
		}
		return
	}

	cands := engine.session_candidates(&entry.sess)
	rd := engine.session_reading(&entry.sess)

	// Deliver any reading-verified, scored generated candidates through `core/compose.add_generated`
	// BEFORE `session_scores` finalizes (or holds) the generation, matching `engine/model_rank.odin`.
	gen_cands := worker.result_generated(res)
	gen_scores := worker.result_generated_scores(res)
	gen_reading_ok := len(rd) > 0 && (res.job == nil || res.job.reading == rd)
	if gen_reading_ok && len(gen_cands) > 0 && len(gen_scores) == len(gen_cands) {
		lp_g: [model.MAX_BEAMS]i32
		qn_g, qok_g := engine.quantize_scores(gen_scores, lp_g[:])
		if qok_g && qn_g > 0 {
			beam_cands: [model.MAX_BEAMS]engine.Candidate_Output
			beam_n := 0
			defer for bi in 0 ..< beam_n {
				engine.free_candidate_output(&beam_cands[bi], st.allocator)
			}
			base_cand: ^engine.Candidate_Output = &cands[0] if len(cands) > 0 else nil
			for gi in 0 ..< min(qn_g, len(beam_cands)) {
				bc, berr := engine.make_beam_candidate(rd, gen_cands[gi].surface, base_cand, eff_params.beam_dict_penalty, st.allocator)
				if berr != .None {
					break
				}
				beam_cands[beam_n] = bc
				beam_n += 1
			}
			if beam_n > 0 {
				g_out, g_err := engine.session_add_generated(
					&entry.sess,
					res.meta.gen,
					beam_cands[:beam_n],
					lp_g[:beam_n],
					params,
					req_left,
					req_right,
					req_ctx_range,
				)
				if g_err == .None && g_out.effect.accepted {
					st.model_generations_delivered += u64(beam_n)
				}
			}
		}
	}

	// Shared Round 2 decision rule (`engine.decide_round2`): runs only when `!live`
	// (pause/classic/full mode), no exact greedy KKC argmax, valid prefix, and >= 25 ms remaining.
	can_round2 := st.model_worker != nil &&
		model_is_active(st) &&
		entry.sess.comp.mode != .Empty &&
		entry.sess.comp.mode != .Choose &&
		entry.sess.comp.refined != res.meta.gen &&
		!entry.sess.comp.held &&
		entry.rank_gen == res.meta.gen

	if can_round2 {
		n1 := min(len(cands), qn1)
		if n1 > 0 && len(rd) > 0 {
			ch1 := engine.rerank_candidates(
				cands[:n1],
				lp1[:n1],
				rd,
				entry.sess.constraints[:],
				eff_params.lm_weight,
				eff_params.dict_weight,
				eff_params.name_margin,
			)
			if ch1.found && int(ch1.idx) < n1 {
				pref_buf: [engine.MAX_PREFIX_BYTES]u8
				r2_dec := engine.decide_round2(
					res.meta.live,
					scores,
					cands[ch1.idx].surface,
					scores[ch1.idx],
					entry.rank_deadline,
					pref_buf[:],
				)
				if r2_dec.want && r2_dec.has_budget && engine.session_lattice_matches(&entry.sess, rd) {
					pref_res, cerr := engine.convert_with_prefix(
						st.eng,
						r2_dec.prefix,
						engine.ROUND2_MAX_CANDS,
						engine.SECOND_ROUND_MAX_POPS,
						entry.sess.constraints[:],
						st.allocator,
					)
					entry.path_ok_failures += u64(pref_res.path_ok_failures)
					st.total_path_ok_failures += u64(pref_res.path_ok_failures)
					if cerr == .None && !pref_res.path_ok_failed && len(pref_res.candidates) > 0 {
						hold_out, hold_err := engine.session_scores(&entry.sess, res.meta.gen, true, true, lp1[:n1], nil, params, req_left, req_right, req_ctx_range)
						if hold_err == .None && hold_out.effect.second {
							left := entry.ctx_left if (st.use_context && entry.has_context) else ""
							right := entry.ctx_right if (st.use_context && entry.has_context) else ""
							surf2: [model.MAX_CANDIDATES]string
							model_rd_buf2: [engine.MAX_MIXED_SURF_BYTES]u8
							model_rd2 := engine.session_model_reading(&entry.sess, model_rd_buf2[:])
							if len(model_rd2) == 0 {
								model_rd2 = rd
							}
							req2, rok2 := engine.build_request(left, right, model_rd2, pref_res.candidates, entry.rank_deadline, surf2[:], req_ctx_range, model.COMPOSITION_RESERVE_TOKENS)
							if rok2 {
								meta2 := worker.Job_Meta{
									session_id      = u64(entry.id),
									gen             = res.meta.gen,
									round           = 2,
									allow_generate  = false,
									live            = res.meta.live,
									has_constraints = res.meta.has_constraints,
								}
								ticket2, pok2 := worker.publish(st.model_worker, .Rank, meta2, req2)
								if pok2 {
									entry.round2_cands = pref_res.candidates
									entry.round2_gen = res.meta.gen
									entry.active_ticket = ticket2
									entry.active_round = 2
									st.model_round2_published += 1
									// Round 1 is held; display stays untouched until round 2 resolves.
									return
								}
							}
							// Could not publish round 2: free candidates and immediately apply held round 1.
							engine.free_prefix_result(&pref_res, st.allocator)
							fb_out, fb_err := engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
							if fb_err == .None {
								apply_async_model_output(st, entry, client, fb_out, res.meta.gen, prev_marked, has_prev)
							}
							return
						}
						engine.free_prefix_result(&pref_res, st.allocator)
						if hold_err == .None && hold_out.effect.apply {
							apply_async_model_output(st, entry, client, hold_out, res.meta.gen, prev_marked, has_prev)
						}
						return
					}
					engine.free_prefix_result(&pref_res, st.allocator)
				}
			}
		}
	}

	out, err := engine.session_scores(&entry.sess, res.meta.gen, true, false, lp1[:qn1], nil, params, req_left, req_right, req_ctx_range)
	if err == .None {
		apply_async_model_output(st, entry, client, out, res.meta.gen, prev_marked, has_prev)
		if !entry.closed && entry.active_ticket == 0 {
			if entry.sess.comp.mode == .Choose && !entry.sess.choose_touched &&
			   !entry.sess.kana_list_reordered &&
			   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != res.meta.gen) {
				_ = publish_pause_english_decision(st, entry, res.meta.gen, for_choose = true)
			} else if entry_in_calm_live_edit(entry) && entry.calm.pause_applied_gen == res.meta.gen {
				_ = publish_pause_english_decision(st, entry, res.meta.gen, for_choose = false)
			}
		}
	}
}

@(private = "package")
apply_mixed_rank_result :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, res: ^worker.Result) {
	if entry.active_ticket == 0 || res.ticket != entry.active_ticket ||
	   entry.active_round != MIXED_ROUND || !entry.has_mixed_pending ||
	   entry.mixed_attempt_gen != res.meta.gen {
		st.model_results_ignored += 1
		return
	}
	entry.active_ticket = 0
	entry.active_round = 0
	set := entry.mixed_pending_set
	entry.mixed_pending_set = {}
	entry.has_mixed_pending = false
	defer engine.free_mixed_candidate_set(&set)

	req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
	req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
	req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))

	if res.delivery == .Scores && res.status == .Scores &&
	   res.job != nil && entry.sess.comp.reading > 0 &&
	   entry_in_calm_live_edit(entry) && entry.sess.comp.gen == res.meta.gen {
		sc := worker.result_scores(res)
		if len(sc) == set.count + set.bracket_count + 1 {
			dec := engine.decide_mixed_candidate(&entry.sess, &set, sc, req_left, req_right, req_ctx_range)
			if st.mixed_ab_capture {
				dec_no_kw := engine.decide_mixed_candidate(&entry.sess, &set, sc, req_left, req_right, req_ctx_range, use_keep_whole = false)
				dec_no_gd := engine.decide_mixed_candidate(&entry.sess, &set, sc, req_left, req_right, req_ctx_range, use_keep_whole = true, use_particle_guard = false)
				s_no_kw := set.cands[dec_no_kw.winner_idx].surface if (dec_no_kw.accept && dec_no_kw.winner_idx >= 0 && dec_no_kw.winner_idx < set.count) else set.jp_surface
				s_no_gd := set.cands[dec_no_gd.winner_idx].surface if (dec_no_gd.accept && dec_no_gd.winner_idx >= 0 && dec_no_gd.winner_idx < set.count) else set.jp_surface
				entry.mixed_ab_no_kw_len = u16(min(len(s_no_kw), len(entry.mixed_ab_no_kw_buf)))
				copy(entry.mixed_ab_no_kw_buf[:entry.mixed_ab_no_kw_len], transmute([]u8)s_no_kw[:entry.mixed_ab_no_kw_len])
				entry.mixed_ab_no_guard_len = u16(min(len(s_no_gd), len(entry.mixed_ab_no_guard_buf)))
				copy(entry.mixed_ab_no_guard_buf[:entry.mixed_ab_no_guard_len], transmute([]u8)s_no_gd[:entry.mixed_ab_no_guard_len])
				entry.mixed_ab_valid = true
			}
			base := sc[0]
			if dec.accept do base = sc[dec.winner_idx + 1]
			previous: model.Score
			if set.has_prev_decided && 0 <= set.prev_decided_idx && set.prev_decided_idx < set.count {
				previous = sc[set.prev_decided_idx + 1]
			}
			decided := entry.sess.decided_mixed[:entry.sess.decided_mixed_count]
			if idx := engine.bracket_winner(base, sc[set.count + 1:], set.brackets[:set.bracket_count], decided, previous); idx >= 0 {
				if install_bracket_winner(entry, &set.brackets[idx]) {
					entry.kana_english_attempt_gen = res.meta.gen
					apply_bracket_preview(st, entry, client, res.meta.gen)
					return
				}
			}
			// Record list-lead decision ONLY when a sub-span mixed candidate did NOT win
			// (otherwise setting whole-comp lead would displace the winning mixed segment at Space!).
			if !entry.sess.typed.prefix_trimmed && entry.sess.english.count >= 2 {
				tw := engine.typed_ascii_word(&entry.sess)
				sub_span_won := dec.accept && dec.winner_idx >= 0 && dec.winner_idx < set.count &&
					set.cands[dec.winner_idx].surface != tw
				if sub_span_won {
					engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, false, false)
					entry.kana_english_attempt_gen = res.meta.gen
				} else {
					for ci in 0 ..< set.count {
						if set.cands[ci].surface == tw {
							lead := engine.should_lead_kana_letters_list(sc[0], sc[ci + 1])
							engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead, false)
							entry.kana_english_attempt_gen = res.meta.gen
							break
						}
					}
				}
			}
			changed, aerr := engine.session_apply_mixed_decision(&entry.sess, &set, dec)
			if aerr == .None && changed {
				entry.calm.fallback_deadline_ns = 0
				entry.calm.fallback_gen = 0
				entry.calm.nonfinal_updated_gen = res.meta.gen
				if entry.calm.pause_applied_gen == res.meta.gen {
					aok, drew := calm_apply_post_pause_to_client(st, entry, client, res.meta.gen)
					if entry.closed || !aok {
						return
					}
					if drew {
						entry.model_revisions += 1
						st.model_results_applied += 1
					}
				} else {
					calm_sync_entry_pause(st, entry)
				}
				entry.last_applied_gen = res.meta.gen
				engine.session_scrub_buffers(&entry.sess)
				return
			}
		}
	} else {
		st.model_results_ignored += 1
	}
	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0
	calm_sync_entry_pause(st, entry)
}

@(private = "file")
apply_second_rank_result :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	res: ^worker.Result,
	params: engine.Rank_Params,
	req_left, req_right: string,
	req_ctx_range: model.Context_Range,
	prev_marked: string,
	has_prev: bool,
) {
	candidates: []engine.Candidate_Output = nil
	if entry.round2_gen == res.meta.gen {
		candidates = entry.round2_cands
		entry.round2_cands = nil
		entry.round2_gen = 0
	} else {
		clear_entry_round2_cands(st, entry)
	}
	defer free_candidate_slice(candidates, st.allocator)

	out: engine.Step_Output
	err: engine.Error
	if res.delivery == .Scores && res.status == .Scores && len(candidates) > 0 {
		scores := worker.result_scores(res)
		quantized: [model.MAX_CANDIDATES]i32
		score_count, scores_valid := engine.quantize_scores(scores, quantized[:])
		if scores_valid && score_count > 0 {
			out, err = engine.session_scores(&entry.sess, res.meta.gen, true, false, quantized[:score_count], candidates, params, req_left, req_right, req_ctx_range)
		} else {
			out, err = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		}
	} else {
		// Failed, cancelled, or late round 2 resolves the held round 1 via core/compose.scores (design 5.3, 7.1).
		out, err = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
	}
	if err == .None {
		apply_async_model_output(st, entry, client, out, res.meta.gen, prev_marked, has_prev)
	}
}

capture_real_marked_eval :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	return capture_real_marked(entry, buf)
}

// Capture the current real conversion marked string into `buf` (from `entry.sess.display_segs`
// or `english_word` when `english.visible`), independent of any calm presentation deferral.
@(private = "package")
capture_real_marked :: proc(entry: ^Session_Entry, buf: []u8, space_baseline := false) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	if entry.sess.english.visible {
		w := engine.english_word(&entry.sess)
		if len(w) > len(buf) {
			return "", false
		}
		copy(buf[:len(w)], transmute([]u8)w)
		return string(buf[:len(w)]), true
	}
	segs := engine.session_display_segs(&entry.sess)
	restore_search_marks := false
	if space_baseline {
		// Restore the key reading before comparing a completed pair with Japanese.
		for sg in segs {
			if space_uses_mark_reading(&entry.sess, sg) {
				restore_search_marks = true
				break
			}
		}
	}
	if !restore_search_marks && entry.sess.comp.mode == .Choose && entry.sess.mixed_span_preview && entry.sess.mixed_preview_len > 0 {
		w := string(entry.sess.mixed_preview_buf[:entry.sess.mixed_preview_len])
		if len(w) > len(buf) {
			return "", false
		}
		copy(buf[:len(w)], transmute([]u8)w)
		return string(buf[:len(w)]), true
	}
	if !restore_search_marks && entry.sess.comp.mode == .Choose && entry.sess.whole_comp_preview &&
	   entry.sess.focused_cand >= 0 && entry.sess.focused_cand < len(entry.sess.seg_cands) {
		w := entry.sess.seg_cands[entry.sess.focused_cand].surface
		if len(w) > len(buf) {
			return "", false
		}
		copy(buf[:len(w)], transmute([]u8)w)
		return string(buf[:len(w)]), true
	}
	pos := 0
	for sg in segs {
		surface := sg.reading if restore_search_marks && space_uses_mark_reading(&entry.sess, sg) else sg.surface
		if pos + len(surface) > len(buf) {
			return "", false
		}
		pos += copy(buf[pos:], surface)
	}
	plen := int(entry.sess.kana_state.pending_len)
	if plen > 0 {
		if plen > len(entry.sess.kana_state.pending) || pos + plen > len(buf) {
			return "", false
		}
		copy(buf[pos:pos + plen], entry.sess.kana_state.pending[:plen])
		pos += plen
	}
	return string(buf[:pos]), true
}

@(private = "file")
space_uses_mark_reading :: proc(s: ^engine.Session, sg: engine.Session_Segment) -> bool {
	if !sg.search_mark || sg.start < s.settled_end do return false
	for c in s.constraints {
		if c.start < sg.end && sg.start < c.end && c.value != "" do return false
	}
	return true
}

@(private = "package")
apply_async_model_output :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	out: engine.Step_Output,
	gen: u32,
	prev_marked: string,
	has_prev_marked: bool,
) -> bool {
	if entry == nil || entry.closed || client == nil || client_aborted(client) {
		return false
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	if !out.effect.apply {
		return false
	}
	if entry_has_deferred_stop(entry) {
		return false
	}
	if entry.sess.comp.mode == .Empty || entry.sess.comp.mode == .Choose {
		return false
	}
	if entry.sess.comp.mode == .Edit && !entry.sess.comp.live {
		return false
	}
	if entry.mark_state == .None || len(out.marked) == 0 {
		return false
	}

	// Live Edit uses calm presentation: at most one non-pause update per key, touching only
	// segments before the last one, while the last segment waits for a follow-up segment or pause.
	if entry_in_calm_live_edit(entry) {
		aok, drew := calm_apply_nonfinal_to_client(st, entry, client, gen, is_fallback = false)
		if entry.closed || !aok {
			return false
		}
		if drew {
			entry.model_revisions += 1
			st.model_results_applied += 1
		}
		entry.last_applied_gen = gen
		engine.session_scrub_buffers(&entry.sess)
		return true
	}

	changed := !has_prev_marked || out.marked != prev_marked
	if changed {
		mstat, accepted, called := set_client_marked_combined_ex(st, entry, client, out.marked)
		if entry.closed || !accepted || mstat == .Refused {
			return false
		}
		if called {
			entry.model_revisions += 1
			st.model_results_applied += 1
		}
	}
	entry.last_applied_gen = gen
	engine.session_scrub_buffers(&entry.sess)
	return true
}

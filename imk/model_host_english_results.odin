// Applies English ranking scores to live text and candidate lists. It resolves the
// empty-context baseline before choosing whether a complete Romaji word should replace Japanese.
package imk

import "konbu:engine"
import "konbu:model"
import "konbu:worker"

@(private = "package")
apply_english_rank_result :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, res: ^worker.Result) {
	if entry.active_ticket == 0 || res.ticket != entry.active_ticket ||
	   (entry.active_round != ENGLISH_ROUND && entry.active_round != ENGLISH_BASE_ROUND) {
		st.model_results_ignored += 1
		return
	}
	entry.active_ticket = 0
	entry.active_round = 0

	brackets := entry.mixed_pending_set
	entry.mixed_pending_set = {}
	entry.has_mixed_pending = false
	defer engine.free_mixed_candidate_set(&brackets)

	params := effective_rank_params(st)
	prev_buf: [1024]u8
	prev_marked, has_prev := capture_real_marked(entry, prev_buf[:])
	en_word := engine.typed_ascii_word(&entry.sess)
	pair_surf := string(entry.english_req_pair_buf[:entry.english_req_pair_len])
	if res.meta.round == ENGLISH_ROUND {
		apply_english_scores(st, entry, client, res, params, en_word, pair_surf, prev_marked, has_prev,
		                     brackets.brackets[:brackets.bracket_count])
		return
	}
	apply_english_baseline_scores(st, entry, client, res, params, en_word, pair_surf, prev_marked, has_prev)
}

@(private = "file")
apply_english_scores :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	res: ^worker.Result,
	params: engine.Rank_Params,
	en_word, pair_surf, prev_marked: string,
	has_prev: bool,
	brackets: []engine.Mixed_Sentence_Cand,
) {
	clear_entry_english_pending(entry)
	has_ascii := entry.english_req_has_ascii
	has_pair := entry.english_req_has_pair
	romaji_complete := entry.english_req_romaji_complete
	want_n := 1 + (1 if has_ascii else 0) + (1 if has_pair else 0)
	bracket_n := len(brackets)
	ascii_idx := 1 if has_ascii else -1
	pair_idx := (2 if has_ascii else 1) if has_pair else -1

	if entry.sess.comp.mode == .Choose {
		if res.delivery == .Scores && res.status == .Scores &&
		   res.job != nil && len(res.job.candidates) >= want_n &&
		   len(res.job.candidates) <= want_n + engine.MAX_BRACKET_CANDS {
			sc := worker.result_scores(res)
			// Space releases the rendered bracket set. The job still owns the
			// scored surfaces, with the existing list leaders at the front.
			if len(sc) == len(res.job.candidates) {
				lead_ascii := has_ascii && engine.should_lead_kana_letters_list(sc[0], sc[ascii_idx])
				lead_pair := has_pair && engine.should_prefer_kana_letters(sc[0], sc[pair_idx])
				if lead_ascii && lead_pair {
					lead_ascii, lead_pair = compare_english_forms(sc[0], sc[ascii_idx], sc[pair_idx])
				}
				apply_english_list_lead(st, entry, client, res.meta.gen, lead_ascii, lead_pair)
				return
			}
		}
		st.model_results_ignored += 1
		return
	}

	req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
	req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
	req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))
	prefer_en := false
	prefer_pair := false
	lead_ascii := false
	lead_pair := false

	if res.delivery == .Scores && res.status == .Scores &&
	   !entry.sess.english.visible &&
	   entry.sess.comp.mode == .Edit && entry.sess.comp.live && !entry.sess.comp.escaped && !entry.sess.comp.secure &&
	   res.job != nil && len(res.job.candidates) == want_n + bracket_n {
		sc := worker.result_scores(res)
		if len(sc) == want_n + bracket_n {
			if has_pair && len(pair_surf) > 0 && res.job.candidates[pair_idx] == pair_surf {
				prefer_pair = engine.should_prefer_kana_letters(sc[0], sc[pair_idx])
				lead_pair = prefer_pair
			}
			if has_ascii && len(en_word) > 0 && res.job.candidates[ascii_idx] == en_word {
				lead_ascii = engine.should_lead_kana_letters_list(sc[0], sc[ascii_idx])
				if !romaji_complete {
					// Kana mode OR Romaji incomplete-kana (`git`, `tmux`, `mp3`, `foo-bar`, `node.js`):
					// raw Self-LM margin d > 0.5 (also without context).
					prefer_en = engine.should_prefer_kana_letters(sc[0], sc[ascii_idx])
				} else {
					// Romaji complete-kana (`make`, `konbu`, `you`, `name`, `data`):
					// right context: d > 0; left-only: d - b > 0.5; no context: Japanese.
					has_left, has_right := engine.english_has_context(req_left, req_right, req_ctx_range)
					if has_right {
						prefer_en = engine.should_prefer_english(sc[0], sc[ascii_idx], req_left, req_right, req_ctx_range)
					} else if has_left {
						if _, d_ok := engine.english_self_lm_diff(sc[0], sc[ascii_idx]); d_ok {
							jp_surface := res.job.candidates[0]
							if base_diff, base_found := english_base_cache_lookup(st, jp_surface, en_word); base_found {
								prefer_en = engine.should_prefer_english(
									sc[0], sc[ascii_idx], req_left, req_right, req_ctx_range,
									has_base = true, base_diff = base_diff,
								)
							} else if len(jp_surface) > 0 && len(jp_surface) <= len(entry.english_pending_jp_buf) &&
							          len(en_word) <= len(entry.english_pending_en_buf) &&
							          len(res.job.reading) > 0 &&
							          publish_english_base_decision(
								          st, entry, res.meta.gen, res.job.reading, jp_surface, en_word,
								          req_ctx_range, entry.rank_deadline,
							          ) {
								entry.english_pending_valid = true
								entry.english_pending_gen = res.meta.gen
								entry.english_pending_jp_score = sc[0]
								entry.english_pending_en_score = sc[ascii_idx]
								copy(entry.english_pending_jp_buf[:len(jp_surface)], transmute([]u8)jp_surface)
								entry.english_pending_jp_len = u8(len(jp_surface))
								copy(entry.english_pending_en_buf[:len(en_word)], transmute([]u8)en_word)
								entry.english_pending_en_len = u16(len(en_word))
								entry.english_pending_has_pair = has_pair
								if has_pair {
									entry.english_pending_pair_sc = sc[pair_idx]
								}
								// Wait for ENGLISH_BASE_ROUND within the same deadline.
								return
							}
						}
					}
				}
			}
			if prefer_en && prefer_pair {
				prefer_en, prefer_pair = compare_english_forms(sc[0], sc[ascii_idx], sc[pair_idx])
			}
			if lead_ascii && lead_pair {
				lead_ascii, lead_pair = compare_english_forms(sc[0], sc[ascii_idx], sc[pair_idx])
			}
			base := sc[0]
			if prefer_en do base = sc[ascii_idx]
			if prefer_pair do base = sc[pair_idx]
			if !entry.sess.comp.held && entry_in_calm_live_edit(entry) &&
			   entry.mark_state != .None && !entry_has_deferred_stop(entry) {
				decided := entry.sess.decided_mixed[:entry.sess.decided_mixed_count]
				if idx := engine.bracket_winner(base, sc[want_n:], brackets, decided); idx >= 0 {
					if install_bracket_winner(entry, &brackets[idx]) {
						engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, false, false)
						apply_bracket_preview(st, entry, client, res.meta.gen)
						return
					}
				}
			}
			engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead_ascii, lead_pair)
		}
	}
	finish_english_decision(
		st, entry, client, res, prefer_en, prefer_pair, en_word, pair_surf,
		params, req_left, req_right, req_ctx_range, prev_marked, has_prev,
	)
}

@(private = "file")
apply_english_baseline_scores :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	res: ^worker.Result,
	params: engine.Rank_Params,
	en_word, pair_surf, prev_marked: string,
	has_prev: bool,
) {
	// ENGLISH_BASE_ROUND result: resolve the pending left-only Romaji complete-kana decision using `b`.
	pending_valid := entry.english_pending_valid
	pending_gen := entry.english_pending_gen
	pending_japanese_score := entry.english_pending_jp_score
	pending_english_score := entry.english_pending_en_score
	pending_japanese_buf := entry.english_pending_jp_buf
	pending_japanese_len := entry.english_pending_jp_len
	pending_english_buf := entry.english_pending_en_buf
	pending_english_len := entry.english_pending_en_len
	pending_has_pair := entry.english_pending_has_pair
	pending_pair_score := entry.english_pending_pair_sc
	clear_entry_english_pending(entry)

	cur_left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	cur_right := entry.ctx_right if (st.use_context && entry.has_context) else ""
	current_context_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
	pending_japanese := string(pending_japanese_buf[:pending_japanese_len])
	pending_english := string(pending_english_buf[:pending_english_len])

	// If Space opened Choose while ENGLISH_BASE_ROUND was in flight, still cache `b` if valid
	// and apply the 95% list-leader decision once while the list remains untouched.
	if entry.sess.comp.mode == .Choose {
		if pending_valid && pending_gen == res.meta.gen && !entry.sess.comp.secure {
			if res.delivery == .Scores && res.status == .Scores &&
			   res.job != nil && len(res.job.candidates) == 2 &&
			   res.job.candidates[0] == pending_japanese && res.job.candidates[1] == pending_english {
				sc := worker.result_scores(res)
				if len(sc) == 2 {
					if base_diff, base_ok := engine.english_self_lm_diff(sc[0], sc[1]); base_ok {
						english_base_cache_store(st, pending_japanese, pending_english, base_diff)
					}
				}
			}
			lead_ascii := len(en_word) > 0 && pending_english == en_word &&
				engine.should_lead_kana_letters_list(pending_japanese_score, pending_english_score)
			lead_pair := pending_has_pair && len(pair_surf) > 0 &&
				engine.should_prefer_kana_letters(pending_japanese_score, pending_pair_score)
			if lead_ascii && lead_pair {
				lead_ascii, lead_pair = compare_english_forms(pending_japanese_score, pending_english_score, pending_pair_score)
			}
			apply_english_list_lead(st, entry, client, res.meta.gen, lead_ascii, lead_pair)
			return
		}
		st.model_results_ignored += 1
		return
	}

	prefer_en := false
	prefer_pair := false
	if pending_valid && pending_gen == res.meta.gen &&
	   res.delivery == .Scores && res.status == .Scores &&
	   !entry.sess.english.visible &&
	   entry.sess.comp.mode == .Edit && entry.sess.comp.live && !entry.sess.comp.escaped && !entry.sess.comp.secure &&
	   res.job != nil && len(res.job.candidates) == 2 &&
	   len(en_word) > 0 && pending_english == en_word &&
	   res.job.candidates[0] == pending_japanese && res.job.candidates[1] == pending_english {
		sc := worker.result_scores(res)
		if len(sc) == 2 {
			if base_diff, base_ok := engine.english_self_lm_diff(sc[0], sc[1]); base_ok {
				english_base_cache_store(st, pending_japanese, pending_english, base_diff)
				prefer_en = engine.should_prefer_english(
					pending_japanese_score, pending_english_score, cur_left, cur_right, current_context_range,
					has_base = true, base_diff = base_diff,
				)
			}
		}
		lead_ascii := engine.should_lead_kana_letters_list(pending_japanese_score, pending_english_score)
		lead_pair := false
		if pending_has_pair && len(pair_surf) > 0 {
			prefer_pair = engine.should_prefer_kana_letters(pending_japanese_score, pending_pair_score)
			lead_pair = prefer_pair
			if prefer_en && prefer_pair {
				prefer_en, prefer_pair = compare_english_forms(pending_japanese_score, pending_english_score, pending_pair_score)
			}
			if lead_ascii && lead_pair {
				lead_ascii, lead_pair = compare_english_forms(pending_japanese_score, pending_english_score, pending_pair_score)
			}
		}
		engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead_ascii, lead_pair)
	}
	finish_english_decision(
		st, entry, client, res, prefer_en, prefer_pair, en_word, pair_surf,
		params, cur_left, cur_right, current_context_range, prev_marked, has_prev,
	)
}

@(private = "file")
finish_english_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	res: ^worker.Result,
	prefer_en: bool,
	prefer_pair: bool,
	en_word: string,
	pair_surface: string,
	params: engine.Rank_Params,
	req_left: string,
	req_right: string,
	req_ctx_range: model.Context_Range,
	prev_marked: string,
	has_prev: bool,
) {
	was_held := entry.sess.comp.held
	if entry.sess.comp.reading >= 2 && (was_held || entry.sess.comp.refined != res.meta.gen) {
		out, err := engine.session_scores(&entry.sess, res.meta.gen, prefer_en || prefer_pair, false, nil, nil, params, req_left, req_right, req_ctx_range)
		if err != .None {
			return
		}
		if !out.effect.accepted && entry.sess.comp.refined != res.meta.gen {
			st.model_results_ignored += 1
			return
		}
		entry.path_ok_failures += u64(out.path_ok_failures)
		st.total_path_ok_failures += u64(out.path_ok_failures)
		if was_held && !prefer_en && !prefer_pair {
			_ = apply_async_model_output(st, entry, client, out, res.meta.gen, prev_marked, has_prev)
			return
		}
	}
	if entry.closed || client == nil || client_aborted(client) ||
	   entry_has_deferred_stop(entry) ||
	   entry.mark_state == .None || !entry_in_calm_live_edit(entry) || entry.sess.comp.gen != res.meta.gen {
		return
	}
	if prefer_pair && len(pair_surface) > 0 {
		if !engine.session_set_pair_preview(&entry.sess, pair_surface) {
			return
		}
	} else if prefer_en && len(en_word) > 0 {
		entry.sess.english.pair_visible = false
		entry.sess.english.visible = true
	} else {
		if res.delivery != .Scores || res.status != .Scores {
			st.model_results_ignored += 1
		}
		entry.calm.fallback_deadline_ns = 0
		entry.calm.fallback_gen = 0
		calm_sync_entry_pause(st, entry)
		return
	}

	apply_bracket_preview(st, entry, client, res.meta.gen)
}

// A winner that is already on screen reports no change. It still wins, so the
// ordinary decision must not replace it.
@(private = "package")
install_bracket_winner :: proc(entry: ^Session_Entry, cand: ^engine.Mixed_Sentence_Cand) -> bool {
	changed, err := engine.session_apply_mixed_sentence(&entry.sess, cand)
	if err != .None do return false
	if changed do return true
	buf: [1024]u8
	shown, ok := capture_real_marked(entry, buf[:])
	return ok && shown == cand.surface
}

@(private = "package")
apply_bracket_preview :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, gen: u32) {
	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0
	entry.calm.nonfinal_updated_gen = gen
	if entry.calm.pause_applied_gen == gen {
		aok, drew := calm_apply_post_pause_to_client(st, entry, client, gen)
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
	entry.last_applied_gen = gen
	engine.session_scrub_buffers(&entry.sess)
}

@(private = "file")
apply_english_list_lead :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	gen: u32,
	lead_ascii, lead_pair: bool,
) {
	engine.session_set_kana_list_decision(&entry.sess, gen, lead_ascii, lead_pair)
	if !(lead_ascii || lead_pair) || entry.sess.choose_touched || entry.sess.kana_list_reordered {
		return
	}
	if !engine.session_reorder_kana_letters_first(&entry.sess) {
		return
	}
	buf: [4096]u8
	text, valid := capture_real_marked(entry, buf[:])
	if !valid {
		return
	}
	mark_status, accepted, _ := set_client_marked_combined_ex(st, entry, client, text)
	if entry.closed || entry_has_deferred_stop(entry) {
		return
	}
	if accepted && mark_status != .Refused {
		_ = calm_sync_from_real(st, entry)
	}
	sync_panel_for_session(st, entry, client, .Char)
	entry.model_revisions += 1
	st.model_results_applied += 1
	engine.session_scrub_buffers(&entry.sess)
}

@(private = "file")
compare_english_forms :: proc(japanese, ascii, paired: model.Score) -> (prefer_ascii, prefer_pair: bool) {
	ascii_diff, has_ascii_diff := engine.english_self_lm_diff(japanese, ascii)
	if !has_ascii_diff {
		return true, true
	}
	pair_diff, has_pair_diff := engine.english_self_lm_diff(japanese, paired)
	if !has_pair_diff {
		return true, true
	}
	if pair_diff >= ascii_diff {
		return false, true
	}
	return true, false
}

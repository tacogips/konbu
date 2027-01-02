// Builds pause and candidate-list requests for English and mixed spans. It retains the
// empty-context English scores with their own privacy expiry.
package imk

import "core:math"
import "core:time"
import "konbu:engine"
import "konbu:model"
import "konbu:worker"

English_Base_Entry :: struct {
	jp:          [128]u8,
	en:          [256]u8,
	jp_len:      u8,
	en_len:      u16,
	diff:        f32,
	used_ns:     i64,
	privacy_gen: u64,
	lru_seq:     u64,
	occupied:    bool,
}

// Bounded in-memory cache capacity for empty-context Self-LM baseline diffs
// `b = self_lm(en|empty) - self_lm(jp|empty)` used in left-only ambiguous English decisions.
ENGLISH_BASE_CACHE_CAP :: 64

// Worker round tags beyond standard Rank rounds 1 and 2 (`WORD_ROUND = 3` in words_darwin.odin).
@(private = "package")
ENGLISH_ROUND      :: u8(4)

@(private = "package")
ENGLISH_BASE_ROUND :: u8(5)

@(private = "package")
MIXED_ROUND        :: u8(6)

// Publish at most ONE combined ENGLISH_ROUND request ([jp, ascii?, pair?]) for `gen`.
@(private = "package")
publish_pause_english_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gen: u32,
	for_choose: bool,
) -> bool {
	if st == nil || st.model_worker == nil || entry == nil || entry.closed || !entry.has_sess {
		return false
	}
	if st.dict_error || entry.sess.comp.secure || entry.sess.comp.pending_insert > 0 {
		return false
	}
	if gen == 0 || entry.sess.comp.gen != gen || entry.kana_english_attempt_gen == gen || (!for_choose && entry.last_failed_gen == gen) {
		return false
	}
	if !for_choose && entry.sess.english.visible {
		return false
	}
	sync_model_status_from_worker(st)
	if !model_is_active(st) {
		return false
	}

	jp_buf: [1024]u8
	jp_surf, jp_ok := capture_real_marked(entry, jp_buf[:], space_baseline = for_choose)
	if !jp_ok || len(jp_surf) == 0 {
		return false
	}
	rd_buf: [512]u8
	rd, rd_ok := capture_reading_with_pending_kana(entry, rd_buf[:])
	if !rd_ok || len(rd) == 0 {
		return false
	}

	left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	right := entry.ctx_right if (st.use_context && entry.has_context) else ""
	ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
	has_left, has_right := engine.english_has_context(left, right, ctx_range)

	ascii_buf: [engine.MAX_TYPED_KEYS]u8
	ascii_word := ""
	has_ascii := false
	romaji_complete := false
	if for_choose {
		if w, wok := engine.kana_list_english_candidate(&entry.sess, ascii_buf[:]); wok && len(w) >= 2 &&
		   w != jp_surf && !engine.english_split_candidate_valid(w, jp_surf) {
			ascii_word = w
			has_ascii = true
			romaji_complete = !entry.sess.kana_mode && entry.sess.english.romaji_complete
		}
	} else {
		if w, rc, wok := engine.typed_english_candidate(&entry.sess); wok && len(w) >= 2 && w != jp_surf {
			if !rc || has_left || has_right {
				ascii_word = w
				has_ascii = true
				romaji_complete = rc
			}
		}
	}

	pair_buf: [288]u8
	pair_surf := ""
	has_pair := false
	if ps, pok := engine.session_paired_candidate(&entry.sess, pair_buf[:]); pok && len(ps) > 0 && ps != jp_surf {
		if !has_ascii || ps != ascii_word {
			pair_surf = ps
			has_pair = true
		}
	}

	brackets_eligible := !for_choose && entry.sess.comp.live && engine.session_may_have_bracket_span(&entry.sess)
	if !has_ascii && !has_pair && !brackets_eligible &&
	   (for_choose || entry.mixed_attempt_gen == gen || !engine.session_may_need_mixed(&entry.sess)) {
		return false
	}

	// True iff `has_pair` comes from a genuine non-natural enclosing pair (not a natural
	// Japanese yoon `ょ` + particle `を` like `きょうの...を...` accidentally matching `(...)`).
	pair_is_yoon_wo := false
	if has_pair && entry.sess.kana_mode {
		if plan, pok := engine.analyze_enclosing_pairs(&entry.sess); pok && plan.matched_pairs == 1 && plan.primary_kind == .Paren {
			m0 := plan.marks[0]
			if m0.ascii == '(' && m0.rune_pos > 0 && int(m0.rune_pos) < int(entry.sess.comp.reading) {
				b0 := int(entry.sess.rune_offs[m0.rune_pos - 1])
				b1 := int(entry.sess.rune_offs[m0.rune_pos])
				if b0 >= 0 && b1 > b0 && b1 <= entry.sess.reading_bytes {
					pr := string(entry.sess.reading_buf[b0:b1])
					if pr == "き" || pr == "し" || pr == "ち" || pr == "に" || pr == "ひ" ||
					   pr == "み" || pr == "り" || pr == "ぎ" || pr == "じ" || pr == "び" || pr == "ぴ" {
						pair_is_yoon_wo = true
					}
				}
			}
		}
	}

	// For live calm pause (`!for_choose`): run mixed-span lattice + cheap-evidence selection
	// unless this is a genuine enclosing pair or a Romaji complete-kana single word with context
	// (which uses the existing ENGLISH_ROUND + ENGLISH_BASE_ROUND path).
	use_mixed := !for_choose &&
		(!has_pair || pair_is_yoon_wo) &&
		!(has_ascii && romaji_complete && (has_left || has_right)) &&
		entry.mixed_attempt_gen != gen &&
		engine.session_may_need_mixed(&entry.sess)

	if use_mixed {
		entry.mixed_attempt_gen = gen
		set, merr := engine.build_mixed_candidates(&entry.sess, st.allocator)
		if merr == .None && !set.skipped && set.count > 0 {
			if !engine.mixed_set_is_simple_whole_word(&entry.sess, &set) {
				score_cands: [engine.MAX_MIXED_CANDS + engine.MAX_BRACKET_CANDS + 1]string
				arena_buf: [(engine.MAX_MIXED_CANDS + engine.MAX_BRACKET_CANDS + 1) * (engine.MAX_MIXED_SURF_BYTES + 8)]u8
				n_sc, _ := engine.prepare_mixed_scoring_candidates(&set, right, ctx_range, score_cands[:], arena_buf[:])
				if n_sc >= 2 {
					deadline_ms := worker.rank_deadline_ms(st.model_worker)
					deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

					clear_entry_round2_cands(st, entry)
					clear_entry_english_pending(entry)
					clear_entry_mixed_pending(entry)

					req := model.Request{
						left                   = left,
						right                  = right,
						reading                = rd,
						candidates             = score_cands[:n_sc],
						deadline               = deadline,
						allow_self_lm_skip     = false,
						self_lm_only           = true,
						context_range          = ctx_range,
						context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
					}
					meta := worker.Job_Meta{
						session_id      = u64(entry.id),
						gen             = gen,
						round           = MIXED_ROUND,
						allow_generate  = false,
						live            = true,
						has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
					}
					ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
					if pok {
						entry.mixed_pending_set = set
						entry.has_mixed_pending = true
						entry.active_ticket = ticket
						entry.active_round = MIXED_ROUND
						entry.rank_gen = gen
						entry.rank_deadline = deadline
						entry.mixed_requested_count += 1
						st.model_requests_published += 1
						return true
					}
				}
				engine.free_mixed_candidate_set(&set)
				return false
			}
			// Simple single whole-composition word (`konbu`, `alt`, `ok`, `Hello`): fall through
			// to 2-cand ENGLISH_ROUND below.
			engine.free_mixed_candidate_set(&set)
		} else {
			if merr == .None {
				engine.free_mixed_candidate_set(&set)
				entry.mixed_skipped_count += 1
			}
			// Skip gate fired (Japanese is good everywhere): only fall through to ENGLISH_ROUND
			// for whole-composition symbol tokens (`a==b`, `(ok)`, `a[0]`, `~/tmp`, `*.txt`) or
			// short <= 3-key Kana words (for Space/live parity on 2-3 char tokens).
			if !(has_ascii && (engine.has_whole_ascii_symbol_token(ascii_word) || (entry.sess.kana_mode && len(ascii_word) <= 3))) {
				if !brackets_eligible do return false
				// The existing skip gate would keep Japanese. Any ASCII or pair
				// reading that competes here comes from the bracket search.
				has_ascii, has_pair = false, false
			}
		}
	}

	if !has_ascii && !has_pair && !brackets_eligible {
		return false
	}

	cands: [3 + engine.MAX_BRACKET_CANDS]string
	n_cands := 1
	cands[0] = jp_surf
	if has_ascii {
		cands[n_cands] = ascii_word
		n_cands += 1
	}
	if has_pair {
		cands[n_cands] = pair_surf
		n_cands += 1
	}

	set: engine.Mixed_Candidate_Set
	defer engine.free_mixed_candidate_set(&set)
	if brackets_eligible {
		set, _ = engine.build_mixed_candidates(&entry.sess, st.allocator, regular = false)
		for &cand in set.brackets[:set.bracket_count] {
			cands[n_cands] = cand.surface
			n_cands += 1
		}
	}
	if n_cands < 2 do return false

	deadline_ms := worker.rank_deadline_ms(st.model_worker)
	deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)

	req := model.Request{
		left                   = left,
		right                  = right,
		reading                = rd,
		candidates             = cands[:n_cands],
		deadline               = deadline,
		allow_self_lm_skip     = false,
		self_lm_only           = true,
		context_range          = ctx_range,
		context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
	}
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = gen,
		round           = ENGLISH_ROUND,
		allow_generate  = false,
		live            = true,
		has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if !pok {
		return false
	}
	if set.bracket_count > 0 {
		entry.mixed_pending_set = set
		entry.has_mixed_pending = true
		set = {}
	}
	entry.kana_english_attempt_gen = gen
	entry.active_ticket = ticket
	entry.active_round = ENGLISH_ROUND
	entry.rank_gen = gen
	entry.rank_deadline = deadline
	entry.english_req_has_ascii = has_ascii
	entry.english_req_has_pair = has_pair
	entry.english_req_romaji_complete = romaji_complete
	if has_pair && len(pair_surf) <= len(entry.english_req_pair_buf) {
		copy(entry.english_req_pair_buf[:len(pair_surf)], transmute([]u8)pair_surf)
		entry.english_req_pair_len = u16(len(pair_surf))
	} else {
		entry.english_req_pair_len = 0
	}
	st.model_requests_published += 1
	return true
}

// True iff `entry` will want a pause-time English/symbol/pair/mixed judgement once typing pauses.
@(private = "package")
entry_needs_pause_english :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || st.model_worker == nil || entry == nil || entry.closed || !entry.has_sess {
		return false
	}
	if st.dict_error || !model_is_active(st) || entry.sess.english.visible || entry.sess.comp.secure {
		return false
	}
	if entry.mixed_attempt_gen != entry.sess.comp.gen && engine.session_may_need_mixed(&entry.sess) {
		return true
	}
	if entry.kana_english_attempt_gen == entry.sess.comp.gen {
		return false
	}
	if entry.sess.comp.live && engine.session_may_have_bracket_span(&entry.sess) do return true
	if w, romaji_complete, ok := engine.typed_english_candidate(&entry.sess); ok {
		_ = w
		if !romaji_complete {
			return true
		}
		// Single-kana complete Romaji syllables (e.g. "ha" -> "は") do not trigger model judgement.
		if entry.sess.comp.reading < 2 {
			return false
		}
		left := entry.ctx_left if (st.use_context && entry.has_context) else ""
		right := entry.ctx_right if (st.use_context && entry.has_context) else ""
		ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
		has_left, has_right := engine.english_has_context(left, right, ctx_range)
		if has_left || has_right {
			return true
		}
	}
	if plan, pok := engine.analyze_enclosing_pairs(&entry.sess); pok && plan.matched_pairs > 0 {
		return true
	}
	return false
}

@(private = "package")
clear_entry_english_pending :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.english_pending_valid = false
	entry.english_pending_gen = 0
	entry.english_pending_jp_score = {}
	entry.english_pending_en_score = {}
	entry.english_pending_jp_buf = {}
	entry.english_pending_jp_len = 0
	entry.english_pending_en_buf = {}
	entry.english_pending_en_len = 0
	entry.english_pending_has_pair = false
	entry.english_pending_pair_sc = {}
}

@(private = "package")
clear_entry_mixed_pending :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if entry.has_mixed_pending {
		engine.free_mixed_candidate_set(&entry.mixed_pending_set)
		entry.has_mixed_pending = false
	}
}

@(private = "package")
clear_english_base_cache :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	st.english_base_cache = {}
	st.english_base_count = 0
	st.english_base_lru_seq = 0
}

@(private = "package")
expire_english_base_cache :: proc(st: ^Session_Table, now: i64, expire_ns: i64) -> (min_rem: i64, has_pending: bool, expired_any: bool) {
	if st == nil || st.english_base_count <= 0 {
		return 0, false, false
	}
	count := 0
	for &e in st.english_base_cache {
		if !e.occupied {
			continue
		}
		if now - e.used_ns >= expire_ns {
			e = {}
			expired_any = true
			continue
		}
		count += 1
		rem := expire_ns - (now - e.used_ns)
		if rem < 0 do rem = 0
		if !has_pending || rem < min_rem {
			min_rem = rem
			has_pending = true
		}
	}
	st.english_base_count = count
	return min_rem, has_pending, expired_any
}

@(private = "package")
fire_english_base_privacy_gen :: proc(st: ^Session_Table, gen: u64, now: i64, expire_ns: i64) -> bool {
	if st == nil || gen == 0 || st.english_base_count <= 0 {
		return false
	}
	cleared := false
	for &e in st.english_base_cache {
		if e.occupied && e.privacy_gen == gen && now - e.used_ns >= expire_ns {
			e = {}
			if st.english_base_count > 0 {
				st.english_base_count -= 1
			}
			cleared = true
		}
	}
	return cleared
}

@(private = "package")
english_base_cache_lookup :: proc(st: ^Session_Table, jp: string, en: string) -> (diff: f32, found: bool) {
	if st == nil || !st.initialized || st.english_base_count <= 0 {
		return 0, false
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	_, _, expired_any := expire_english_base_cache(st, now, expire_ns)
	if expired_any {
		sync_privacy_timer_after_clear(st)
	}
	if len(jp) == 0 || len(jp) > len(English_Base_Entry{}.jp) || len(en) == 0 || len(en) > len(English_Base_Entry{}.en) {
		return 0, false
	}
	for &e in st.english_base_cache {
		if !e.occupied {
			continue
		}
		if int(e.jp_len) == len(jp) && int(e.en_len) == len(en) &&
		   string(e.jp[:e.jp_len]) == jp && string(e.en[:e.en_len]) == en {
			st.english_base_lru_seq += 1
			e.lru_seq = st.english_base_lru_seq
			e.used_ns = now
			e.privacy_gen = next_privacy_token(st)
			schedule_privacy_timer(st, 0, e.privacy_gen)
			return e.diff, true
		}
	}
	return 0, false
}

@(private = "package")
english_base_cache_store :: proc(st: ^Session_Table, jp: string, en: string, diff: f32) {
	if st == nil || !st.initialized || !st.use_context || !model_is_active(st) {
		return
	}
	if st.is_secure_input != nil && st.is_secure_input() {
		return
	}
	if len(jp) == 0 || len(jp) > len(English_Base_Entry{}.jp) || len(en) == 0 || len(en) > len(English_Base_Entry{}.en) {
		return
	}
	if math.is_nan(diff) || math.is_inf(diff, 0) {
		return
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	_, _, _ = expire_english_base_cache(st, now, expire_ns)

	target := -1
	free_slot := -1
	lru_slot := 0
	for &e, i in st.english_base_cache {
		if !e.occupied {
			if free_slot < 0 {
				free_slot = i
			}
			continue
		}
		if int(e.jp_len) == len(jp) && int(e.en_len) == len(en) &&
		   string(e.jp[:e.jp_len]) == jp && string(e.en[:e.en_len]) == en {
			target = i
			break
		}
		if !st.english_base_cache[lru_slot].occupied || e.lru_seq < st.english_base_cache[lru_slot].lru_seq {
			lru_slot = i
		}
	}
	was_new := false
	if target < 0 {
		if free_slot >= 0 {
			target = free_slot
			was_new = true
		} else {
			target = lru_slot
			st.english_base_cache[target] = {}
		}
	}
	slot := &st.english_base_cache[target]
	slot^ = {}
	copy(slot.jp[:len(jp)], transmute([]u8)jp)
	copy(slot.en[:len(en)], transmute([]u8)en)
	slot.jp_len = u8(len(jp))
	slot.en_len = u16(len(en))
	slot.diff = diff
	slot.used_ns = now
	st.english_base_lru_seq += 1
	slot.lru_seq = st.english_base_lru_seq
	slot.privacy_gen = next_privacy_token(st)
	slot.occupied = true
	if was_new {
		st.english_base_count += 1
	}
	schedule_privacy_timer(st, 0, slot.privacy_gen)
}

@(private = "file")
capture_reading_with_pending_kana :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	s := &entry.sess
	rlen := s.reading_bytes
	plen := int(s.kana_state.pending_len)
	if rlen < 0 || rlen > len(s.reading_buf) || plen < 0 || plen > len(s.kana_state.pending) {
		return "", false
	}
	if rlen + plen == 0 || rlen + plen > len(buf) {
		return "", false
	}
	if rlen > 0 {
		copy(buf[:rlen], s.reading_buf[:rlen])
	}
	if plen > 0 {
		copy(buf[rlen:rlen + plen], s.kana_state.pending[:plen])
	}
	return string(buf[:rlen + plen]), true
}

@(private = "file")
publish_english_request :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	round: u8,
	gen: u32,
	reading: string,
	jp_surface: string,
	en_word: string,
	left: string,
	right: string,
	ctx_range: model.Context_Range,
	deadline: time.Tick,
) -> bool {
	if st == nil || st.model_worker == nil || entry == nil || !model_is_active(st) {
		return false
	}
	if len(reading) == 0 || len(jp_surface) == 0 || len(en_word) == 0 || jp_surface == en_word {
		return false
	}
	if time.tick_diff(time.tick_now(), deadline) <= 0 {
		return false
	}
	cands := [2]string{jp_surface, en_word}
	req := model.Request{
		left                   = left,
		right                  = right,
		reading                = reading,
		candidates             = cands[:],
		deadline               = deadline,
		allow_self_lm_skip     = false,
		self_lm_only           = true,
		context_range          = ctx_range,
		context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
	}
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = gen,
		round           = round,
		allow_generate  = false,
		live            = true,
		has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if !pok {
		return false
	}
	entry.active_ticket = ticket
	entry.active_round = round
	entry.rank_gen = gen
	entry.rank_deadline = deadline
	st.model_requests_published += 1
	return true
}

@(private = "file")
publish_english_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gen: u32,
	reading: string,
	jp_surface: string,
	en_word: string,
	left: string,
	right: string,
	ctx_range: model.Context_Range,
	deadline: time.Tick,
) -> bool {
	clear_entry_english_pending(entry)
	if entry.sess.kana_mode {
		entry.kana_english_attempt_gen = gen
	}
	return publish_english_request(
		st, entry, ENGLISH_ROUND, gen, reading, jp_surface, en_word, left, right, ctx_range, deadline,
	)
}

@(private = "package")
publish_english_base_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gen: u32,
	reading: string,
	jp_surface: string,
	en_word: string,
	ctx_range: model.Context_Range,
	deadline: time.Tick,
) -> bool {
	return publish_english_request(
		st, entry, ENGLISH_BASE_ROUND, gen, reading, jp_surface, en_word, "", "", ctx_range, deadline,
	)
}

package engine

import "core:math"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:dictfile"
import "konbu:model"

// Engine word prediction procedure (TASK points 3–4).
// Assembles up to MAX_PREDICT_CANDIDATES (24) candidates from:
//   1. words chosen before (own learning),
//   2. typed letters' own English words (from own learning only),
//   3. dictionary words whose reading strictly begins with the typed reading (bounded prefix index),
// scores them with dictionary cost, own learning, and optionally the resident language model
// in left + right context, optionally appends a high-certainty particle/ending when the model
// is certain, and gates display readiness via the Round 2 k >= 2 complete-kana gate and
// tune-calibrated 0.60 certainty threshold.

MAX_PREDICT_CANDIDATES     :: model.MAX_PREDICT_CANDIDATES // 24
PREDICT_LEARN_WORD_SLOTS   :: 6
PREDICT_LEARN_ENG_SLOTS    :: 4
PREDICT_ENDING_MAX_RUNES   :: 3
PREDICT_MIN_COMPLETE_KANA  :: 2 // Round 2 fixed gate: never show a prediction for 1 complete kana

Predict_Mode :: enum u8 {
	Dict_Only,         // dictionary cost alone
	Dict_And_Learning, // dictionary cost + own learning
	Model_In_Context,  // dictionary + own learning + resident model in left & right context
}

Predict_Source :: enum u8 {
	Dict,
	Learned_Word,
	Learned_English,
}

Predict_Request :: struct {
	reading_prefix: string, // complete hiragana reading typed so far (excludes pending romaji)
	pending_romaji: string, // optional pending romaji bytes constraining the next kana
	typed_letters:  string, // optional raw typed ASCII letters (for English from own learning only)
	left_context:   string,
	right_context:  string,
}

Predict_Params :: struct {
	mode:                Predict_Mode,
	max_candidates:      int,   // clamped to 1..MAX_PREDICT_CANDIDATES (24)
	min_complete_kana:   int,   // minimum complete kana required for display (default 2)
	dict_cost_weight:    f32,   // score penalty per 1000 dictionary cost units (positive)
	learn_weight:        f32,   // score bonus * ln(1 + learn_count)
	lm_left_weight:      f32,   // weight on log P_LM(cand | left)
	lm_right_weight:     f32,   // weight on log P_LM(right | left, cand)
	length_norm_alpha:   f32,   // candidate length normalization exponent (0 = raw sum)
	other_prior_score:   f32,   // virtual "none of these 24" score for calibrated certainty
	certainty_threshold: f32,   // fixed on tune half, confirmed on test half (0.60)
	allow_ending:        bool,  // attach particle/ending when model is certain and right is empty
	ending_min_prob:     f32,   // minimum per-token probability to attach hiragana particle/ending
	ending_max_tokens:   int,   // max continuation tokens checked for particle/ending
	context_range:       model.Context_Range,
	deadline_ms:         u16,
}

default_predict_params :: proc() -> Predict_Params {
	return Predict_Params{
		mode                = .Model_In_Context,
		max_candidates      = MAX_PREDICT_CANDIDATES,
		min_complete_kana   = PREDICT_MIN_COMPLETE_KANA,
		dict_cost_weight    = 0.2,
		learn_weight        = 1.0,
		lm_left_weight      = 1.0,
		lm_right_weight     = 1.0,
		length_norm_alpha   = 0.0,
		other_prior_score   = -12.0,
		certainty_threshold = 0.60,
		allow_ending        = true,
		ending_min_prob     = 0.85,
		ending_max_tokens   = 3,
		context_range       = model.default_context_range(),
		deadline_ms         = 120,
	}
}

Predict_Candidate :: struct {
	surface:        string, // owned (base_surface + suffix when certain ending attached)
	base_surface:   string, // owned base predicted word
	reading:        string, // owned full reading (or lowercased English key)
	suffix:         string, // owned attached particle/ending (empty if none)
	source:         Predict_Source,
	dict_cost:      u16,
	learn_count:    u32,
	cand_log_prob:  f32,
	right_log_prob: f32,
	score:          f32,
	certainty:      f32,
}

Predict_Result :: struct {
	candidates:     []Predict_Candidate, // sorted by score descending (owned)
	show_top1:      bool,                // true iff k >= min_complete_kana (or learned English >= 2) && top1_certainty >= threshold
	top1_certainty: f32,
	used_model:     bool,
	model_status:   model.Status,
	keys_scanned:   u32,
}

free_predict_result :: proc(res: ^Predict_Result, allocator := context.allocator) {
	if res == nil {
		return
	}
	for &c in res.candidates {
		if c.surface != "" do delete(c.surface, allocator)
		if c.base_surface != "" do delete(c.base_surface, allocator)
		if c.reading != "" do delete(c.reading, allocator)
		if c.suffix != "" do delete(c.suffix, allocator)
	}
	if res.candidates != nil {
		delete(res.candidates, allocator)
	}
	res^ = Predict_Result{}
}

// Self-contained pre-scoring candidate draft (zero heap pointers, safe to hold across async worker calls).
Predict_Draft :: struct {
	surface:        [dictfile.MAX_COMPACT_STR_BYTES]u8,
	surface_len:    int,
	reading:        [dictfile.MAX_COMPACT_STR_BYTES]u8,
	reading_len:    int,
	source:         Predict_Source,
	dict_cost:      u16,
	learn_count:    u32,
	cand_log_prob:  f32,
	right_log_prob: f32,
	token_count:    u16,
	score:          f32,
	certainty:      f32,
}

predict_draft_surface :: proc "contextless" (d: ^Predict_Draft) -> string {
	return string(d.surface[:d.surface_len])
}

predict_draft_reading :: proc "contextless" (d: ^Predict_Draft) -> string {
	return string(d.reading[:d.reading_len])
}

// Base non-LM score (dictionary cost + own learning) for a draft candidate.
predict_draft_base_score :: proc(d: ^Predict_Draft, params: Predict_Params) -> f32 {
	eff_cost := f32(d.dict_cost) if d.dict_cost < max(u16) else f32(7500.0)
	s := -params.dict_cost_weight * (eff_cost / 1000.0)
	if params.mode != .Dict_Only && d.learn_count > 0 {
		s += params.learn_weight * f32(math.ln(1.0 + f64(d.learn_count)))
	}
	return s
}

@(private = "file")
draft_find_surface :: proc(drafts: []Predict_Draft, count: int, surf: string) -> int {
	for i in 0 ..< count {
		if predict_draft_surface(&drafts[i]) == surf {
			return i
		}
	}
	return -1
}

@(private = "file")
draft_push :: proc(
	drafts: []Predict_Draft,
	count: ^int,
	limit: int,
	surf: string,
	reading: string,
	source: Predict_Source,
	dict_cost: u16,
	learn_count: u32,
) {
	if len(surf) == 0 || len(surf) > dictfile.MAX_COMPACT_STR_BYTES || len(reading) > dictfile.MAX_COMPACT_STR_BYTES {
		return
	}
	if existing := draft_find_surface(drafts, count^, surf); existing >= 0 {
		if dict_cost < drafts[existing].dict_cost {
			drafts[existing].dict_cost = dict_cost
		}
		if learn_count > drafts[existing].learn_count {
			drafts[existing].learn_count = learn_count
		}
		return
	}
	if count^ >= limit {
		return
	}
	d := &drafts[count^]
	d^ = Predict_Draft{
		surface_len = len(surf),
		reading_len = len(reading),
		source      = source,
		dict_cost   = dict_cost,
		learn_count = learn_count,
	}
	copy(d.surface[:len(surf)], transmute([]u8)surf)
	if len(reading) > 0 {
		copy(d.reading[:len(reading)], transmute([]u8)reading)
	}
	count^ += 1
}

@(private = "file")
lookup_dict_word_cost :: proc(v: dictfile.View, reading: string, surface: string) -> u16 {
	if !dict_loaded(v) || len(reading) == 0 || len(surface) == 0 {
		return max(u16)
	}
	enc_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	en, eok := dictfile.encode_key(reading, enc_buf[:])
	if !eok || en == 0 {
		return max(u16)
	}
	_, sp, found := dictfile.find_key_span(v, enc_buf[:en])
	if !found {
		return max(u16)
	}
	best := max(u16)
	vbuf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	tok_total := dictfile.token_count(v)
	lim := min(sp.count, u32(64))
	for off in u32(0) ..< lim {
		if sp.start + off >= tok_total do break
		tok, tok_ok := dictfile.token_at(v, sp.start + off)
		if !tok_ok do break
		vs, vok := dictfile.read_value(v, tok.value_idx, vbuf[:])
		if vok && vs == surface && tok.cost < best {
			best = tok.cost
		}
	}
	return best
}

// True iff `s` consists solely of hiragana (ぁ..ゖ) or prolonged sound mark (ー).
is_pure_hiragana_ending :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for r in s {
		if !((r >= 0x3041 && r <= 0x3096) || r == 0x30FC) {
			return false
		}
	}
	return true
}

@(private = "file")
compute_draft_score :: proc(d: ^Predict_Draft, params: Predict_Params, used_model: bool) -> f32 {
	s := predict_draft_base_score(d, params)
	if used_model {
		left_lp := d.cand_log_prob
		if params.length_norm_alpha > 0 && d.token_count > 1 {
			left_lp /= f32(math.pow(f64(d.token_count), f64(params.length_norm_alpha)))
		}
		s += params.lm_left_weight * left_lp + params.lm_right_weight * d.right_log_prob
	}
	return s
}

// Compute calibrated Bayesian posterior certainty for each candidate given combined scores
// and a general "other/unseen" prior score (when the model ran).
@(private = "file")
compute_certainties :: proc(drafts: []Predict_Draft, count: int, params: Predict_Params, used_model: bool) {
	if count <= 0 {
		return
	}
	max_s := drafts[0].score
	for i in 1 ..< count {
		if drafts[i].score > max_s {
			max_s = drafts[i].score
		}
	}
	has_other := used_model && !math.is_nan(params.other_prior_score) && !math.is_inf(params.other_prior_score, 0)
	if has_other && params.other_prior_score > max_s {
		max_s = params.other_prior_score
	}
	denom := f64(0)
	if has_other {
		denom += math.exp(f64(params.other_prior_score - max_s))
	}
	for i in 0 ..< count {
		denom += math.exp(f64(drafts[i].score - max_s))
	}
	if denom <= 0 || math.is_nan(denom) || math.is_inf(denom, 0) {
		for i in 0 ..< count {
			drafts[i].certainty = 0
		}
		return
	}
	for i in 0 ..< count {
		p := math.exp(f64(drafts[i].score - max_s)) / denom
		drafts[i].certainty = f32(clamp(p, 0.0, 1.0))
	}
}

// Check the Round 2 minimum-prefix gate:
// - Japanese predictions require at least `min_complete_kana` (default 2) complete kana
//   (identical in Kana mode and Romaji mode; unfinished pending romaji does not count).
// - Learned English predictions require at least `max(min_complete_kana, 2)` typed ASCII letters.
predict_meets_display_prefix_gate :: proc(
	top_source: Predict_Source,
	complete_kana: int,
	typed_letters_len: int,
	params: Predict_Params,
) -> bool {
	min_k := params.min_complete_kana if params.min_complete_kana > 0 else PREDICT_MIN_COMPLETE_KANA
	if top_source == .Learned_English {
		return typed_letters_len >= max(min_k, 2)
	}
	return complete_kana >= min_k
}

// Assemble up to `limit <= MAX_PREDICT_CANDIDATES` (24) deduplicated candidate drafts
// from own learning and the reading-prefix index without running the language model.
// Strictly bounded work per call; zero heap allocations.
predict_assemble_drafts :: proc(
	idx: ^Predict_Index,
	learn: ^Predict_Learning,
	req: Predict_Request,
	params: Predict_Params,
	out_drafts: []Predict_Draft,
) -> (draft_count: int, keys_scanned: u32, err: Error) {
	if len(req.reading_prefix) == 0 && len(req.typed_letters) == 0 {
		return 0, 0, .None
	}
	if len(req.reading_prefix) > 0 && !utf8.valid_string(req.reading_prefix) {
		return 0, 0, .Invalid_Utf8
	}

	limit := clamp(params.max_candidates if params.max_candidates > 0 else MAX_PREDICT_CANDIDATES, 1, min(MAX_PREDICT_CANDIDATES, len(out_drafts)))

	pending_mask: [PREDICT_KANA_ALPHABET + 1]bool
	has_pending := false
	if idx != nil && len(req.pending_romaji) > 0 {
		has_pending = pending_romaji_next_kana_mask(idx, req.pending_romaji, &pending_mask)
	}

	// 1. Own learning: Japanese words chosen before (only when mode != Dict_Only).
	if params.mode != .Dict_Only && learn != nil && len(req.reading_prefix) > 0 {
		lhits: [PREDICT_LEARN_WORD_SLOTS]Learned_Hit
		nl := predict_learning_query_reading(learn, req.reading_prefix, &pending_mask, has_pending, lhits[:])
		for i in 0 ..< nl {
			h := lhits[i]
			dcost := lookup_dict_word_cost(idx.dict, h.reading, h.surface) if idx != nil else max(u16)
			draft_push(out_drafts, &draft_count, limit, h.surface, h.reading, .Learned_Word, dcost, h.count)
		}
	}

	// 2. Own learning: typed letters' own English words (strictly from own learning only).
	if params.mode != .Dict_Only && learn != nil && len(req.typed_letters) > 0 {
		ehits: [PREDICT_LEARN_ENG_SLOTS]Learned_Hit
		ne := predict_learning_query_english(learn, req.typed_letters, ehits[:])
		for i in 0 ..< ne {
			h := ehits[i]
			draft_push(out_drafts, &draft_count, limit, h.surface, h.reading, .Learned_English, max(u16), h.count)
		}
	}

	// 3. Dictionary reading-prefix index (bounded work per key, filling up to `limit <= 24`).
	if idx != nil && len(req.reading_prefix) > 0 && draft_count < limit {
		dict_entries: [MAX_PREDICT_CANDIDATES + PREDICT_LEARN_WORD_SLOTS + PREDICT_LEARN_ENG_SLOTS]Predict_Index_Entry
		nd, scanned := predict_index_lookup(idx, req.reading_prefix, &pending_mask, has_pending, dict_entries[:])
		keys_scanned = scanned

		kbuf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		rbuf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		vbuf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		norm_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		for i in 0 ..< nd {
			if draft_count >= limit {
				break
			}
			ent := dict_entries[i]
			val_str, vok := dictfile.read_value(idx.dict, ent.value_idx, vbuf[:])
			if !vok || len(val_str) == 0 {
				continue
			}
			kb, kok := dictfile.read_key_bytes(idx.dict, ent.key_idx, kbuf[:])
			if !kok {
				continue
			}
			rn, rok := dictfile.decode_key_into(kb, rbuf[:])
			if !rok || rn == 0 {
				continue
			}
			rd_str := string(rbuf[:rn])
			// Keep half-width ASCII consistent with conversion policy.
			if contains_disallowed_fullwidth_ascii(rd_str, val_str) {
				if n_str, _, nok := normalize_ascii_width_into(val_str, norm_buf[:], rd_str); nok && len(n_str) > 0 {
					val_str = n_str
				}
			}
			lc: u32 = 0
			if params.mode != .Dict_Only && learn != nil {
				lc = predict_learning_word_count(learn, rd_str, val_str)
			}
			draft_push(out_drafts, &draft_count, limit, val_str, rd_str, .Dict, ent.cost, lc)
		}
	}

	return draft_count, keys_scanned, .None
}

// Score, deterministically sort (score desc, dict_cost asc, reading asc, surface asc),
// compute calibrated certainty, apply the k >= 2 prefix and 0.60 certainty display gates,
// and materialize an owned Predict_Result from pre-assembled drafts and optional LM scores.
predict_finalize_drafts :: proc(
	drafts: []Predict_Draft,
	complete_kana: int,
	typed_letters_len: int,
	params: Predict_Params,
	lm_scores: []model.LM_Score = nil,
	model_status: model.Status = .Invalid,
	keys_scanned: u32 = 0,
	top1_ending: string = "",
	ending_for_surface: string = "",
	allocator := context.allocator,
) -> (Predict_Result, Error) {
	draft_count := len(drafts)
	if draft_count == 0 {
		return Predict_Result{model_status = model_status, keys_scanned = keys_scanned}, .None
	}

	used_model := false
	if len(lm_scores) == draft_count && model_status == .Done {
		all_valid := true
		for i in 0 ..< draft_count {
			if math.is_nan(lm_scores[i].cand_log_prob) || math.is_inf(lm_scores[i].cand_log_prob, 0) || lm_scores[i].cand_log_prob > 0 ||
			   math.is_nan(lm_scores[i].right_log_prob) || math.is_inf(lm_scores[i].right_log_prob, 0) || lm_scores[i].right_log_prob > 0 {
				all_valid = false
				break
			}
		}
		if all_valid {
			used_model = true
			for i in 0 ..< draft_count {
				drafts[i].cand_log_prob = lm_scores[i].cand_log_prob
				drafts[i].right_log_prob = lm_scores[i].right_log_prob
				drafts[i].token_count = lm_scores[i].token_count
			}
		}
	}

	// Score all candidates, sort descending (deterministic tie-break: lower dict_cost,
	// then lexicographically earlier reading, then surface), and compute calibrated certainty.
	for i in 0 ..< draft_count {
		drafts[i].score = compute_draft_score(&drafts[i], params, used_model)
	}
	for i in 1 ..< draft_count {
		cur := drafts[i]
		cur_rd := predict_draft_reading(&cur)
		cur_sf := predict_draft_surface(&cur)
		j := i
		for j > 0 {
			prev := drafts[j - 1]
			better := false
			if cur.score != prev.score {
				better = cur.score > prev.score
			} else if cur.dict_cost != prev.dict_cost {
				better = cur.dict_cost < prev.dict_cost
			} else {
				prev_rd := predict_draft_reading(&prev)
				if cur_rd != prev_rd {
					better = cur_rd < prev_rd
				} else {
					better = cur_sf < predict_draft_surface(&prev)
				}
			}
			if !better {
				break
			}
			drafts[j] = prev
			j -= 1
		}
		drafts[j] = cur
	}
	compute_certainties(drafts, draft_count, params, used_model)

	top1_cert := drafts[0].certainty
	meets_k := predict_meets_display_prefix_gate(drafts[0].source, complete_kana, typed_letters_len, params)
	show_top1 := meets_k && top1_cert >= params.certainty_threshold

	apply_ending := ""
	if show_top1 && used_model && len(top1_ending) > 0 && drafts[0].source != .Learned_English &&
	   is_pure_hiragana_ending(top1_ending) &&
	   (len(ending_for_surface) == 0 || ending_for_surface == predict_draft_surface(&drafts[0])) {
		apply_ending = top1_ending
	}

	out_cands, cerr := make([]Predict_Candidate, draft_count, allocator)
	if cerr != .None {
		return Predict_Result{}, .Out_Of_Memory
	}
	res := Predict_Result{
		candidates     = out_cands,
		show_top1      = show_top1,
		top1_certainty = top1_cert,
		used_model     = used_model,
		model_status   = model_status,
		keys_scanned   = keys_scanned,
	}
	published := false
	defer if !published {
		free_predict_result(&res, allocator)
	}

	for i in 0 ..< draft_count {
		d := &drafts[i]
		base_s, berr := strings.clone(predict_draft_surface(d), allocator)
		if berr != .None { return Predict_Result{}, .Out_Of_Memory }
		res.candidates[i].base_surface = base_s

		rd_s, rerr := strings.clone(predict_draft_reading(d), allocator)
		if rerr != .None { return Predict_Result{}, .Out_Of_Memory }
		res.candidates[i].reading = rd_s

		if i == 0 && len(apply_ending) > 0 {
			suf_s, serr := strings.clone(apply_ending, allocator)
			if serr != .None { return Predict_Result{}, .Out_Of_Memory }
			res.candidates[i].suffix = suf_s

			full_s, ferr := strings.concatenate({base_s, suf_s}, allocator)
			if ferr != .None { return Predict_Result{}, .Out_Of_Memory }
			res.candidates[i].surface = full_s
		} else {
			full_s, ferr := strings.clone(base_s, allocator)
			if ferr != .None { return Predict_Result{}, .Out_Of_Memory }
			res.candidates[i].surface = full_s
		}

		res.candidates[i].source = d.source
		res.candidates[i].dict_cost = d.dict_cost
		res.candidates[i].learn_count = d.learn_count
		res.candidates[i].cand_log_prob = d.cand_log_prob
		res.candidates[i].right_log_prob = d.right_log_prob
		res.candidates[i].score = d.score
		res.candidates[i].certainty = d.certainty
	}

	published = true
	return res, .None
}

// Predict completions for the currently typed word from dictionary prefix index, own learning,
// and optionally the resident language model in left + right context.
// At most 24 candidates are sent to the model. Caller frees the returned result via `free_predict_result`.
predict_words :: proc(
	idx: ^Predict_Index,
	learn: ^Predict_Learning,
	adp: model.Adapter,
	handle: model.Handle,
	req: Predict_Request,
	params: Predict_Params,
	cancel: ^u32 = nil,
	allocator := context.allocator,
) -> (Predict_Result, Error) {
	drafts: [MAX_PREDICT_CANDIDATES]Predict_Draft
	draft_count, keys_scanned, aerr := predict_assemble_drafts(idx, learn, req, params, drafts[:])
	if aerr != .None || draft_count == 0 {
		return Predict_Result{keys_scanned = keys_scanned}, aerr
	}

	// Optional resident model Self-LM scoring in left & right context (at most 24 candidates).
	lm_out: [MAX_PREDICT_CANDIDATES]model.LM_Score
	lm_slice: []model.LM_Score = nil
	model_status := model.Status.Invalid
	if params.mode == .Model_In_Context && adp.score_lm != nil && handle != nil {
		cand_strs: [MAX_PREDICT_CANDIDATES]string
		for i in 0 ..< draft_count {
			cand_strs[i] = predict_draft_surface(&drafts[i])
		}
		dl := time.Tick{}
		if params.deadline_ms > 0 {
			dl = time.tick_add(time.tick_now(), time.Duration(params.deadline_ms) * time.Millisecond)
		}
		lm_req := model.LM_Request{
			left                   = req.left_context,
			right                  = req.right_context,
			candidates             = cand_strs[:draft_count],
			deadline               = dl,
			context_range          = params.context_range,
			context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
		}
		model_status = adp.score_lm(handle, lm_req, cancel, lm_out[:draft_count])
		if model_status == .Done {
			lm_slice = lm_out[:draft_count]
		}
	}

	complete_kana := utf8.rune_count_in_string(req.reading_prefix)
	// First pass finalize without ending to determine top-1 and show_top1 cleanly.
	res, ferr := predict_finalize_drafts(
		drafts[:draft_count],
		complete_kana,
		len(req.typed_letters),
		params,
		lm_slice,
		model_status,
		keys_scanned,
		allocator = allocator,
	)
	if ferr != .None {
		return Predict_Result{}, ferr
	}

	// Optional particle / ending attachment when the model is certain (and no right context follows).
	if params.allow_ending && res.show_top1 && res.used_model && len(req.right_context) == 0 &&
	   len(res.candidates) > 0 && res.candidates[0].source != .Learned_English &&
	   adp.continue_lm != nil && handle != nil {
		ext_left_buf: [1024]u8
		l_tail := req.left_context
		if len(l_tail) > 700 {
			cut := len(l_tail) - 700
			for cut < len(l_tail) && (l_tail[cut] & 0xC0) == 0x80 {
				cut += 1
			}
			l_tail = l_tail[cut:]
		}
		top_surf := res.candidates[0].base_surface
		if len(l_tail) + len(top_surf) <= len(ext_left_buf) {
			copy(ext_left_buf[:len(l_tail)], transmute([]u8)l_tail)
			copy(ext_left_buf[len(l_tail) : len(l_tail) + len(top_surf)], transmute([]u8)top_surf)
			ext_left := string(ext_left_buf[:len(l_tail) + len(top_surf)])

			max_t := clamp(params.ending_max_tokens if params.ending_max_tokens > 0 else 2, 1, 4)
			dl := time.Tick{}
			if params.deadline_ms > 0 {
				dl = time.tick_add(time.tick_now(), time.Duration(params.deadline_ms) * time.Millisecond)
			}
			cres: model.Continue_Result
			cst := adp.continue_lm(handle, model.Continue_Request{
				left          = ext_left,
				max_tokens    = max_t,
				stop_at_punct = true,
				deadline      = dl,
				context_range = params.context_range,
			}, cancel, &cres, allocator)
			defer model.free_continue_result(&cres, allocator)

			if cst == .Done && cres.token_count > 0 {
				ending_buf: [32]u8
				ending_len := 0
				min_lp := f32(math.ln(f64(clamp(params.ending_min_prob, 0.01, 0.999))))
				runes_added := 0
				for ti in 0 ..< cres.token_count {
					tk := cres.tokens[ti]
					if tk.log_prob < min_lp || tk.len == 0 {
						break
					}
					piece := string(tk.piece[:tk.len])
					if !is_pure_hiragana_ending(piece) {
						break
					}
					rc := utf8.rune_count_in_string(piece)
					if runes_added + rc > PREDICT_ENDING_MAX_RUNES || ending_len + len(piece) > len(ending_buf) {
						break
					}
					copy(ending_buf[ending_len : ending_len + len(piece)], transmute([]u8)piece)
					ending_len += len(piece)
					runes_added += rc
				}
				if ending_len > 0 {
					suf_s, serr := strings.clone(string(ending_buf[:ending_len]), allocator)
					if serr == .None {
						full_s, fcat := strings.concatenate({res.candidates[0].base_surface, suf_s}, allocator)
						if fcat == .None {
							delete(res.candidates[0].surface, allocator)
							res.candidates[0].surface = full_s
							res.candidates[0].suffix = suf_s
						} else {
							delete(suf_s, allocator)
						}
					}
				}
			}
		}
	}

	return res, .None
}

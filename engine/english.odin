package engine

import "core:math"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:dictfile"
import "konbu:model"

MAX_TYPED_KEYS :: 256

Typed_Key :: struct {
	latin:        u8,   // ASCII letter 'a'..'z' or 'A'..'Z', or 0 if non-letter/voiced/unknown
	jis_kana:     bool, // true iff produced by a physical JIS kana key
	pending:      u8,   // kana_state.pending_len after this key
	prev_reading: u8,   // comp.reading before this key (shifted after prefix trim)
	reading:      u8,   // comp.reading after this key (<= compose.MAX_READING)
}

// Per-composition keystroke log tracking exact typed Latin letters for every reading span
// without heap allocations (survives Backspace, Escape, resize, cap-trim, and undo).
Typed_Keys :: struct {
	entries:        [MAX_TYPED_KEYS]Typed_Key,
	count:          int,
	overflowed:     bool,
	prefix_trimmed: bool,
}

// Only the current, uninterrupted Latin word can be previewed. Keep the
// engine's Japanese reading, segmentation and pending romaji intact.
English_Word :: struct {
	letters:         [int(compose.MAX_READING)]u8,
	reading:         [int(compose.MAX_READING)]u16,
	pending:         [int(compose.MAX_READING)]u8,
	count:           int,
	matched:         bool, // spelling rule says this word can be English
	ambiguous:       bool, // matched && plausible Japanese reading (complete kana + dictionary word)
	kana_decide:     bool, // Kana mode with active model: whole composition is >= 2 Latin letter keys
	visible:         bool, // currently shown as English instead of Japanese
	restore_visible: bool, // restore visible=true if Choose is cancelled with Escape
	suppress_auto:   bool, // suppress auto-switch right after Undo until next key edit
}

// Principled Self-LM margins for choosing English over Japanese:
// - With lexical right context (Romaji ambiguous): bidirectional causal Bayes Self-LM; margin 0 (d > 0).
// - With left context only (Romaji ambiguous): compare how much left context shifts English vs. Japanese
//   relative to empty context: d - b > 0.5 (1.0 nat raw LM lift at self_lm_weight = 0.5).
// - Kana mode letters-only auto-decision (any or no context): raw d > 0.5 without subtracting empty-context b.
ENGLISH_WITH_RIGHT_MARGIN  :: f32(0.0)
ENGLISH_LEFT_ONLY_MARGIN   :: f32(0.5)
ENGLISH_KANA_MARGIN        :: ENGLISH_LEFT_ONLY_MARGIN
KANA_JAPANESE_CERTAIN_PROB :: f64(0.95)
KANA_SELF_LM_WEIGHT        :: f64(0.5)

// Self-LM difference threshold below which Japanese is considered nearly certain against
// typed letters in Kana mode's candidate list: P(jp | {jp, en}) >= 0.95 iff
// d = 0.5 * ln(P(en) / P(jp)) <= -0.5 * ln(0.95 / (1 - 0.95)) = -0.5 * ln(19) (~ -1.4722).
kana_list_letters_threshold :: proc() -> f32 {
	return f32(-KANA_SELF_LM_WEIGHT * math.ln(KANA_JAPANESE_CERTAIN_PROB / (1.0 - KANA_JAPANESE_CERTAIN_PROB)))
}

@(private = "file")
is_ascii_letter :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

// Borrowed view of the typed ASCII letters tracked for English preview, preserving case.
english_word :: proc(s: ^Session) -> string {
	if s == nil || s.english.count <= 0 || s.english.count > len(s.english.letters) {
		return ""
	}
	return string(s.english.letters[:s.english.count])
}

// True iff `s` is a letters-only Kana-mode composition eligible for the Kana candidate-list
// ordering decision (valid in Edit, Convert, and Choose; respects model_off, secure, constraints,
// and post-undo suppress_auto).
kana_list_english_candidate :: proc(s: ^Session, buf: []u8) -> (word: string, ok: bool) {
	if s == nil || !s.kana_mode || s.model_off || s.comp.secure || s.english.suppress_auto {
		return "", false
	}
	if s.comp.mode == .Empty || s.comp.pending_insert > 0 || s.kana_state.pending_len > 0 ||
	   len(s.constraints) > 0 || s.comp.reading < 2 || s.typed.prefix_trimmed {
		return "", false
	}
	w, is_kana, wok := typed_keys_span(s, 0, s.comp.reading, buf)
	if !wok || !is_kana || len(w) < 2 {
		return "", false
	}
	return w, true
}

// Record the Kana-mode Self-LM candidate-list decision for generation `gen`.
session_set_kana_list_decision :: proc(s: ^Session, gen: u32, lead: bool) {
	if s == nil || gen == 0 || gen != s.comp.gen || !s.kana_mode || s.model_off || s.comp.secure {
		return
	}
	s.kana_list_decided = true
	s.kana_list_lead = lead
	s.kana_list_gen = gen
}

@(private = "package")
session_clear_kana_list_decision :: proc(s: ^Session) {
	if s == nil {
		return
	}
	s.kana_list_decided = false
	s.kana_list_lead = false
	s.kana_list_gen = 0
	s.kana_list_reordered = false
}

// Mark the currently open Choose list as touched by the user (e.g. wheel scroll) so a late
// Kana-mode letters-first result never reorders the list underneath the user.
session_mark_choose_touched :: proc(s: ^Session) {
	if s != nil && s.comp.mode == .Choose {
		s.choose_touched = true
	}
}

@(private = "package")
kana_letters_should_lead :: proc(s: ^Session) -> bool {
	if s == nil || !s.kana_mode || s.model_off || s.comp.secure || s.english.suppress_auto || len(s.constraints) > 0 {
		return false
	}
	return s.kana_list_decided && s.kana_list_lead && s.kana_list_gen == s.comp.gen
}

// True iff `s` is eligible for Kana-mode Self-LM kana-vs-letters decision (Point 7).
// Does not use `english_lookup` / `likely_english`.
kana_english_candidate :: proc(s: ^Session) -> (word: string, ok: bool) {
	if s == nil || !s.english.kana_decide || s.english.visible || s.english.suppress_auto {
		return "", false
	}
	if s.model_off || !s.comp.live || s.comp.secure || s.comp.escaped ||
	   s.comp.mode != .Edit || s.comp.pending_insert > 0 || s.kana_state.pending_len > 0 ||
	   len(s.constraints) > 0 || s.comp.reading < 2 {
		return "", false
	}
	w := english_word(s)
	if len(w) < 2 {
		return "", false
	}
	return w, true
}

// True iff `rd` is non-empty and every rune is Japanese kana (hiragana, katakana, or prolonged mark).
@(private = "package")
is_complete_kana :: proc(rd: string) -> bool {
	if len(rd) == 0 {
		return false
	}
	pos := 0
	for pos < len(rd) {
		r, w := utf8.decode_rune_in_string(rd[pos:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		is_kana := (r >= 0x3041 && r <= 0x3096) || (r >= 0x30A1 && r <= 0x30FA) || r == 0x30FC
		if !is_kana {
			return false
		}
		pos += w
	}
	return true
}

// True iff at least one usable dictionary word covers the complete reading `rd`.
@(private = "package")
dict_has_word :: proc(e: ^Engine, rd: string) -> bool {
	if e == nil || len(rd) == 0 {
		return false
	}
	v := e.dict
	if dictfile.token_count(v) == 0 {
		return false
	}
	enc_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	enc_len, enc_ok := dictfile.encode_key(rd, enc_buf[:])
	if !enc_ok || enc_len == 0 {
		return false
	}
	_, sp, found := dictfile.find_key_span(v, enc_buf[:enc_len])
	tok_total := dictfile.token_count(v)
	if !found || sp.count == 0 || sp.start > tok_total || sp.count > tok_total - sp.start {
		return false
	}
	val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	for ti := sp.start; ti < sp.start + sp.count; ti += 1 {
		tok, tok_ok := dictfile.token_at(v, ti)
		if !tok_ok {
			if ti >= tok_total do break
			continue
		}
		if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
			continue
		}
		if int(tok.lid) < len(v.pos_classes) {
			pos_cls := v.pos_classes[tok.lid]
			if (pos_cls & (e.suggest_only_mask | e.isolated_word_mask)) != 0 {
				continue
			}
		}
		val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
		if val_ok && len(val_str) > 0 {
			return true
		}
	}
	return false
}

// True iff the current session reading is complete kana covered by at least one dictionary word.
is_plausible_japanese :: proc(s: ^Session) -> bool {
	if s == nil || s.eng == nil || s.kana_state.pending_len > 0 || s.comp.reading == 0 {
		return false
	}
	rd := active_reading(s)
	return is_complete_kana(rd) && dict_has_word(s.eng, rd)
}

// True iff the sanitized left context within `cr` contains at least one non-whitespace rune.
english_has_left_context :: proc(left: string, cr: model.Context_Range = {}) -> bool {
	if len(left) == 0 {
		return false
	}
	buf: [model.LINE_MAX_CONTEXT_RUNES]rune
	n := model.sanitize_left(left, buf[:], cr)
	for r in buf[:n] {
		if !unicode.is_space(r) {
			return true
		}
	}
	return false
}

// True iff either sanitized left context or lexical right context is available.
english_has_context :: proc(left, right: string, cr: model.Context_Range = {}) -> (has_left: bool, has_right: bool) {
	return english_has_left_context(left, cr), model.has_lexical_right_context(right, cr)
}

// Compute the Self-LM difference English minus Japanese (`log_prob - kkc_log_prob`).
// Never uses `kkc_log_prob`, which always favors Japanese.
english_self_lm_diff :: proc(jp_score: model.Score, en_score: model.Score) -> (diff: f32, ok: bool) {
	if !jp_score.has_kkc_log_prob || !en_score.has_kkc_log_prob {
		return 0, false
	}
	jp_lm := jp_score.log_prob - jp_score.kkc_log_prob
	en_lm := en_score.log_prob - en_score.kkc_log_prob
	if math.is_nan(jp_lm) || math.is_inf(jp_lm, 0) || math.is_nan(en_lm) || math.is_inf(en_lm, 0) {
		return 0, false
	}
	d := en_lm - jp_lm
	if math.is_nan(d) || math.is_inf(d, 0) {
		return 0, false
	}
	return d, true
}

// Decide whether an ambiguous English spelling should replace its Japanese reading using only
// the Self-LM part (`log_prob - kkc_log_prob`). Never uses `kkc_log_prob`, which always prefers
// Japanese.
// - With lexical right context: choose English when `d > 0.0`.
// - With left context only: choose English when `d - base_diff > 0.5`, where `base_diff` is the
//   empty-context Self-LM difference for the same two texts (`has_base == true`). If `base_diff`
//   is unavailable, stays Japanese.
should_prefer_english :: proc(
	jp_score: model.Score,
	en_score: model.Score,
	left: string,
	right: string,
	cr: model.Context_Range = {},
	has_base: bool = false,
	base_diff: f32 = 0,
) -> bool {
	has_left, has_right := english_has_context(left, right, cr)
	if !has_left && !has_right {
		return false
	}
	d, ok := english_self_lm_diff(jp_score, en_score)
	if !ok {
		return false
	}
	if has_right {
		return d > ENGLISH_WITH_RIGHT_MARGIN
	}
	if !has_base || math.is_nan(base_diff) || math.is_inf(base_diff, 0) {
		return false
	}
	return d - base_diff > ENGLISH_LEFT_ONLY_MARGIN
}

// Decide in Kana mode whether typed Latin letters should replace the Japanese conversion
// using raw Self-LM difference `d = self_lm(letters) - self_lm(japanese) > 0.5` in the
// present context (including with no context at all), without subtracting an empty-context baseline.
should_prefer_kana_letters :: proc(jp_score: model.Score, en_score: model.Score) -> bool {
	d, ok := english_self_lm_diff(jp_score, en_score)
	if !ok {
		return false
	}
	return d > ENGLISH_KANA_MARGIN
}

// Decide in Kana mode whether typed Latin letters should lead the candidate list (index 0)
// rather than taking second place (index 1). Japanese leads only when it is nearly certain
// (P >= 0.95 against the letters: d <= -0.5 * ln(19)); otherwise the letters lead.
should_lead_kana_letters_list :: proc(jp_score: model.Score, en_score: model.Score) -> bool {
	d, ok := english_self_lm_diff(jp_score, en_score)
	if !ok {
		return false
	}
	return d > kana_list_letters_threshold()
}

// ---- Exact per-composition typed-key tracking -----------------------------------------

@(private = "package")
typed_keys_record_char :: proc(
	s: ^Session,
	key: Key,
	fresh: bool,
	pre_reading: u16,
	pre_pending: u8,
	pre_gen: u32,
	pre_pending_insert: u16,
	out: ^Step_Output,
) {
	if s == nil {
		return
	}
	if out.pass || s.comp.secure {
		if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
			s.typed = {}
		}
		return
	}
	if pre_pending_insert > 0 {
		if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
			s.typed = {}
		} else if s.comp.reading != pre_reading || s.kana_state.pending_len != pre_pending {
			if fresh || out.started_new_composition {
				s.typed = {}
			}
			if !s.typed.overflowed {
				if s.typed.count < MAX_TYPED_KEYS {
					prev_r := u8(0) if (fresh || out.started_new_composition) else u8(pre_reading)
					s.typed.entries[s.typed.count] = Typed_Key{
						latin        = 0,
						jis_kana     = key.jis_kana,
						pending      = s.kana_state.pending_len,
						prev_reading = prev_r,
						reading      = u8(s.comp.reading),
					}
					s.typed.count += 1
				} else {
					s.typed.overflowed = true
				}
			}
		}
		return
	}
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		s.typed = {}
		return
	}
	if fresh || out.started_new_composition {
		s.typed = {}
	}
	// In-place JIS voicing (`゛`/`゜`): the last kana was modified by a voicing key and is
	// no longer a pure Latin letter key.
	if key.jis_kana && (key.r == rune(kana.KANA_DAKUTEN) || key.r == rune(kana.KANA_HANDAKUTEN)) &&
	   s.comp.reading == pre_reading && s.kana_state.pending_len == 0 && pre_pending == 0 &&
	   s.comp.gen != pre_gen {
		if !s.typed.overflowed && s.typed.count > 0 {
			last := &s.typed.entries[s.typed.count - 1]
			if last.reading == u8(s.comp.reading) && last.pending == 0 {
				last.latin = 0
				last.jis_kana = true
			}
		}
		return
	}
	// Ignore no-op char events (e.g. cap refusal).
	if s.comp.reading == pre_reading && s.kana_state.pending_len == pre_pending &&
	   !fresh && !out.started_new_composition && !out.prefix_committed {
		return
	}
	// If an automatic prefix trim cut past `pre_reading` into runes emitted by this key,
	// `typed_keys_on_prefix_trim` already wrote the unknown span covering [0, s.comp.reading).
	if !fresh && !out.started_new_composition && s.step_trim_cut > pre_reading {
		return
	}
	if s.typed.overflowed {
		return
	}
	if s.typed.count >= MAX_TYPED_KEYS {
		s.typed.overflowed = true
		return
	}
	entry_prev_reading: u8
	if fresh || out.started_new_composition {
		entry_prev_reading = 0
	} else if s.step_trim_cut > 0 {
		entry_prev_reading = u8(pre_reading - s.step_trim_cut)
	} else {
		entry_prev_reading = u8(pre_reading)
	}
	c := key.latin if is_ascii_letter(key.latin) else u8(0)
	s.typed.entries[s.typed.count] = Typed_Key{
		latin        = c,
		jis_kana     = key.jis_kana,
		pending      = s.kana_state.pending_len,
		prev_reading = entry_prev_reading,
		reading      = u8(s.comp.reading),
	}
	s.typed.count += 1
}

@(private = "package")
typed_keys_on_backspace :: proc(s: ^Session) {
	if s == nil {
		return
	}
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		s.typed = {}
		return
	}
	if s.typed.overflowed {
		return
	}
	want_r := u8(s.comp.reading)
	want_p := s.kana_state.pending_len
	for s.typed.count > 0 {
		s.typed.count -= 1
		s.typed.entries[s.typed.count] = {}
		if s.typed.count == 0 {
			break
		}
		top := s.typed.entries[s.typed.count - 1]
		if top.reading == want_r && top.pending == want_p {
			return
		}
		if top.reading < want_r && want_p == 0 && top.pending == 0 {
			break
		}
	}
	// Backspace cut inside a multi-rune or flushed sequence: mark [prev_reading, want_r) unknown.
	if want_r > 0 || want_p > 0 {
		if s.typed.count < MAX_TYPED_KEYS {
			prev_r := s.typed.entries[s.typed.count - 1].reading if s.typed.count > 0 else u8(0)
			s.typed.entries[s.typed.count] = Typed_Key{
				latin        = 0,
				jis_kana     = s.kana_mode,
				pending      = want_p,
				prev_reading = prev_r,
				reading      = want_r,
			}
			s.typed.count += 1
		} else {
			s.typed.overflowed = true
		}
	}
}

@(private = "package")
typed_keys_drop_pending :: proc(s: ^Session) {
	if s == nil || s.typed.overflowed {
		return
	}
	want_r := u8(s.comp.reading)
	for s.typed.count > 0 {
		top := s.typed.entries[s.typed.count - 1]
		if top.reading == want_r && top.pending == 0 {
			return
		}
		if top.reading < want_r && top.pending == 0 {
			break
		}
		s.typed.count -= 1
		s.typed.entries[s.typed.count] = {}
	}
	if want_r > 0 && (s.typed.count == 0 || s.typed.entries[s.typed.count - 1].reading != want_r) {
		if s.typed.count < MAX_TYPED_KEYS {
			prev_r := s.typed.entries[s.typed.count - 1].reading if s.typed.count > 0 else u8(0)
			s.typed.entries[s.typed.count] = Typed_Key{
				latin        = 0,
				jis_kana     = s.kana_mode,
				pending      = 0,
				prev_reading = prev_r,
				reading      = want_r,
			}
			s.typed.count += 1
		} else {
			s.typed.overflowed = true
		}
	}
}

@(private = "package")
typed_keys_on_flush :: proc(s: ^Session) {
	if s == nil || s.typed.overflowed || s.typed.count == 0 {
		return
	}
	last := &s.typed.entries[s.typed.count - 1]
	last.reading = u8(s.comp.reading)
	last.pending = s.kana_state.pending_len
}

@(private = "package")
typed_keys_on_prefix_trim :: proc(s: ^Session, cut_n: u16) {
	if s == nil || cut_n == 0 {
		return
	}
	if s.comp.reading == 0 {
		s.typed = {}
		return
	}
	s.typed.prefix_trimmed = true
	if s.typed.overflowed || s.typed.count == 0 {
		return
	}
	cut_u8 := u8(cut_n)
	cut_idx := -1
	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.reading == cut_u8 && e.pending == 0 {
			cut_idx = i + 1
			break
		}
	}
	if cut_idx >= 0 {
		new_count := s.typed.count - cut_idx
		for i in 0 ..< new_count {
			e := s.typed.entries[cut_idx + i]
			e.prev_reading = e.prev_reading - cut_u8 if e.prev_reading >= cut_u8 else 0
			e.reading = e.reading - cut_u8 if e.reading >= cut_u8 else 0
			s.typed.entries[i] = e
		}
		for i in new_count ..< s.typed.count {
			s.typed.entries[i] = {}
		}
		s.typed.count = new_count
		return
	}
	// Prefix cut straddled a multi-rune / carried romaji sequence: mark the straddled head unknown,
	// preserving exact keys for every later boundary.
	next_idx := -1
	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.reading > cut_u8 && e.pending == 0 {
			next_idx = i
			break
		}
	}
	if next_idx >= 0 {
		head_r := s.typed.entries[next_idx].reading - cut_u8
		tail_start := next_idx + 1
		tail_len := s.typed.count - tail_start
		tmp: [MAX_TYPED_KEYS]Typed_Key
		tmp[0] = Typed_Key{latin = 0, jis_kana = s.kana_mode, pending = 0, prev_reading = 0, reading = head_r}
		for i in 0 ..< tail_len {
			e := s.typed.entries[tail_start + i]
			e.prev_reading = e.prev_reading - cut_u8 if e.prev_reading >= cut_u8 else 0
			e.reading = e.reading - cut_u8 if e.reading >= cut_u8 else 0
			tmp[1 + i] = e
		}
		s.typed.entries = tmp
		s.typed.count = 1 + tail_len
		return
	}
	s.typed.entries = {}
	s.typed.entries[0] = Typed_Key{
		latin        = 0,
		jis_kana     = s.kana_mode,
		pending      = s.kana_state.pending_len,
		prev_reading = 0,
		reading      = u8(s.comp.reading),
	}
	s.typed.count = 1
}

// Extract the exact Latin letters typed for reading span `[start, end)` when every key in the
// span was an ASCII Latin letter key and both span endpoints align to exact `pending == 0`
// boundaries with continuous reading coverage from `start` to `end` (minimum 2 letters).
// Returns `ok = false` whenever the keys are not known exactly.
@(private = "package")
typed_keys_span :: proc(s: ^Session, start: u16, end: u16, buf: []u8) -> (word: string, is_kana: bool, ok: bool) {
	if s == nil || s.typed.overflowed || s.typed.count == 0 || start >= end || end > s.comp.reading {
		return "", false, false
	}
	k0 := 0
	if start > 0 {
		found_start := false
		for i in 0 ..< s.typed.count {
			e := s.typed.entries[i]
			if e.reading == u8(start) && e.pending == 0 {
				k0 = i + 1
				found_start = true
				break
			}
		}
		if !found_start {
			return "", false, false
		}
	}
	k1 := -1
	for i in k0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.reading == u8(end) && e.pending == 0 {
			k1 = i + 1
			break
		}
	}
	if k1 < 0 {
		return "", false, false
	}
	n := k1 - k0
	if n < 2 || n > len(buf) {
		return "", false, false
	}
	all_jis := true
	any_jis := false
	cur_r := u8(start)
	for idx in 0 ..< n {
		e := s.typed.entries[k0 + idx]
		if !is_ascii_letter(e.latin) {
			return "", false, false
		}
		if e.prev_reading != cur_r || e.reading < cur_r {
			return "", false, false
		}
		if e.jis_kana {
			any_jis = true
			if e.pending != 0 || e.reading != cur_r + 1 {
				return "", false, false
			}
		} else {
			all_jis = false
		}
		cur_r = e.reading
		buf[idx] = e.latin
	}
	if cur_r != u8(end) || (any_jis && !all_jis) {
		return "", false, false
	}
	return string(buf[:n]), all_jis, true
}

// Extract the whole live composition's typed Latin letters (including trailing pending romaji)
// when every key since composition start was an ASCII Latin letter key with continuous reading
// coverage from 0 to `s.comp.reading`.
@(private = "package")
typed_keys_whole_live :: proc(s: ^Session, buf: []u8) -> (word: string, is_kana: bool, ok: bool) {
	if s == nil || s.typed.overflowed || s.typed.prefix_trimmed || s.typed.count <= 0 || s.typed.count > len(buf) {
		return "", false, false
	}
	last := s.typed.entries[s.typed.count - 1]
	if last.reading != u8(s.comp.reading) || last.pending != s.kana_state.pending_len {
		return "", false, false
	}
	all_jis := true
	any_jis := false
	cur_r: u8 = 0
	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		if !is_ascii_letter(e.latin) {
			return "", false, false
		}
		if e.prev_reading != cur_r || e.reading < cur_r {
			return "", false, false
		}
		if e.jis_kana {
			any_jis = true
			if e.pending != 0 || e.reading != cur_r + 1 {
				return "", false, false
			}
		} else {
			all_jis = false
		}
		cur_r = e.reading
		buf[i] = e.latin
	}
	if cur_r != u8(s.comp.reading) || (any_jis && !all_jis) {
		return "", false, false
	}
	if all_jis && (s.kana_state.pending_len != 0 || s.typed.count != int(s.comp.reading)) {
		return "", false, false
	}
	return string(buf[:s.typed.count]), all_jis, true
}

@(private = "package")
english_after_edit :: proc(s: ^Session, key: Key, fresh: bool, out: ^Step_Output) {
	_ = key
	_ = fresh
	w := &s.english
	w.restore_visible = false
	w.suppress_auto = false
	if !s.comp.live || s.comp.secure || s.comp.escaped ||
	   (s.comp.mode != .Edit && s.comp.mode != .Empty) || out.pass || s.comp.pending_insert > 0 ||
	   len(out.marked) == 0 || out.prefix_committed || len(s.constraints) > 0 {
		w^ = {}
		return
	}
	buf: [int(compose.MAX_READING)]u8
	word, is_kana, ok := typed_keys_whole_live(s, buf[:])
	if !ok || len(word) == 0 {
		w^ = {}
		return
	}
	w^ = {}
	copy(w.letters[:len(word)], transmute([]u8)word)
	for i in 0 ..< len(word) {
		w.reading[i] = u16(s.typed.entries[i].reading)
		w.pending[i] = s.typed.entries[i].pending
	}
	w.count = len(word)

	if is_kana && !s.model_off {
		// Point 7: in Kana mode with a model active, the model judges (Japanese, letters)
		// for any 2+ letter composition without `likely_english` or any word list.
		// Immediate English preview is replaced; Japanese is shown until the model decides.
		w.kana_decide = w.count >= 2 && s.kana_state.pending_len == 0 && s.comp.reading >= 2
		w.visible = false
		return
	}

	// Romaji mode (unchanged before Space) or Kana mode without a model (present rule stays).
	if s.english_lookup == nil || w.count > 48 {
		w^ = {}
		return
	}
	w.matched = w.count >= 3 && s.english_lookup(word)
	w.ambiguous = w.matched && is_plausible_japanese(s)
	w.visible = w.matched && !w.ambiguous
	if w.visible do out.marked = string(w.letters[:w.count])
}

// Replace the whole composition with one fixed segment carrying `cand`'s surface (used when
// choosing a `whole_comp == true` candidate from the first segment's list).
@(private = "package")
apply_whole_comp_choice :: proc(s: ^Session, cand: Seg_Candidate) -> Error {
	if s == nil || s.comp.reading == 0 {
		return .None
	}
	rd := active_reading(s)
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if rerr := reserve(&s.out_marked.buf, len(cand.surface) + pend_n); rerr != .None {
		return .Out_Of_Memory
	}
	rd_clone, rerr := strings.clone(rd, s.allocator)
	if rerr != .None do return .Out_Of_Memory
	surf_clone, serr := strings.clone(cand.surface, s.allocator)
	if serr != .None {
		delete(rd_clone, s.allocator)
		return .Out_Of_Memory
	}
	if uerr := upsert_constraint(s, 0, s.comp.reading, cand.surface, cand.first_lid, cand.last_rid, cand.has_proper_noun); uerr != .None {
		delete(rd_clone, s.allocator)
		delete(surf_clone, s.allocator)
		return .Out_Of_Memory
	}
	next_disp, derr := make([dynamic]Session_Segment, 0, 1, s.allocator)
	if derr != .None {
		delete(rd_clone, s.allocator)
		delete(surf_clone, s.allocator)
		return .Out_Of_Memory
	}
	if _, aerr := append(&next_disp, Session_Segment{
		start           = 0,
		end             = s.comp.reading,
		reading         = rd_clone,
		surface         = surf_clone,
		first_lid       = cand.first_lid,
		last_rid        = cand.last_rid,
		has_proper_noun = cand.has_proper_noun,
		fixed           = true,
	}); aerr != .None {
		delete(rd_clone, s.allocator)
		delete(surf_clone, s.allocator)
		delete(next_disp)
		return .Out_Of_Memory
	}
	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	s.display_segs = next_disp
	clear_session_segs(&s.settled_segs, s.allocator)
	s.settled_end = 0
	s.focused_seg = 0
	s.whole_comp_preview = false
	return .None
}

// Insert or promote one typed-letter candidate into `s.seg_cands` without creating duplicates.
@(private = "file")
place_typed_candidate :: proc(
	s: ^Session,
	word: string,
	target_idx: int,
	slot: Typed_Slot,
	whole_comp: bool,
) -> Error {
	if s == nil || len(word) == 0 {
		return .None
	}
	// Deduplicate against existing candidates of the same replacement scope.
	for c, i in s.seg_cands {
		if c.surface == word && c.whole_comp == whole_comp {
			if slot == .First_Whole || slot == .First_Seg {
				item := s.seg_cands[i]
				item.typed_slot = slot
				if i > 0 {
					for j := i; j > 0; j -= 1 {
						s.seg_cands[j] = s.seg_cands[j - 1]
					}
					s.seg_cands[0] = item
				} else {
					s.seg_cands[0].typed_slot = slot
				}
				s.focused_cand = 0
				sync_cand_scroll_to_focus(s)
				return .None
			}
			if slot == .Page1_Last {
				if i < CAND_PAGE_SIZE {
					if i > 0 {
						s.seg_cands[i].typed_slot = slot
					}
					return .None
				}
				dst := min(target_idx, i)
				if dst < i && s.focused_cand != i {
					item := s.seg_cands[i]
					item.typed_slot = slot
					for j := i; j > dst; j -= 1 {
						s.seg_cands[j] = s.seg_cands[j - 1]
					}
					s.seg_cands[dst] = item
					if s.focused_cand >= dst && s.focused_cand < i {
						s.focused_cand += 1
					}
					sync_cand_scroll_to_focus(s)
				}
				return .None
			}
			// Second_Whole / Second_Seg: keep at index 0 if already first, else promote to target_idx.
			if i == 0 {
				return .None
			}
			s.seg_cands[i].typed_slot = slot
			dst := clamp(target_idx, 1, len(s.seg_cands) - 1)
			if i > dst && s.focused_cand != i {
				item := s.seg_cands[i]
				for j := i; j > dst; j -= 1 {
					s.seg_cands[j] = s.seg_cands[j - 1]
				}
				s.seg_cands[dst] = item
				if s.focused_cand >= dst && s.focused_cand < i {
					s.focused_cand += 1
				}
				sync_cand_scroll_to_focus(s)
			}
			return .None
		}
	}

	cloned, cerr := strings.clone(word, s.allocator)
	if cerr != .None {
		return .Out_Of_Memory
	}
	n := len(s.seg_cands)
	expanded, merr := make([]Seg_Candidate, n + 1, s.allocator)
	if merr != .None {
		delete(cloned, s.allocator)
		return .Out_Of_Memory
	}
	insert_at := clamp(target_idx, 0, n)
	if insert_at > 0 {
		copy(expanded[:insert_at], s.seg_cands[:insert_at])
	}
	p := translit_pos_id(s.eng, word, .Halfwidth_Ascii) if s.eng != nil else u16(0)
	expanded[insert_at] = Seg_Candidate{
		surface    = cloned,
		kind       = .Halfwidth_Ascii,
		first_lid  = p,
		last_rid   = p,
		whole_comp = whole_comp,
		typed_slot = slot,
	}
	if insert_at < n {
		copy(expanded[insert_at + 1:], s.seg_cands[insert_at:])
	}
	if s.seg_cands != nil {
		delete(s.seg_cands, s.allocator)
	}
	s.seg_cands = expanded
	if slot == .First_Whole || slot == .First_Seg {
		s.focused_cand = 0
	} else if s.focused_cand >= insert_at && n > 0 {
		s.focused_cand += 1
	}
	sync_cand_scroll_to_focus(s)
	return .None
}

// Reorder an already-open Kana-mode Choose list ONCE when late English scores arrive with
// `lead == true` while the user has not moved, chosen, or scrolled.
session_reorder_kana_letters_first :: proc(s: ^Session) -> bool {
	if s == nil || s.comp.mode != .Choose || s.choose_touched || s.kana_list_reordered ||
	   s.words.preview || s.focused_cand != 0 || s.cand_scroll != 0 ||
	   len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return false
	}
	if !kana_letters_should_lead(s) {
		return false
	}
	buf: [MAX_TYPED_KEYS]u8
	word, ok := kana_list_english_candidate(s, buf[:])
	if !ok {
		return false
	}
	if len(s.display_segs) == 1 {
		idx := -1
		for c, i in s.seg_cands {
			if c.surface == word && !c.whole_comp {
				idx = i
				break
			}
		}
		if idx < 0 {
			return false
		}
		if idx == 0 {
			s.seg_cands[0].typed_slot = .First_Seg
			s.kana_list_reordered = true
			return false
		}
		item := s.seg_cands[idx]
		item.typed_slot = .First_Seg
		for j := idx; j > 0; j -= 1 {
			s.seg_cands[j] = s.seg_cands[j - 1]
		}
		s.seg_cands[0] = item
		s.focused_cand = 0
		s.cand_scroll = 0
		if perr := preview_focused_candidate(s); perr != .None {
			return false
		}
		s.seg_cands_gen += 1
		s.kana_list_reordered = true
		return true
	}

	// Multi-segment: promote whole_comp candidate to index 0 of segment 0's list without collapsing segments.
	list := word_candidates(s, 0)
	if len(list) == 0 {
		return false
	}
	idx := -1
	for c, i in list {
		if c.surface == word && c.whole_comp {
			idx = i
			break
		}
	}
	if idx < 0 {
		return false
	}
	if idx == 0 {
		list[0].typed_slot = .First_Whole
		s.kana_list_reordered = true
		return false
	}
	item := list[idx]
	item.typed_slot = .First_Whole
	for j := idx; j > 0; j -= 1 {
		list[j] = list[j - 1]
	}
	list[0] = item
	if s.focused_seg == 0 {
		s.focused_cand = 0
		s.cand_scroll = 0
		if perr := preview_focused_candidate(s); perr != .None {
			return false
		}
	}
	s.seg_cands_gen += 1
	s.kana_list_reordered = true
	return true
}

// Ensure typed Latin letters are offered in `s.seg_cands` at the required position for the
// focused segment:
// - Kana mode, single segment (>= 2 letters): index 0 (`First_Seg`) when the model decided
//   Japanese is not nearly certain (`kana_letters_should_lead`), else index 1 (`Second_Seg`).
// - Kana mode, multi-segment: on segment 0 when the whole composition is letters-only, whole
//   spelling at index 0 (`First_Whole`) when `kana_letters_should_lead`, else index 1
//   (`Second_Whole`), before segment 0's own letters at index 2; each segment whose own keys
//   were all Latin letters (>= 2) gets its letters at index 1 (or 2 on seg 0).
// - Romaji mode: second candidate when `english_lookup` matches; otherwise last place on page 1
//   (`min(len, CAND_PAGE_SIZE - 1)`), with no duplicate against existing transliterations.
@(private = "package")
inject_typed_candidates :: proc(s: ^Session) -> Error {
	if s == nil || len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	sg := s.display_segs[s.focused_seg]
	whole_buf: [MAX_TYPED_KEYS]u8
	seg_buf: [MAX_TYPED_KEYS]u8

	whole_word := ""
	whole_kana := false
	has_whole := false
	if !s.typed.prefix_trimmed && s.comp.reading > 0 {
		whole_word, whole_kana, has_whole = typed_keys_span(s, 0, s.comp.reading, whole_buf[:])
	}
	seg_word, seg_kana, has_seg := typed_keys_span(s, sg.start, sg.end, seg_buf[:])
	lead_whole := kana_letters_should_lead(s)

	single_seg := len(s.display_segs) == 1 && sg.start == 0 && sg.end == s.comp.reading
	if single_seg {
		if !has_seg {
			return .None
		}
		if seg_kana {
			if lead_whole {
				return place_typed_candidate(s, seg_word, 0, .First_Seg, false)
			}
			return place_typed_candidate(s, seg_word, 1, .Second_Seg, false)
		}
		matched := s.english.matched || (s.english_lookup != nil && len(seg_word) >= 3 && len(seg_word) <= 48 && s.english_lookup(seg_word))
		if matched {
			return place_typed_candidate(s, seg_word, 1, .Second_Seg, false)
		}
		return place_typed_candidate(s, seg_word, min(len(s.seg_cands), CAND_PAGE_SIZE - 1), .Page1_Last, false)
	}

	if whole_kana || seg_kana {
		seg_target := 1
		if s.focused_seg == 0 && has_whole && whole_kana {
			whole_idx := 0 if lead_whole else 1
			whole_slot := Typed_Slot.First_Whole if lead_whole else Typed_Slot.Second_Whole
			if err := place_typed_candidate(s, whole_word, whole_idx, whole_slot, true); err != .None {
				return err
			}
			seg_target = 2
		}
		if has_seg && seg_kana && (!has_whole || s.focused_seg != 0 || seg_word != whole_word) {
			return place_typed_candidate(s, seg_word, seg_target, .Second_Seg, false)
		}
		return .None
	}

	// Multi-segment Romaji mode.
	if s.focused_seg == 0 && has_whole {
		matched := s.english.matched || (s.english_lookup != nil && len(whole_word) >= 3 && len(whole_word) <= 48 && s.english_lookup(whole_word))
		if matched {
			return place_typed_candidate(s, whole_word, 1, .Second_Whole, true)
		}
		return place_typed_candidate(s, whole_word, min(len(s.seg_cands), CAND_PAGE_SIZE - 1), .Page1_Last, true)
	}
	if has_seg {
		return place_typed_candidate(s, seg_word, min(len(s.seg_cands), CAND_PAGE_SIZE - 1), .Page1_Last, false)
	}
	return .None
}

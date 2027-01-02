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
	original:     rune, // translated key before fitting or applying voicing
	latin:        u8,   // printable ASCII 0x21..0x7E, or 0 if unknown
	jis_kana:     bool, // true iff produced by a physical JIS kana key (or Kana mode chord)
	is_voicing:   bool, // true iff in-place JIS voicing key (゛/゜) modifying reading[prev_reading - 1]
	voicing_r:    rune, // '゛' or '゜' when is_voicing == true
	pending:      u8,   // kana_state.pending_len after this key
	prev_reading: u8,   // comp.reading before this key (shifted after prefix trim)
	reading:      u8,   // comp.reading after this key (<= compose.MAX_READING)
}

// Per-composition keystroke log tracking exact typed printable ASCII characters for every
// reading span without heap allocations (survives Backspace, Escape, resize, cap-trim, voicing, and undo).
Typed_Keys :: struct {
	entries:        [MAX_TYPED_KEYS]Typed_Key,
	count:          int,
	overflowed:     bool,
	prefix_trimmed: bool,
	interior:       bool, // starts with a key that continues committed text
}

@(private = "package")
Kana_Joiner :: enum {Yoon, Dakuten, Handakuten}

@(private = "package")
commit_kana_joiners :: proc(reading: string) -> bit_set[Kana_Joiner] {
	tail, _ := utf8.decode_last_rune_in_string(reading)
	joiners: bit_set[Kana_Joiner]
	if is_yoon_base(tail) do joiners += {.Yoon}
	if kana.apply_voicing(u32(tail), kana.KANA_DAKUTEN) != u32(tail) do joiners += {.Dakuten}
	if kana.apply_voicing(u32(tail), kana.KANA_HANDAKUTEN) != u32(tail) do joiners += {.Handakuten}
	return joiners
}

// Tracks the current composition's exact typed ASCII text (letters, digits, symbols) and
// optional enclosing-mark paired preview. Keeps the engine's Japanese reading, segmentation,
// and pending romaji intact.
English_Word :: struct {
	letters:         [MAX_TYPED_KEYS]u8,
	reading:         [MAX_TYPED_KEYS]u16,
	pending:         [MAX_TYPED_KEYS]u8,
	count:           int,
	matched:         bool, // no-model spelling rule says this word can be English
	ambiguous:       bool, // no-model matched && plausible Japanese reading
	kana_decide:     bool, // active-model judgement eligible (Kana mode or Romaji mode, >= 2 ASCII keys)
	romaji_complete: bool, // Romaji mode: keys form complete Japanese kana (no raw Latin residue)
	unfinished:      bool, // Romaji mode: unfinished prefix with 0 emitted reading (k, ky, sh)
	visible:         bool, // currently shown as typed ASCII (or paired surface when pair_visible)
	pair_visible:    bool, // currently shown as enclosing-mark paired surface instead of Japanese
	pair_buf:        [int(compose.MAX_READING) * 4 + 32]u8,
	pair_len:        int,
	restore_visible: bool, // restore visible=true if Choose is cancelled with Escape
	restore_pair:    bool, // restore pair_visible=true if Choose is cancelled with Escape
	suppress_auto:   bool, // suppress auto-switch right after Undo until next key edit
}

// Principled Self-LM margins for choosing typed ASCII / paired text over Japanese:
// - With lexical right context (Romaji complete kana): bidirectional causal Bayes Self-LM; margin 0 (d > 0).
// - With left context only (Romaji complete kana): compare how much left context shifts English vs. Japanese
//   relative to empty context: d - b > 0.5 (1.0 nat raw LM lift at self_lm_weight = 0.5).
// - Kana mode & Romaji incomplete-kana auto-decision (any or no context): raw d > 0.5 without subtracting b.
ENGLISH_WITH_RIGHT_MARGIN  :: f32(0.0)
ENGLISH_LEFT_ONLY_MARGIN   :: f32(0.5)
ENGLISH_KANA_MARGIN        :: ENGLISH_LEFT_ONLY_MARGIN
KANA_JAPANESE_CERTAIN_PROB :: f64(0.95)
KANA_SELF_LM_WEIGHT        :: f64(0.5)

// Self-LM difference threshold below which Japanese is considered nearly certain against
// typed ASCII text in the candidate list: P(jp | {jp, typed}) >= 0.95 iff
// d = 0.5 * ln(P(typed) / P(jp)) <= -0.5 * ln(0.95 / (1 - 0.95)) = -0.5 * ln(19) (~ -1.4722).
kana_list_letters_threshold :: proc() -> f32 {
	return f32(-KANA_SELF_LM_WEIGHT * math.ln(KANA_JAPANESE_CERTAIN_PROB / (1.0 - KANA_JAPANESE_CERTAIN_PROB)))
}

@(private = "package")
is_ascii_letter :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

// Borrowed view of the visible English/ASCII or paired preview surface, preserving case.
english_word :: proc(s: ^Session) -> string {
	if s == nil {
		return ""
	}
	if s.english.pair_visible && s.english.pair_len > 0 && s.english.pair_len <= len(s.english.pair_buf) {
		return string(s.english.pair_buf[:s.english.pair_len])
	}
	if s.english.count <= 0 || s.english.count > len(s.english.letters) {
		return ""
	}
	return string(s.english.letters[:s.english.count])
}

// Borrowed view of the raw typed printable ASCII keys for the whole composition.
typed_ascii_word :: proc(s: ^Session) -> string {
	if s == nil || s.english.count <= 0 || s.english.count > len(s.english.letters) {
		return ""
	}
	return string(s.english.letters[:s.english.count])
}

// Install an enclosing-mark paired surface as the active preview (`visible = true, pair_visible = true`).
session_set_pair_preview :: proc(s: ^Session, surface: string) -> bool {
	if s == nil || len(surface) == 0 || len(surface) > len(s.english.pair_buf) {
		return false
	}
	copy(s.english.pair_buf[:len(surface)], transmute([]u8)surface)
	s.english.pair_len = len(surface)
	s.english.pair_visible = true
	s.english.visible = true
	return true
}

// True iff `s` is an all-printable-ASCII composition (in Kana or Romaji mode) eligible for
// the candidate-list ordering decision (valid in Edit, Convert, and Choose).
kana_list_english_candidate :: proc(s: ^Session, buf: []u8) -> (word: string, ok: bool) {
	if s == nil || s.model_off || s.comp.secure || s.english.suppress_auto {
		return "", false
	}
	if s.comp.mode == .Empty || s.comp.pending_insert > 0 || s.kana_state.pending_len > 0 ||
	   len(s.constraints) > 0 || s.comp.reading == 0 || s.typed.prefix_trimmed {
		return "", false
	}
	w, _, wok := typed_keys_span(s, 0, s.comp.reading, buf, min_len = 2)
	if !wok || len(w) < 2 {
		return "", false
	}
	return w, true
}

// Build the primary matched enclosing-mark paired candidate surface into `buf`, if any.
session_paired_candidate :: proc(s: ^Session, buf: []u8) -> (surface: string, ok: bool) {
	if s == nil || s.comp.mode == .Empty || s.comp.secure || s.comp.pending_insert > 0 ||
	   s.kana_state.pending_len > 0 || s.english.suppress_auto {
		return "", false
	}
	plan, pok := analyze_enclosing_pairs(s)
	if !pok || plan.matched_pairs <= 0 {
		return "", false
	}
	bp, berr := build_paired_conversion(s, &plan, 0, s.allocator)
	if berr != .None || len(bp.surface) == 0 || len(bp.surface) > len(buf) {
		free_built_pair(&bp, s.allocator)
		return "", false
	}
	copy(buf[:len(bp.surface)], transmute([]u8)bp.surface)
	n := len(bp.surface)
	free_built_pair(&bp, s.allocator)
	return string(buf[:n]), true
}

// Record the Self-LM candidate-list decision for generation `gen` (both Kana and Romaji modes).
session_set_kana_list_decision :: proc(s: ^Session, gen: u32, lead: bool, pair_lead: bool = false) {
	if s == nil || gen == 0 || gen != s.comp.gen || s.model_off || s.comp.secure {
		return
	}
	s.kana_list_decided = true
	s.kana_list_lead = lead
	s.pair_list_lead = pair_lead
	s.kana_list_gen = gen
}

@(private = "package")
session_clear_kana_list_decision :: proc(s: ^Session) {
	if s == nil {
		return
	}
	s.kana_list_decided = false
	s.kana_list_lead = false
	s.pair_list_lead = false
	s.kana_list_gen = 0
	s.kana_list_reordered = false
}

// Mark the currently open Choose list as touched by the user (e.g. wheel scroll) so a late
// letters-first result never reorders the list underneath the user.
session_mark_choose_touched :: proc(s: ^Session) {
	if s != nil && s.comp.mode == .Choose {
		s.choose_touched = true
	}
}

@(private = "package")
kana_letters_should_lead :: proc(s: ^Session) -> bool {
	if s == nil || s.model_off || s.comp.secure || s.english.suppress_auto || len(s.constraints) > 0 {
		return false
	}
	return s.kana_list_decided && s.kana_list_lead && s.kana_list_gen == s.comp.gen
}

@(private = "package")
pair_should_lead :: proc(s: ^Session) -> bool {
	if s == nil || s.comp.secure || s.english.suppress_auto {
		return false
	}
	for c in s.constraints {
		if c.end > s.settled_end {
			return false
		}
	}
	if s.english.restore_visible && s.english.restore_pair {
		return true
	}
	empty_buf: [16]u8
	if _, eok := session_auto_empty_pair(s, empty_buf[:]); eok {
		return true
	}
	if s.model_off {
		return false
	}
	return s.kana_list_decided && s.pair_list_lead && s.kana_list_gen == s.comp.gen
}

// True iff `s` is eligible for active-model Self-LM auto-decision (both Kana and Romaji modes).
// Does not use `english_lookup` / `likely_english`.
// Note: in Romaji mode, returns `romaji_complete = true` when the keys form complete Japanese
// kana (requiring right/left context margins), or `false` when they leave raw Latin/symbol
// residue (using the raw margin `d > 0.5`, also without context).
typed_english_candidate :: proc(s: ^Session) -> (word: string, romaji_complete: bool, ok: bool) {
	if s == nil || !s.english.kana_decide || s.english.unfinished || s.english.visible || s.english.suppress_auto {
		return "", false, false
	}
	if s.model_off || !s.comp.live || s.comp.secure || s.comp.escaped ||
	   s.comp.mode != .Edit || s.comp.pending_insert > 0 || len(s.constraints) > 0 {
		return "", false, false
	}
	if s.kana_mode && (s.kana_state.pending_len > 0 || s.comp.reading == 0) {
		return "", false, false
	}
	if !s.kana_mode && s.comp.reading == 0 {
		return "", false, false
	}
	w := typed_ascii_word(s)
	if len(w) < 2 {
		return "", false, false
	}
	return w, (!s.kana_mode && s.english.romaji_complete), true
}

// Legacy wrapper kept for callers checking Kana-mode candidate directly.
kana_english_candidate :: proc(s: ^Session) -> (word: string, ok: bool) {
	if s == nil || !s.kana_mode {
		return "", false
	}
	w, _, wok := typed_english_candidate(s)
	return w, wok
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

// True iff in Romaji mode the current composition's keys form complete Japanese kana/punctuation
// (including trailing pending `'n'` which flushes to `'ん'`). Incomplete romaji (`git` -> `ぎ` + `t`,
// `tmux`, `mp3`, `node.js`, `foo-bar`, `c++`, `v1.2`) returns `false`.
@(private = "package")
romaji_forms_complete_kana :: proc(s: ^Session) -> bool {
	if s == nil || s.comp.reading == 0 {
		return false
	}
	if s.kana_state.pending_len > 0 {
		// Only a single pending 'n' flushes to Japanese kana ('ん').
		if !(s.kana_state.pending_len == 1 && s.kana_state.pending[0] == 'n') {
			return false
		}
	}
	rd := active_reading(s)
	if len(rd) == 0 {
		return false
	}
	comma_r, period_r := punctuation_pair(s.punctuation)
	pos := 0
	for pos < len(rd) {
		r, w := utf8.decode_rune_in_string(rd[pos:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		if (r == '。' || r == '．' || r == '.') && pos + w < len(rd) {
			// A sentence period in the interior of a single composition indicates a dotted
			// ASCII token (e.g. `main.odin`, `foo.bar`), not a single Japanese word.
			return false
		}
		is_jp := (r >= 0x3041 && r <= 0x3096) || (r >= 0x30A1 && r <= 0x30FA) ||
			r == 0x30FC || r == '、' || r == '。' || r == '・' || r == '〜' ||
			r == '「' || r == '」' || r == '，' || r == '．' ||
			(comma_r == ',' && r == ',') || (period_r == '.' && r == '.')
		if !is_jp {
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

// Compute the Self-LM difference candidate minus Japanese (`log_prob - kkc_log_prob`).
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
	// Real language models always produce strictly negative Self-LM log-prob for non-empty
	// strings; both zero indicates a stub/adapter that did not compute Self-LM.
	if jp_lm == 0 && en_lm == 0 {
		return 0, false
	}
	d := en_lm - jp_lm
	if math.is_nan(d) || math.is_inf(d, 0) {
		return 0, false
	}
	return d, true
}

// Decide whether a complete-kana Romaji composition should switch to its typed ASCII text
// using only the Self-LM part (`log_prob - kkc_log_prob`):
// - With lexical right context: `d > 0.0`.
// - With left context only: `d - base_diff > 0.5`.
// - Without context: stays Japanese.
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

// Decide in Kana mode (or Romaji incomplete-kana, or enclosing pairs) whether typed ASCII /
// paired text should replace the Japanese conversion using raw Self-LM difference `d > 0.5`
// in the present context (including with no context at all).
should_prefer_kana_letters :: proc(jp_score: model.Score, en_score: model.Score) -> bool {
	d, ok := english_self_lm_diff(jp_score, en_score)
	if !ok {
		return false
	}
	return d > ENGLISH_KANA_MARGIN
}

// Decide whether typed ASCII text should lead the candidate list (index 0) rather than taking
// second place (index 1). Japanese leads only when it is nearly certain (P >= 0.95:
// d <= -0.5 * ln(19)); otherwise the typed text leads.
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
	joiners: bit_set[Kana_Joiner],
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
						original     = key.r,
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
		adjacent := commit_kana_joiners(out.inserted_reading) if out.effect.insert > 0 else joiners
		s.typed.interior = (out.effect.insert > 0 && pre_reading >= compose.MAX_READING) ||
			(.Yoon in adjacent && (key.r == 'ょ' || key.r == 'ゅ')) ||
			(.Dakuten in adjacent && key.r == '゛') || (.Handakuten in adjacent && key.r == '゜')
	}
	// In-place JIS voicing (`゛`/`゜`): modifies reading[pre_reading - 1] in place, while still
	// being one typed character in the key log (`[` / `]` on US, `@` / `[` on JIS).
	if key.jis_kana && (key.r == rune(kana.KANA_DAKUTEN) || key.r == rune(kana.KANA_HANDAKUTEN)) &&
	   s.comp.reading == pre_reading && s.kana_state.pending_len == 0 && pre_pending == 0 &&
	   s.comp.gen != pre_gen {
		if !s.typed.overflowed {
			if s.typed.count < MAX_TYPED_KEYS {
				c := key.latin if is_printable_ascii(key.latin) else u8(0)
				s.typed.entries[s.typed.count] = Typed_Key{
					original     = key.r,
					latin        = c,
					jis_kana     = true,
					is_voicing   = true,
					voicing_r    = key.r,
					pending      = 0,
					prev_reading = u8(pre_reading),
					reading      = u8(s.comp.reading),
				}
				s.typed.count += 1
			} else {
				s.typed.overflowed = true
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
	c := key.latin if is_printable_ascii(key.latin) else u8(0)
	s.typed.entries[s.typed.count] = Typed_Key{
		original     = key.r,
		latin        = c,
		jis_kana     = key.jis_kana || s.kana_mode,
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
	first_popped := Typed_Key{}
	has_first_popped := false
	for s.typed.count > 0 {
		popped := s.typed.entries[s.typed.count - 1]
		if !has_first_popped {
			first_popped = popped
			has_first_popped = true
		}
		s.typed.count -= 1
		s.typed.entries[s.typed.count] = {}
		if s.typed.count == 0 {
			break
		}
		top := &s.typed.entries[s.typed.count - 1]
		if top.reading == want_r && top.pending == want_p {
			return
		}
		// Erasing a single pending byte whose key had independently flushed prior pending
		// key(s) into `[first_popped.prev_reading, want_r)`: keep the prior key as the exact
		// owner of `want_r` (with `pending == 0`) instead of discarding it as unknown.
		if want_p == 0 && first_popped.reading == want_r &&
		   first_popped.prev_reading < want_r && first_popped.pending == 1 &&
		   top.reading == first_popped.prev_reading && top.pending > 0 {
			top.reading = want_r
			top.pending = 0
			return
		}
		if top.reading < want_r && want_p == 0 && top.pending == 0 {
			break
		}
	}
	// Backspace cut inside a multi-rune or flushed sequence: mark [prev_reading, want_r) unknown
	// and invalidate any decided_mixed span overlapping the unknown region.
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
			if want_r > prev_r {
				decided_mixed_remove_overlapping(s, u16(prev_r), u16(want_r))
			}
		} else {
			s.typed.overflowed = true
			decided_mixed_clear(s)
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
			if want_r > prev_r {
				decided_mixed_remove_overlapping(s, u16(prev_r), u16(want_r))
			}
		} else {
			s.typed.overflowed = true
			decided_mixed_clear(s)
		}
	}
}

@(private = "package")
typed_keys_on_flush :: proc(s: ^Session) {
	if s == nil || s.typed.overflowed || s.typed.count == 0 {
		return
	}
	last := &s.typed.entries[s.typed.count - 1]
	old_p := int(last.pending)
	// If `last` had BOTH emitted earlier pending bytes up to `last.reading` AND started a new
	// pending sequence (`old_p > 0 && last.reading > last.prev_reading`), preserve the exact
	// intermediate boundary `mid_r := last.reading` on the preceding entry before advancing `last`.
	if old_p > 0 && last.reading > last.prev_reading && s.comp.reading > u16(last.reading) {
		k_mid := s.typed.count - old_p
		if k_mid > 0 && k_mid < s.typed.count {
			mid_r := last.reading
			s.typed.entries[k_mid - 1].reading = mid_r
			s.typed.entries[k_mid - 1].pending = 0
			for j in k_mid ..< s.typed.count - 1 {
				s.typed.entries[j].prev_reading = mid_r
				s.typed.entries[j].reading = mid_r
				s.typed.entries[j].pending = u8(j - k_mid + 1)
			}
			last.prev_reading = mid_r
		}
	}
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
	// Advance past all contiguous entries ending at `cut_u8` with pending == 0 (including any
	// in-place voicing key that modified rune `cut_u8 - 1`).
	cut_idx := -1
	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.reading == cut_u8 && e.pending == 0 {
			cut_idx = i + 1
		} else if cut_idx >= 0 {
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
			// Also include any voicing entry immediately modifying that same reading rune.
			for next_idx + 1 < s.typed.count &&
			    s.typed.entries[next_idx + 1].is_voicing &&
			    s.typed.entries[next_idx + 1].reading == e.reading {
				next_idx += 1
			}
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

// Extract the exact printable ASCII characters typed for reading span `[start, end)` when every
// key in the span has a known printable ASCII character (`0x21..0x7E`) and both span endpoints
// align to exact `pending == 0` boundaries with continuous reading coverage (including voicing keys).
// Returns `ok = false` whenever the keys are not known exactly.
@(private = "package")
typed_keys_span :: proc(
	s: ^Session,
	start: u16,
	end: u16,
	buf: []u8,
	min_len := 2,
) -> (word: string, is_kana: bool, ok: bool) {
	if s == nil || s.typed.overflowed || s.typed.count == 0 || start >= end || end > s.comp.reading {
		return "", false, false
	}
	k0 := 0
	if start > 0 {
		last_start := -1
		for i in 0 ..< s.typed.count {
			e := s.typed.entries[i]
			if e.reading == u8(start) && e.pending == 0 {
				last_start = i
			} else if last_start >= 0 {
				break
			}
		}
		if last_start < 0 {
			return "", false, false
		}
		k0 = last_start + 1
	}
	k1 := -1
	for i in k0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.reading == u8(end) && e.pending == 0 {
			k1 = i + 1
		} else if k1 >= 0 {
			break
		}
	}
	if k1 < 0 {
		return "", false, false
	}
	n := k1 - k0
	if n < min_len || n > len(buf) {
		return "", false, false
	}
	all_jis := true
	any_jis := false
	cur_r := u8(start)
	for idx in 0 ..< n {
		e := s.typed.entries[k0 + idx]
		if !is_printable_ascii(e.latin) {
			return "", false, false
		}
		if e.is_voicing {
			if e.pending != 0 || e.prev_reading != cur_r || e.reading != cur_r {
				return "", false, false
			}
			any_jis = true
		} else {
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
		}
		cur_r = e.reading
		buf[idx] = e.latin
	}
	if cur_r != u8(end) || (any_jis && !all_jis && !s.kana_mode) {
		return "", false, false
	}
	return string(buf[:n]), (all_jis || s.kana_mode), true
}

// Extract the whole live composition's typed printable ASCII characters (including trailing
// pending romaji and in-place voicing keys) when every key since composition start has a known
// printable ASCII character with continuous reading coverage from 0 to `s.comp.reading`.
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
		if !is_printable_ascii(e.latin) {
			return "", false, false
		}
		if e.is_voicing {
			if e.pending != 0 || e.prev_reading != cur_r || e.reading != cur_r {
				return "", false, false
			}
			any_jis = true
		} else {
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
		}
		cur_r = e.reading
		buf[i] = e.latin
	}
	if cur_r != u8(s.comp.reading) || (any_jis && !all_jis && !s.kana_mode) {
		return "", false, false
	}
	if (all_jis || s.kana_mode) && s.kana_state.pending_len != 0 {
		return "", false, false
	}
	return string(buf[:s.typed.count]), (all_jis || s.kana_mode), true
}

@(private = "file")
is_all_ascii_letters :: proc(word: string) -> bool {
	if len(word) == 0 do return false
	for i in 0 ..< len(word) {
		if !is_ascii_letter(word[i]) do return false
	}
	return true
}

@(private = "package")
english_after_edit :: proc(s: ^Session, key: Key, fresh: bool, out: ^Step_Output) {
	_ = key
	_ = fresh
	w := &s.english
	w.restore_visible = false
	w.restore_pair = false
	w.suppress_auto = false
	if !s.comp.live || s.comp.secure || s.comp.escaped ||
	   (s.comp.mode != .Edit && s.comp.mode != .Empty) || out.pass || s.comp.pending_insert > 0 ||
	   len(out.marked) == 0 || out.prefix_committed || len(s.constraints) > 0 {
		w^ = {}
		return
	}
	buf: [MAX_TYPED_KEYS]u8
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

	if !s.model_off {
		// Active model: both Kana mode and Romaji mode judge every >= 2 ASCII composition
		// via Self-LM (at calm pause), without relying on `english_lookup` / `likely_english`.
		// Never auto-switch for a single key or unfinished pure-pending romaji (`k`, `ky`, `sh`).
		if is_kana {
			w.kana_decide = w.count >= 2 && s.kana_state.pending_len == 0 && s.comp.reading >= 1
			w.romaji_complete = false
			w.unfinished = false
		} else {
			w.unfinished = (s.comp.reading == 0 && s.kana_state.pending_len > 0)
			w.romaji_complete = !w.unfinished && romaji_forms_complete_kana(s)
			w.kana_decide = w.count >= 2 && !w.unfinished && s.comp.reading >= 1
		}
		w.visible = false
		return
	}

	// No model active (`model_off == true`): present spelling-lookup rule stays for letters.
	if s.english_lookup == nil || w.count > 48 || !is_all_ascii_letters(word) {
		w^ = {}
		return
	}
	w.matched = w.count >= 3 && s.english_lookup(word)
	w.ambiguous = w.matched && is_plausible_japanese(s)
	w.visible = w.matched && !w.ambiguous
	if w.visible do out.marked = string(w.letters[:w.count])
}

// Replace the whole composition with one fixed segment carrying `cand`'s surface (used when
// choosing a `whole_comp == true` non-pair candidate from the first segment's list).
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
		is_typed_ascii  = cand.pair_form == 0 && (cand.kind == .Halfwidth_Ascii || cand.typed_slot != .None),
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

// Insert or promote one typed / symbol / pair candidate into `s.seg_cands` without creating duplicates.
@(private = "package")
place_typed_candidate :: proc(
	s: ^Session,
	word: string,
	target_idx: int,
	slot: Typed_Slot,
	whole_comp: bool,
	pair_form: u8 = 0,
	cand_kind: Seg_Candidate_Kind = .Halfwidth_Ascii,
	bracket_reading := false,
) -> Error {
	if s == nil || len(word) == 0 {
		return .None
	}
	// Deduplicate against existing candidates of the same replacement scope
	// (on a single-segment whole composition, whole_comp=true and whole_comp=false are identical).
	single_whole := len(s.display_segs) == 1 && s.focused_seg == 0 &&
		s.display_segs[0].start == 0 && s.display_segs[0].end == s.comp.reading
	for c, i in s.seg_cands {
		if c.surface == word && (c.whole_comp == whole_comp || single_whole) {
			if pair_form > 0 && s.seg_cands[i].pair_form == 0 {
				s.seg_cands[i].pair_form = pair_form
			}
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
			// Keep at index 0 if already first, else promote to target_idx.
			if i == 0 {
				return .None
			}
			if slot != .None {
				s.seg_cands[i].typed_slot = slot
			}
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
	p := translit_pos_id(s.eng, word, cand_kind) if s.eng != nil else u16(0)
	expanded[insert_at] = Seg_Candidate{
		surface    = cloned,
		kind       = cand_kind,
		first_lid  = p,
		last_rid   = p,
		whole_comp = whole_comp,
		typed_slot = slot,
		pair_form  = pair_form,
		bracket_reading = bracket_reading,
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

// Rotate contiguous slice elements `list[start:end]` to index 0, preserving relative order.
@(private = "file")
promote_cand_group_to_zero :: proc(list: []Seg_Candidate, start: int, end: int) {
	if start <= 0 || end <= start || end > len(list) {
		return
	}
	group_n := end - start
	tmp: [ENGLISH_SPLIT_MAX_CANDS + 1]Seg_Candidate
	if group_n > len(tmp) {
		return
	}
	copy(tmp[:group_n], list[start:end])
	for j := start - 1; j >= 0; j -= 1 {
		list[j + group_n] = list[j]
	}
	copy(list[:group_n], tmp[:group_n])
}

// Reorder an already-open Choose list ONCE when late English/pair scores arrive with
// `lead == true` (or `pair_lead == true`) while the user has not moved, chosen, or scrolled.
session_reorder_kana_letters_first :: proc(s: ^Session) -> bool {
	if s == nil || s.comp.mode != .Choose || s.choose_touched || s.kana_list_reordered ||
	   s.words.preview || s.focused_cand != 0 || s.cand_scroll != 0 ||
	   len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return false
	}
	if len(s.seg_cands) > 0 {
		open_st := session_open_brackets_at_focus(s)
		if open_st.len > 0 && bracket_stack_closes_surface(open_st, s.seg_cands[0].surface) {
			return false
		}
	}
	want_pair := pair_should_lead(s)
	want_typed := kana_letters_should_lead(s)
	if !want_pair && !want_typed {
		return false
	}

	if want_pair {
		list := word_candidates(s, 0)
		if len(list) == 0 {
			return false
		}
		idx := -1
		for c, i in list {
			if c.pair_form == 1 {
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

	buf: [MAX_TYPED_KEYS]u8
	word, ok := kana_list_english_candidate(s, buf[:])
	if !ok {
		return false
	}
	if len(s.display_segs) == 1 {
		idx := -1
		for c, i in s.seg_cands {
			if c.surface == word {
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
		if s.seg_cands[0].pair_form == 0 && english_split_candidate_valid(word, s.seg_cands[0].surface) {
			s.kana_list_reordered = true
			return false
		}
		has_lead_split := s.seg_cands[idx - 1].pair_form == 0 &&
			english_split_candidate_valid(word, s.seg_cands[idx - 1].surface)
		group_start := idx - 1 if has_lead_split else idx
		group_end := idx + 1
		for group_end < len(s.seg_cands) &&
		    group_end - group_start <= ENGLISH_SPLIT_MAX_CANDS &&
		    s.seg_cands[group_end].pair_form == 0 &&
		    english_split_candidate_valid(word, s.seg_cands[group_end].surface) {
			group_end += 1
		}
		promote_cand_group_to_zero(s.seg_cands, group_start, group_end)
		s.seg_cands[0].typed_slot = .First_Seg
		if has_lead_split {
			s.seg_cands[1].typed_slot = .Second_Seg
		}
		_ = inject_mixed_run_candidates(s, group_end - group_start)
		_ = inject_letter_case_candidates(s)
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
		if c.surface == word && c.whole_comp && c.pair_form == 0 {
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
	if list[0].whole_comp && list[0].pair_form == 0 && english_split_candidate_valid(word, list[0].surface) {
		s.kana_list_reordered = true
		return false
	}
	has_lead_split := list[idx - 1].whole_comp && list[idx - 1].pair_form == 0 &&
		english_split_candidate_valid(word, list[idx - 1].surface)
	group_start := idx - 1 if has_lead_split else idx
	group_end := idx + 1
	for group_end < len(list) &&
	    group_end - group_start <= ENGLISH_SPLIT_MAX_CANDS &&
	    list[group_end].whole_comp &&
	    list[group_end].pair_form == 0 &&
	    english_split_candidate_valid(word, list[group_end].surface) {
		group_end += 1
	}
	promote_cand_group_to_zero(list, group_start, group_end)
	list[0].typed_slot = .First_Whole
	if has_lead_split {
		list[1].typed_slot = .Second_Whole
	}
	if s.focused_seg == 0 {
		_ = inject_mixed_run_candidates(s, group_end - group_start)
		_ = inject_letter_case_candidates(s)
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

@(private = "file")
current_display_whole_surface :: proc(s: ^Session, buf: []u8) -> (string, bool) {
	pos := 0
	for sg in s.display_segs {
		if pos + len(sg.surface) > len(buf) {
			return "", false
		}
		copy(buf[pos:pos + len(sg.surface)], transmute([]u8)sg.surface)
		pos += len(sg.surface)
	}
	return string(buf[:pos]), true
}

@(private = "file")
is_digits_or_digit_symbols :: proc "contextless" (word: string) -> bool {
	if len(word) < 2 {
		return false
	}
	has_digit := false
	for i in 0 ..< len(word) {
		c := word[i]
		if c >= '0' && c <= '9' {
			has_digit = true
		} else if !is_ascii_symbol_or_digit(c) {
			return false
		}
	}
	return has_digit
}

@(private = "file")
ascii_run_to_fullwidth_into :: proc(word: string, buf: []u8) -> (string, bool) {
	pos := 0
	for i in 0 ..< len(word) {
		c := word[i]
		if c < 0x21 || c > 0x7E {
			return "", false
		}
		fw_r := rune(0xFFE5) if c == '\\' else rune(c) + 0xFEE0
		enc, w := utf8.encode_rune(fw_r)
		if w <= 0 || pos + w > len(buf) {
			return "", false
		}
		copy(buf[pos:pos + w], enc[:w])
		pos += w
	}
	return string(buf[:pos]), pos > 0
}

// All typed forms of the focused segment: the keys themselves, then other letter cases of a word.
@(private = "package")
inject_typed_candidates :: proc(s: ^Session) -> Error {
	if err := inject_typed_keys(s); err != .None {
		return err
	}
	if err := inject_letter_case_candidates(s); err != .None do return err
	if s.focused_seg == 0 && session_may_have_bracket_span(s) {
		set, err := build_mixed_candidates(s, s.allocator, regular = false)
		if err != .None do return err
		defer free_mixed_candidate_set(&set)
		for &cand in set.brackets[:set.bracket_count] {
			listed := false
			for existing in s.seg_cands {
				if existing.surface == cand.surface {
					listed = true
					break
				}
			}
			if listed do continue
			if ierr := place_typed_candidate(s, cand.surface, len(s.seg_cands), .None, true, 0, .Symbol, bracket_reading = true); ierr != .None {
				return ierr
			}
		}
	}

	return .None
}

// Ensure typed ASCII text (letters, digits, symbols), also of one key, symbol/digit bidirectional
// counterparts, and enclosing-mark paired candidates are offered in `s.seg_cands` at their
// required positions in both Kana and Romaji modes, with no duplicates and Half-width first.
@(private = "file")
inject_typed_keys :: proc(s: ^Session) -> Error {
	if s == nil || len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	sg := s.display_segs[s.focused_seg]
	whole_buf: [MAX_TYPED_KEYS]u8
	seg_buf: [MAX_TYPED_KEYS]u8
	one_buf: [8]u8
	fw_buf: [MAX_TYPED_KEYS * 3]u8

	// 1. Single-key symbol/digit or single Japanese mark segment: offer fitting closing mark
	//    first when a bracket is open (D.2/D.8), nested opening first inside `「` (D.4), typed
	//    character second, followed by full-width, bidirectional counterparts, and all 12 Japanese
	//    bracket kinds (D.7).
	open_stack := session_open_brackets_at_focus(s)
	if sg.end == sg.start + 1 && len(s.seg_cands) > 0 {
		one_word, _, has_one := typed_keys_span(s, sg.start, sg.end, one_buf[:], min_len = 1)
		typed_ascii := one_word[0] if (has_one && len(one_word) == 1 && is_ascii_symbol_or_digit(one_word[0])) else u8(0)
		displayed := s.seg_cands[0].surface
		is_lone := len(s.display_segs) == 1 && sg.start == 0 && sg.end == s.comp.reading && s.comp.reading == 1
		syms: [64]string
		n_syms, n_lead := collect_single_symbol_counterparts(displayed, sg.reading, typed_ascii, s.kana_mode, is_lone, open_stack, syms[:])
		// Converting one key alone asks for its letter or digit: that leads, whatever the key.
		// Within a longer text (particles) and after an undo the Japanese stays first.
		one_alnum := has_one && len(one_word) == 1 && is_ascii_alnum(one_word[0])
		lead_one := one_alnum && len(s.display_segs) == 1 && sg.start == 0 && s.comp.reading == 1 &&
			!s.english.suppress_auto && !s.comp.secure && len(s.constraints) == 0
		if one_alnum {
			slot := Typed_Slot.First_Seg if lead_one else Typed_Slot.Second_Seg
			if err := place_typed_candidate(s, one_word, 0 if lead_one else 1, slot, false, 0, .Halfwidth_Ascii); err != .None {
				return err
			}
		}
		if n_syms > 0 {
			for li in 0 ..< n_lead {
				cand_s := syms[li]
				slot := Typed_Slot.First_Seg if li == 0 else Typed_Slot.None
				kind := Seg_Candidate_Kind.Halfwidth_Ascii if (len(cand_s) == 1 && is_printable_ascii(cand_s[0])) else Seg_Candidate_Kind.Symbol
				if err := place_typed_candidate(s, cand_s, li, slot, false, 0, kind); err != .None {
					return err
				}
			}
			// Place non-leading counterparts right after `displayed` (which now sits at index `n_lead`).
			after_base := 1 + n_lead
			for si in n_lead ..< n_syms {
				cand_s := syms[si]
				if si == 0 && one_alnum {
					continue
				}
				slot := Typed_Slot.Second_Seg if (si == n_lead && typed_ascii != 0 && n_lead == 0) else Typed_Slot.None
				kind := Seg_Candidate_Kind.Halfwidth_Ascii if (len(cand_s) == 1 && is_printable_ascii(cand_s[0])) else Seg_Candidate_Kind.Symbol
				if err := place_typed_candidate(s, cand_s, after_base + (si - n_lead), slot, false, 0, kind); err != .None {
					return err
				}
			}
		}
		if is_lone && (!has_one || len(one_word) == 1) {
			return .None
		}
	}

	// 1b. Bracket readings (`かっこ`, `かぎかっこ`, `とじかっこ`, TASK.md D.8):
	//     shared table lookup in one place; fitting closing mark first while a bracket is open,
	//     dictionary words keep first place when nothing is open.
	//     Check the focused segment reading first; when the focused segment is 0 and the
	//     dictionary split a reading such as `とじかっこ` into multiple segments (`とじ` + `かっこ`),
	//     also check `active_reading(s)` and emit `whole_comp = true` candidates.
	bracket_reading_lead := 0
	if len(s.seg_cands) > 0 {
		br_syms: [64]string
		br_n, br_lead, br_ok := collect_bracket_reading_candidates(sg.reading, open_stack, br_syms[:])
		br_whole := false
		if !br_ok && s.focused_seg == 0 && sg.start == 0 && s.settled_end == 0 && s.comp.reading > 0 {
			whole_rd := active_reading(s)
			if whole_rd != sg.reading {
				br_n, br_lead, br_ok = collect_bracket_reading_candidates(whole_rd, open_stack, br_syms[:])
				br_whole = br_ok
			}
		}
		if br_ok && br_n > 0 {
			bracket_reading_lead = br_lead
			for li in 0 ..< br_lead {
				cand_s := br_syms[li]
				slot := (Typed_Slot.First_Whole if br_whole else Typed_Slot.First_Seg) if li == 0 else Typed_Slot.None
				kind := Seg_Candidate_Kind.Halfwidth_Ascii if (len(cand_s) == 1 && is_printable_ascii(cand_s[0])) else Seg_Candidate_Kind.Symbol
				if err := place_typed_candidate(s, cand_s, li, slot, br_whole, 0, kind); err != .None {
					return err
				}
			}
			for bi in br_lead ..< br_n {
				cand_s := br_syms[bi]
				kind := Seg_Candidate_Kind.Halfwidth_Ascii if (len(cand_s) == 1 && is_printable_ascii(cand_s[0])) else Seg_Candidate_Kind.Symbol
				if err := place_typed_candidate(s, cand_s, len(s.seg_cands), .None, br_whole, 0, kind); err != .None {
					return err
				}
			}
		}
	}

	whole_word := ""
	has_whole := false
	if !s.typed.prefix_trimmed && s.comp.reading > 0 {
		whole_word, _, has_whole = typed_keys_span(s, 0, s.comp.reading, whole_buf[:], min_len = 2)
	}
	seg_word, _, has_seg := typed_keys_span(s, sg.start, sg.end, seg_buf[:], min_len = 2)

	lead_pair := pair_should_lead(s)
	lead_typed := !lead_pair && bracket_reading_lead == 0 && kana_letters_should_lead(s)
	single_seg := len(s.display_segs) == 1 && sg.start == 0 && sg.end == s.comp.reading

	// 2. Enclosing marks around Japanese (on segment 0, both Kana and Romaji modes).
	next_after_pair := 1
	has_pair_inserted := false
	if s.focused_seg == 0 {
		if plan, pok := analyze_enclosing_pairs(s); pok {
			whole_disp_buf: [int(compose.MAX_READING) * 4 + 32]u8
			whole_disp, has_wd := current_display_whole_surface(s, whole_disp_buf[:])
			if plan.matched_pairs > 0 {
				forms := pair_forms_for_kind(plan.primary_kind)
				n_forms := len(forms)
				base_idx := 0 if lead_pair else 1
				cur_idx := base_idx
				for fi in 0 ..< n_forms {
					bp, berr := build_paired_conversion(s, &plan, fi, s.allocator)
					if berr != .None {
						return berr
					}
					defer free_built_pair(&bp, s.allocator)
					if len(bp.surface) == 0 {
						continue
					}
					// If form 0 matches the already-displayed Romaji text (e.g. `(今)`), keep
					// half-width `(今)` at index 0 and place the alternative pair forms right after it.
					if fi == 0 && has_wd && bp.surface == whole_disp {
						if err := place_typed_candidate(s, bp.surface, 0, .None, true, u8(fi + 1), .Symbol); err != .None {
							return err
						}
						cur_idx = 1
						has_pair_inserted = true
						continue
					}
					slot := Typed_Slot.First_Whole if (fi == 0 && lead_pair) else (Typed_Slot.Second_Whole if fi == 0 else Typed_Slot.None)
					if err := place_typed_candidate(s, bp.surface, cur_idx, slot, true, u8(fi + 1), .Symbol); err != .None {
						return err
					}
					cur_idx += 1
					has_pair_inserted = true
				}
				next_after_pair = cur_idx
			} else if plan.unmatched {
				// Only opening or only closing key: offered after the Japanese (and after typed ASCII).
				bp, berr := build_paired_conversion(s, &plan, 0, s.allocator)
				if berr != .None {
					return berr
				}
				defer free_built_pair(&bp, s.allocator)
				if len(bp.surface) > 0 && (!has_wd || bp.surface != whole_disp) {
					unmatched_idx := 2 if has_whole else 1
					if err := place_typed_candidate(s, bp.surface, unmatched_idx, .None, true, 1, .Symbol); err != .None {
						return err
					}
				}
			}
		}
	}

	// 3. Multi-key typed ASCII text (both Kana and Romaji modes: index 0 when Japanese is not
	//    nearly certain by the 95% rule, else index 1 — no longer Page1_Last).
	//    Digit-only and digit+symbol runs (`80`, `100`, `3.14`, `12:30`, `50%`, `-5`) also offer
	//    their full-width form after the half-width one.
	if single_seg {
		if !has_seg {
			return .None
		}
		if lead_typed {
			if err := place_typed_candidate(s, seg_word, 0, .First_Seg, false); err != .None {
				return err
			}
			if is_digits_or_digit_symbols(seg_word) {
				if fw, ok := ascii_run_to_fullwidth_into(seg_word, fw_buf[:]); ok && fw != seg_word {
					if err := place_typed_candidate(s, fw, 2, .None, false, 0, .Fullwidth_Ascii); err != .None {
						return err
					}
				}
			}
			return inject_mixed_run_candidates(s, 1)
		}
		target := next_after_pair if (has_pair_inserted && lead_pair) else (bracket_reading_lead + 1 if bracket_reading_lead > 0 else 1)
		if err := place_typed_candidate(s, seg_word, target, .Second_Seg, false); err != .None {
			return err
		}
		if is_digits_or_digit_symbols(seg_word) {
			if fw, ok := ascii_run_to_fullwidth_into(seg_word, fw_buf[:]); ok && fw != seg_word {
				if err := place_typed_candidate(s, fw, target + 1, .None, false, 0, .Fullwidth_Ascii); err != .None {
					return err
				}
			}
		}
		return inject_mixed_run_candidates(s, target)
	}

	seg_target := bracket_reading_lead + 1 if bracket_reading_lead > 0 else 1
	if s.focused_seg == 0 && has_whole {
		whole_idx := 0 if lead_typed else (next_after_pair if has_pair_inserted else (bracket_reading_lead + 1 if bracket_reading_lead > 0 else 1))
		whole_slot := Typed_Slot.First_Whole if lead_typed else Typed_Slot.Second_Whole
		if err := place_typed_candidate(s, whole_word, whole_idx, whole_slot, true); err != .None {
			return err
		}
		seg_target = max(whole_idx + 1, 2)
		if is_digits_or_digit_symbols(whole_word) {
			if fw, ok := ascii_run_to_fullwidth_into(whole_word, fw_buf[:]); ok && fw != whole_word {
				fw_idx := 2 if lead_typed else (whole_idx + 1)
				if err := place_typed_candidate(s, fw, fw_idx, .None, true, 0, .Fullwidth_Ascii); err != .None {
					return err
				}
				seg_target = max(fw_idx + 1, 2)
			}
		}
	} else if s.focused_seg == 0 && has_pair_inserted {
		seg_target = max(next_after_pair, 2)
	}
	if has_seg && (!has_whole || s.focused_seg != 0 || seg_word != whole_word) {
		if err := place_typed_candidate(s, seg_word, seg_target, .Second_Seg, false); err != .None {
			return err
		}
		if is_digits_or_digit_symbols(seg_word) {
			if fw, ok := ascii_run_to_fullwidth_into(seg_word, fw_buf[:]); ok && fw != seg_word {
				if err := place_typed_candidate(s, fw, seg_target + 1, .None, false, 0, .Fullwidth_Ascii); err != .None {
					return err
				}
			}
		}
	}
	return inject_mixed_run_candidates(s, seg_target)
}

// ---- Automatic half-width space after typed English (TASK.md Part B) ------------------

// Exact closing punctuation set for TASK.md B.3:
// `, . ; : ! ? ) ] }` or `、 。 」` (plus full-width `，` `．` produced by punctuation styles).
is_closing_punct_rune :: proc "contextless" (r: rune) -> bool {
	switch r {
	case ',', '.', ';', ':', '!', '?', ')', ']', '}', '、', '。', '」', '，', '．':
		return true
	}
	return false
}

// True iff the character immediately after the cursor already starts with whitespace
// or closing punctuation (so no automatic space should be appended after English).
right_context_blocks_auto_space :: proc(right_ctx: string) -> bool {
	if len(right_ctx) == 0 {
		return false
	}
	r, w := utf8.decode_rune_in_string(right_ctx)
	if w <= 0 {
		return false
	}
	if r == ' ' || r == '\t' || r == 0x3000 || r == 0x00A0 {
		return true
	}
	if is_closing_punct_rune(r) {
		return true
	}
	switch r {
	case '，', '．', '；', '：', '！', '？', '）', '］', '｝', '』':
		return true
	}
	return false
}

// True iff `b` is an ASCII letter (`a-z`, `A-Z`) or ASCII digit (`0-9`).
@(private = "package")
is_ascii_alnum :: proc "contextless" (b: u8) -> bool {
	return is_ascii_letter(b) || (b >= '0' && b <= '9')
}

// True iff `surface` ends with an ASCII letter or an ASCII digit of a printable ASCII word
// (0x21..0x7E) that contains at least one ASCII letter (`konbu`, `mp3`, `foo-bar`), and is
// NOT a URL, path, or mail address (contains `/`, `@`, or `://`).
// Never returns true after any of the 32 printable ASCII symbols (`c++`, `foo-`, `C#`, `foo_`,
// `ok!`, `(ok)`), digits/symbols-only (`80`, `()`, `+`), Japanese, full-width letters, spaces,
// newlines, or a single letter.
trailing_typed_english_gets_space :: proc "contextless" (surface: string) -> bool {
	if len(surface) == 0 {
		return false
	}
	last_b := surface[len(surface) - 1]
	if !is_ascii_alnum(last_b) {
		return false
	}
	start := len(surface)
	for start > 0 && is_printable_ascii(surface[start - 1]) {
		start -= 1
	}
	tok := surface[start:]
	if len(tok) < 2 { // one letter (`t`, a variable or key) is no word
		return false
	}
	has_letter := false
	for i in 0 ..< len(tok) {
		c := tok[i]
		if c == '/' || c == '@' {
			return false
		}
		if is_ascii_letter(c) {
			has_letter = true
		}
	}
	return has_letter
}

// Return the committed word without the automatic trailing space (for learning / word extraction).
strip_auto_space :: proc "contextless" (surface: string, had_auto_space: bool) -> string {
	if had_auto_space && len(surface) > 0 && surface[len(surface) - 1] == ' ' {
		return surface[:len(surface) - 1]
	}
	return surface
}

// Decide whether committing `[0, boundary)` (or `extra_surf`) on `s` should append one
// half-width space in the same insertion (TASK.md B.1, B.2, B.5, B.6).
@(private = "package")
commit_should_append_space :: proc(
	s: ^Session,
	boundary: u16,
	extra_surf: string,
	is_whole_typed: bool,
	allow_space: bool,
) -> bool {
	if !allow_space || s == nil || !s.space_after_english || s.comp.secure || s.right_blocks_space {
		return false
	}
	if is_whole_typed {
		return trailing_typed_english_gets_space(extra_surf)
	}
	if len(extra_surf) > 0 {
		// Unchosen flushed pending suffix (not an English decision or whole-comp choice).
		return false
	}
	if boundary == 0 || boundary > s.comp.reading {
		return false
	}
	// Collect the contiguous trailing printable-ASCII run across display_segs ending at `boundary`
	// (e.g. `mp3` split by Viterbi into `["mp", "3"]` must be evaluated as `"mp3"`).
	end_idx := -1
	for i in 0 ..< len(s.display_segs) {
		if s.display_segs[i].end <= boundary {
			end_idx = i
		} else {
			break
		}
	}
	if end_idx < 0 || s.display_segs[end_idx].end != boundary {
		return false
	}
	last_sg := &s.display_segs[end_idx]
	if len(last_sg.surface) == 0 {
		return false
	}
	last_b := last_sg.surface[len(last_sg.surface) - 1]
	if !is_ascii_alnum(last_b) {
		return false
	}
	// Walk backwards over contiguous ASCII segments forming the trailing token.
	has_letter := false
	run_len := 0
	seg_is_typed_ascii :: proc(s: ^Session, sg: ^Session_Segment) -> bool {
		if sg.is_typed_ascii || sg.reading == sg.surface {
			return true
		}
		buf: [MAX_TYPED_KEYS]u8
		if w, _, wok := typed_keys_span(s, sg.start, sg.end, buf[:], min_len = 1); wok && w == sg.surface {
			return true
		}
		return false
	}
	for i := end_idx; i >= 0; i -= 1 {
		sg := &s.display_segs[i]
		if len(sg.surface) == 0 {
			break
		}
		if !is_printable_ascii(sg.surface[len(sg.surface) - 1]) {
			break
		}
		if !seg_is_typed_ascii(s, sg) {
			return false
		}
		all_ascii := true
		for j := len(sg.surface) - 1; j >= 0; j -= 1 {
			c := sg.surface[j]
			if !is_printable_ascii(c) {
				all_ascii = false
				break
			}
			run_len += 1
			if c == '/' || c == '@' {
				return false
			}
			if is_ascii_letter(c) {
				has_letter = true
			}
		}
		if !all_ascii {
			break
		}
	}
	if !has_letter || run_len < 2 { // one letter alone is no word
		return false
	}
	// Also refuse URL/path/mail when `/` or `@` appeared in the contiguous typed ASCII run
	// ending at `boundary` (e.g. `a@b.c` partially converted to `あ@b。c`).
	if !s.typed.overflowed && s.typed.count > 0 {
		idx := int(s.typed.count) - 1
		for idx >= 0 && u16(s.typed.entries[idx].reading) > boundary {
			idx -= 1
		}
		for idx >= 0 && is_printable_ascii(s.typed.entries[idx].latin) {
			c := s.typed.entries[idx].latin
			if c == '/' || c == '@' {
				return false
			}
			idx -= 1
		}
	}
	return true
}

package engine

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:core/lattice"
import "konbu:core/segs"
import "konbu:dictfile"
import "konbu:model"

MAX_MIXED_SPAN_CANDS            :: 6
MAX_MIXED_CANDS                 :: 10
MAX_MIXED_JP_EXPAND_BASES       :: 2
MAX_MIXED_JP_VARIANTS           :: 2
MIXED_JP_VARIANT_MAX_COST_DELTA :: i32(3500)
MAX_DECIDED_MIXED         :: 16
MAX_MIXED_SPAN_KEYS      :: 24
MIN_MIXED_SPAN_KEYS      :: 2
MAX_MIXED_SPANS_PER_CAND :: 6
MAX_MIXED_SURF_BYTES     :: int(compose.MAX_READING) * 4 + 64
MAX_MIXED_TYPED_EDGES    :: 48

// Principled Self-LM margin shared with `english.odin`:
// - Accept a mixed candidate over pure Japanese when d > 0.5.
// - Keep a longer unbroken typed word over a cut-inside one unless the cut one leads by > 0.5.
// - Keep an already-decided mixed span while more is typed unless pure Japanese leads by > 0.5.
MIXED_KANA_MARGIN           :: ENGLISH_KANA_MARGIN // 0.5
MIXED_KEEP_WHOLE_MARGIN     :: f32(0.5)
MIXED_KEEP_DECIDED_MARGIN   :: f32(0.5)
MIXED_ROMAJI_INCOMP_MARGIN  :: ENGLISH_KANA_MARGIN // 0.5
// Complete-kana Romaji sub-span threshold (tuned on eval/mixed_typing.tsv tune half only).
MIXED_ROMAJI_COMPLETE_MARGIN :: f32(1.5)

// Cheap-evidence skip-gate and edge-cost thresholds (calibrated on tune half only).
MIXED_KANA_JP_COST_GOOD     :: i32(2200) // per-rune Mozc cost below which Japanese is clean
MIXED_KANA_JP_COST_BAD      :: i32(3100) // per-rune Mozc cost clearly poor (catches acronyms too)
MIXED_KANA_LATIN_MAX_NLL    :: f32(3.60) // character trigram NLL threshold for plausible Latin text
MIXED_KANA_LATIN_STRONG_NLL :: f32(3.25) // strong Latin trigram NLL even over moderate Japanese cost
MIXED_ROMAJI_JP_COST_BAD    :: i32(4200) // Romaji complete-kana poor Japanese cost threshold

// Romaji fused-particle and long multi-node complete-kana skip-gate thresholds:
// - Strong fusions (`*ぉ`, `lwお/xwお`, `wwo->っを`, `tha/dha/wha/zha`, `lto/xto`) virtually never
//   occur in native Japanese, so a 4-trigram English stem with moderate cost or a single-rune spike suffices.
MIXED_ROMAJI_FUSED_STRONG_MIN_STEM :: 4         // >= 4 stem trigrams excludes 2-3 char typos
MIXED_ROMAJI_FUSED_STRONG_MAX_NLL  :: f32(3.30) // stem Latin NLL ceiling (just above STRONG_NLL 3.25)
MIXED_ROMAJI_FUSED_STRONG_AVG_COST :: i32(2000) // mean JP cost below clean JP (2200) catches partial JP hits
MIXED_ROMAJI_FUSED_STRONG_MAX_COST :: i32(3500) // single-rune spike catches interior JP word + fused tail
// - Weak fusions (`nni/nno/xni/xno -> んい/んお`, `sha/cha -> しゃ/ちゃ`) can appear in native Japanese
//   (`本意`, `感謝`), so they require multi-node Japanese, a longer stem (>= 6), and tighter (cost, NLL) pairs.
MIXED_ROMAJI_FUSED_WEAK_MIN_STEM   :: 6         // excludes short native words ending in んい/んお/しゃ/ちゃ
MIXED_ROMAJI_FUSED_WEAK_COST_MOD   :: i32(1900) // moderate JP cost paired with tight stem NLL
MIXED_ROMAJI_FUSED_WEAK_NLL_TIGHT  :: f32(2.65) // strong English stem NLL for moderate JP cost tier
MIXED_ROMAJI_FUSED_WEAK_COST_HIGH  :: i32(2800) // poor JP cost tier midway to JP_COST_BAD (4200)
MIXED_ROMAJI_FUSED_WEAK_NLL_MOD    :: f32(3.15) // looser stem NLL allowed when JP cost is poor
// - Long multi-node complete-kana English spans (e.g. `recommendation`, `database`) use a 3-step
//   cost/NLL staircase bridging clean JP (2200) up to MIXED_ROMAJI_JP_COST_BAD (4200 / 3.60).
MIXED_ROMAJI_LONG_MIN_KEYS         :: 8         // >= 8 letters separates long English from 2-morpheme JP phrases
MIXED_ROMAJI_LONG_COST_LOW         :: i32(1900) // step 1: moderate JP cost, very strong English NLL
MIXED_ROMAJI_LONG_NLL_TIGHT        :: f32(2.40) // step 1 NLL ceiling
MIXED_ROMAJI_LONG_COST_MID         :: i32(2600) // step 2: +700 cost, +0.45 NLL
MIXED_ROMAJI_LONG_NLL_MID          :: f32(2.85) // step 2 NLL ceiling
MIXED_ROMAJI_LONG_COST_HIGH        :: i32(3400) // step 3: +800 cost, +0.45 NLL (next step is 4200 / 3.60)
MIXED_ROMAJI_LONG_NLL_LOOSE        :: f32(3.30) // step 3 NLL ceiling
// Cap fallback direct-synthesized single spans strictly below Pass B (15.2..16.8) and Pass B2 (17.1)
// so unbounded `ev.evidence` on incomplete-Romaji fragments never blocks particle recovery.
MIXED_DIRECT_SYNTH_MAX_SCORE       :: f32(14.5)

Mixed_Span :: struct {
	start:             u16,
	end:               u16,
	surf_buf:          [64]u8,
	surf_len:          u8,
	lid:               u16,
	rid:               u16,
	romaji_complete:   bool,
	has_trailing_pend: bool,
}

Mixed_Sentence_Cand :: struct {
	surface:         string,
	spans:           [MAX_MIXED_SPANS_PER_CAND]Mixed_Span,
	span_count:      int,
	segs:            [dynamic]Session_Segment,
	cheap_score:     f32,
	romaji_complete: bool,
}

Mixed_Candidate_Set :: struct {
	allocator:        runtime.Allocator,
	jp_surface:       string,
	jp_segs:          [dynamic]Session_Segment,
	cands:            [MAX_MIXED_CANDS]Mixed_Sentence_Cand,
	count:            int,
	brackets:         [MAX_BRACKET_CANDS]Mixed_Sentence_Cand,
	bracket_count:    int,
	skipped:          bool,
	has_prev_decided: bool,
	prev_decided_idx: int,
}

Mixed_Decision :: struct {
	accept:         bool,
	winner_idx:     int, // 0..<set.count when accept == true, else -1
	best_diff:      f32,
	reverted_to_jp: bool,
}

mixed_span_surface :: proc(sp: ^Mixed_Span) -> string {
	if sp == nil || sp.surf_len == 0 || int(sp.surf_len) > len(sp.surf_buf) {
		return ""
	}
	return string(sp.surf_buf[:sp.surf_len])
}

free_mixed_candidate_set :: proc(set: ^Mixed_Candidate_Set) {
	if set == nil {
		return
	}
	alloc := set.allocator
	if len(set.jp_surface) > 0 {
		delete(set.jp_surface, alloc)
	}
	clear_session_segs(&set.jp_segs, alloc)
	delete(set.jp_segs)
	for i in 0 ..< set.count {
		if len(set.cands[i].surface) > 0 {
			delete(set.cands[i].surface, alloc)
		}
		clear_session_segs(&set.cands[i].segs, alloc)
		delete(set.cands[i].segs)
	}
	for i in 0 ..< set.bracket_count {
		free_single_mixed_cand(&set.brackets[i], alloc)
	}
	set^ = {}
}

// ---- Decided mixed spans lifecycle on Session -----------------------------------------

@(private = "package")
decided_mixed_clear :: proc(s: ^Session) {
	if s == nil {
		return
	}
	s.decided_mixed = {}
	s.decided_mixed_count = 0
	s.mixed_span_preview = false
	s.mixed_preview_len = 0
}

@(private = "package")
decided_mixed_on_backspace :: proc(s: ^Session, new_len: u16) {
	if s == nil || s.decided_mixed_count == 0 {
		return
	}
	w := 0
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.end <= new_len && !(sp.end == new_len && sp.has_trailing_pend) {
			s.decided_mixed[w] = sp
			w += 1
		} else if !is_ascii_mixed_span(&sp) && w > 0 &&
		          s.decided_mixed[w - 1].end == sp.start && is_ascii_mixed_span(&s.decided_mixed[w - 1]) {
			// Dropping a synthetic Romaji particle span also invalidates its coupled stem.
			w -= 1
		}
	}
	for i in w ..< s.decided_mixed_count {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
}

@(private = "package")
decided_mixed_on_trim :: proc(s: ^Session, cut_n: u16) {
	if s == nil || cut_n == 0 || s.decided_mixed_count == 0 {
		return
	}
	w := 0
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.end <= cut_n {
			continue
		}
		if sp.start < cut_n {
			// Straddled cut boundary: drop it.
			continue
		}
		sp.start -= cut_n
		sp.end -= cut_n
		s.decided_mixed[w] = sp
		w += 1
	}
	for i in w ..< s.decided_mixed_count {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
}

@(private = "package")
decided_mixed_remove_overlapping :: proc(s: ^Session, start: u16, end: u16) {
	if s == nil || s.decided_mixed_count == 0 || start >= end {
		return
	}
	w := 0
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.start < end && start < sp.end {
			if !is_ascii_mixed_span(&sp) && w > 0 &&
			   s.decided_mixed[w - 1].end == sp.start && is_ascii_mixed_span(&s.decided_mixed[w - 1]) {
				w -= 1
			}
			continue
		}
		s.decided_mixed[w] = sp
		w += 1
	}
	for i in w ..< s.decided_mixed_count {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
}

@(private = "package")
decided_mixed_drop_trailing_pending :: proc(s: ^Session) -> bool {
	if s == nil || s.decided_mixed_count == 0 {
		return false
	}
	w := 0
	removed := false
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.has_trailing_pend {
			if sp.end == s.comp.reading {
				removed = true
				continue
			}
			// Never leave a dangling `has_trailing_pend` flag on an earlier non-trailing span.
			sp.has_trailing_pend = false
		}
		s.decided_mixed[w] = sp
		w += 1
	}
	for i in w ..< s.decided_mixed_count {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
	return removed
}

@(private = "package")
decided_mixed_on_flush_pending :: proc(s: ^Session, old_reading: u16, new_reading: u16, pend_bytes: []u8) {
	if s == nil || s.decided_mixed_count == 0 {
		return
	}
	w := 0
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.end == old_reading && sp.has_trailing_pend {
			if new_reading > old_reading && len(pend_bytes) > 0 &&
			   int(sp.surf_len) + len(pend_bytes) <= len(sp.surf_buf) {
				copy(sp.surf_buf[sp.surf_len:int(sp.surf_len) + len(pend_bytes)], pend_bytes)
				sp.surf_len += u8(len(pend_bytes))
				sp.end = new_reading
				sp.has_trailing_pend = false
				if s.eng != nil {
					surf := string(sp.surf_buf[:sp.surf_len])
					p := s.eng.number_pos if is_all_digits_surface(surf) else s.eng.unknown_pos
					sp.lid = p
					sp.rid = p
				}
				s.decided_mixed[w] = sp
				w += 1
			}
			continue
		}
		s.decided_mixed[w] = sp
		w += 1
	}
	for i in w ..< s.decided_mixed_count {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
}

@(private = "package")
decided_mixed_on_settle :: proc(s: ^Session, settled_end: u16) {
	if s == nil || s.decided_mixed_count == 0 || settled_end == 0 {
		return
	}
	w := 0
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.end <= settled_end {
			continue
		}
		s.decided_mixed[w] = sp
		w += 1
	}
	for i in w ..< s.decided_mixed_count {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
}

// Build the combined constraint list (`s.constraints` union non-overlapping `s.decided_mixed`)
// into caller-supplied `dst` without heap allocations. Returned slice borrows strings from `s`.
@(private = "package")
effective_session_constraints :: proc(s: ^Session, dst: []Constraint, include_decided := true) -> []Constraint {
	if s == nil || len(dst) == 0 {
		return nil
	}
	n := 0
	for c in s.constraints {
		if n >= len(dst) do break
		dst[n] = c
		n += 1
	}
	if !include_decided || s.decided_mixed_count == 0 {
		return dst[:n]
	}
	typed_synced := !s.typed.overflowed && s.typed.count > 0 &&
		u16(s.typed.entries[s.typed.count - 1].reading) == s.comp.reading
	bm: Key_Boundary_Map
	bm_ptr: ^Key_Boundary_Map = nil
	if typed_synced {
		if extracted, ok := extract_key_boundaries(s, s.settled_end); ok {
			bm = extracted
			bm_ptr = &bm
		}
	}
	dec_n := min(s.decided_mixed_count, MAX_DECIDED_MIXED)
	dec_slice := s.decided_mixed[:dec_n]
	for i in 0 ..< dec_n {
		if n >= len(dst) do break
		sp := &s.decided_mixed[i]
		if sp.start >= sp.end || sp.end > s.comp.reading || sp.surf_len == 0 || int(sp.surf_len) > len(sp.surf_buf) {
			continue
		}
		if typed_synced && !session_mixed_span_matches_typed(s, bm_ptr, sp, dec_slice) {
			continue
		}
		overlaps := false
		for j in 0 ..< n {
			c := dst[j]
			if c.start < sp.end && sp.start < c.end {
				overlaps = true
				break
			}
		}
		if overlaps {
			continue
		}
		dst[n] = Constraint{
			start = sp.start,
			end   = sp.end,
			value = string(sp.surf_buf[:sp.surf_len]),
			lid   = sp.lid,
			rid   = sp.rid,
		}
		n += 1
	}
	return dst[:n]
}

// True iff `s` currently has a trailing decided mixed span that absorbs `s.kana_state.pending`.
@(private = "package")
has_trailing_pending_mixed_span :: proc(s: ^Session) -> bool {
	if s == nil || s.kana_mode || s.kana_state.pending_len == 0 || s.decided_mixed_count == 0 {
		return false
	}
	for i in 0 ..< s.decided_mixed_count {
		sp := s.decided_mixed[i]
		if sp.end == s.comp.reading && sp.has_trailing_pend {
			return true
		}
	}
	return false
}

session_has_trailing_pending_mixed :: proc(s: ^Session) -> bool {
	return has_trailing_pending_mixed_span(s)
}

// Determine whether feeding ASCII byte `b` to `s.kana_state` flushes the prior pending bytes
// strictly on their own (emitting `flushed_runes` ahead of `b`) rather than combining `b` with
// the pending bytes into a Japanese syllable.
@(private = "package")
trailing_pending_flushed_runes :: proc(s: ^Session, b: u8) -> (flushed_runes: u16, flushed_independently: bool) {
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if pend_n == 0 {
		return 0, false
	}
	sr := kana.step(s.kana_state, b, s.kana_rules)
	#partial switch sr.first.kind {
	case .Raw:
		if int(sr.first.raw_len) == pend_n {
			same := true
			for i in 0 ..< pend_n {
				if sr.first.raw[i] != s.kana_state.pending[i] {
					same = false
					break
				}
			}
			if same {
				return u16(pend_n), true
			}
		}
	case .Syllabic_N:
		if pend_n == 1 && s.kana_state.pending[0] == 'n' && b != 'n' {
			return 1, true
		}
	case .Small_Tsu:
		if pend_n == 1 && s.kana_state.pending[0] == b {
			return 1, true
		}
	case .Rule:
		if int(sr.first.rule) < len(s.kana_rules) {
			r := s.kana_rules[sr.first.rule]
			if int(r.in_len) == pend_n && r.carry_len == 0 {
				rbuf: [MAX_KANA_EMIT_BYTES]u8
				p, ok := append_kana_emit(sr.first, s.kana_rules, s.kana_pool, rbuf[:], 0)
				if ok && p > 0 {
					return u16(utf8.rune_count_in_string(string(rbuf[:p]))), true
				}
			}
		}
	}
	return 0, false
}

// ---- Character classes, particles, and character trigram model ------------------------

@(private = "package")
is_mixed_inner_symbol :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '.', '-', '_', '+', '/', '#', '@', ':', '%', '$':
		return true
	}
	return false
}

@(private = "file")
is_mixed_secondary_symbol :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '~', '*', '=', '!', '&':
		return true
	}
	return false
}

@(private = "package")
is_mixed_word_char :: proc "contextless" (c: u8) -> bool {
	return is_ascii_alnum(c) || is_mixed_inner_symbol(c)
}

@(private = "file")
is_all_mixed_word_chars :: proc "contextless" (s: string) -> bool {
	for i in 0 ..< len(s) {
		if !is_mixed_word_char(s[i]) {
			return false
		}
	}
	return len(s) > 0
}

@(private = "file")
is_mixed_allowed_start :: proc "contextless" (c: u8) -> bool {
	return is_ascii_alnum(c) || c == '$' || c == '~' || c == '.' || c == '/'
}

@(private = "file")
is_mixed_allowed_end :: proc "contextless" (c: u8) -> bool {
	return is_ascii_alnum(c) || c == '+' || c == '#' || c == '%'
}

// Single-rune Japanese particles that frequently follow a typed word (including voiced
// particles が/で/ど and single-key kana particles に/の/と/も/は/を).
is_trailing_kana_particle :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 'に', 'の', 'と', 'も', 'は', 'を', 'が', 'で', 'ど', 'へ', 'か', 'や', 'ね', 'よ':
		return true
	}
	return false
}

// Single-key Kana particles whose US/JIS key is a Latin letter or `)` (`に`=i, `の`=k,
// `と`=s, `も`=m, `は`=f, `を`=)) plus voiced `で`(w[)/`が`(t[).
is_ambiguous_particle_key_rune :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 'に', 'の', 'と', 'も', 'は', 'を', 'で', 'が':
		return true
	}
	return false
}

// Single-kana grammatical particles that join two noun/typed spans inside a composition.
@(private = "file")
is_internal_joining_particle :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 'と', 'に', 'の', 'も', 'は', 'を', 'へ':
		return true
	}
	return false
}

// Evaluate average negative log-likelihood per character transition of alphabetic runs
// in `w` under the compact (< 50 KB) Latin character trigram model.
latin_word_nll :: proc(w: string) -> (avg_nll: f32, letter_count: int) {
	if len(w) == 0 {
		return 6.0, 0
	}
	total_q: u32 = 0
	steps: int = 0
	in_run := false
	p2 := LATIN_NGRAM_BOUND
	p1 := LATIN_NGRAM_BOUND

	for i in 0 ..< len(w) {
		c := w[i]
		sym := -1
		if c >= 'a' && c <= 'z' {
			sym = int(c - 'a')
		} else if c >= 'A' && c <= 'Z' {
			sym = int(c - 'A')
		}
		if sym >= 0 {
			if !in_run {
				in_run = true
				p2 = LATIN_NGRAM_BOUND
				p1 = LATIN_NGRAM_BOUND
			}
			idx := (p2 * LATIN_NGRAM_ALPHA + p1) * LATIN_NGRAM_ALPHA + sym
			total_q += u32(LATIN_TRIGRAM_NLL[idx])
			steps += 1
			letter_count += 1
			p2 = p1
			p1 = sym
		} else if in_run {
			idx := (p2 * LATIN_NGRAM_ALPHA + p1) * LATIN_NGRAM_ALPHA + LATIN_NGRAM_BOUND
			total_q += u32(LATIN_TRIGRAM_NLL[idx])
			steps += 1
			in_run = false
		}
	}
	if in_run {
		idx := (p2 * LATIN_NGRAM_ALPHA + p1) * LATIN_NGRAM_ALPHA + LATIN_NGRAM_BOUND
		total_q += u32(LATIN_TRIGRAM_NLL[idx])
		steps += 1
	}
	if steps == 0 {
		return 6.0, 0
	}
	return (f32(total_q) / f32(LATIN_NGRAM_SCALE)) / f32(steps), letter_count
}

// ---- Exact key-boundary extraction ----------------------------------------------------

@(private = "package")
Key_Boundary_Map :: struct {
	n_runes:      u16,
	tail_start:   u16,
	bound_key:    [int(compose.MAX_READING) + 1]i16, // key index in s.typed, or -1 if unaligned
	voiced_rune:  [int(compose.MAX_READING)]bool,    // true iff rune r was modified by is_voicing key
	raw_ascii:    [int(compose.MAX_READING)]bool,    // true iff reading rune r is raw ASCII 0x21..0x7E
	runes:        [int(compose.MAX_READING)]rune,
	trailing_pend_keys: int, // > 0 in Romaji mode when trailing pending keys exist at comp end
}

@(private = "package")
extract_key_boundaries :: proc(s: ^Session, tail_start: u16) -> (bm: Key_Boundary_Map, ok: bool) {
	if s == nil || s.typed.overflowed || s.typed.count == 0 || s.comp.reading == 0 {
		return {}, false
	}
	n := s.comp.reading
	if int(n) > int(compose.MAX_READING) {
		return {}, false
	}
	bm.n_runes = n
	bm.tail_start = tail_start
	for i in 0 ..= int(n) {
		bm.bound_key[i] = -1
	}

	rd := active_reading(s)
	for r in u16(0) ..< n {
		b0 := int(s.rune_offs[r])
		b1 := int(s.rune_offs[r + 1])
		if b0 >= 0 && b1 > b0 && b1 <= len(rd) {
			ch, _ := utf8.decode_rune_in_string(rd[b0:b1])
			bm.runes[r] = ch
			if ch >= 0x21 && ch <= 0x7E {
				bm.raw_ascii[r] = true
			}
		}
	}

	if !s.typed.prefix_trimmed || (s.typed.count > 0 && is_printable_ascii(s.typed.entries[0].latin)) {
		bm.bound_key[0] = 0
	}

	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.is_voicing {
			if e.reading > 0 && u16(e.reading) <= n {
				bm.voiced_rune[e.reading - 1] = true
				bm.bound_key[e.reading] = i16(i + 1)
			}
			continue
		}
		if e.pending == 0 {
			if u16(e.reading) <= n {
				bm.bound_key[e.reading] = i16(i + 1)
			}
		} else if !e.jis_kana && e.reading > e.prev_reading {
			k_idx := i + 1 - int(e.pending)
			if k_idx >= 0 && u16(e.reading) <= n && bm.bound_key[e.reading] < 0 {
				bm.bound_key[e.reading] = i16(k_idx)
			}
		}
	}

	// Handle trailing pending romaji at composition end (e.g. `これはgit` -> `これはぎ` + `t`).
	if !s.kana_mode && s.kana_state.pending_len > 0 {
		last_k := bm.bound_key[n]
		if last_k >= 0 && int(last_k) < s.typed.count {
			all_ascii := true
			for k in int(last_k) ..< s.typed.count {
				if !is_printable_ascii(s.typed.entries[k].latin) {
					all_ascii = false
					break
				}
			}
			if all_ascii {
				bm.trailing_pend_keys = s.typed.count - int(last_k)
			}
		}
	}

	return bm, true
}

// Extract exact typed ASCII string for `[start, end)` using `bm`.
// When `include_trailing_pend` is true and `end == bm.n_runes && bm.trailing_pend_keys > 0`,
// returns BOTH `seg_surf` (for `[start, end)`) and `full_surf` (including trailing pending bytes).
@(private = "package")
extract_span_typed :: proc(
	s: ^Session,
	bm: ^Key_Boundary_Map,
	start: u16,
	end: u16,
	seg_buf: []u8,
	full_buf: []u8,
	include_trailing_pend := false,
) -> (seg_surf: string, full_surf: string, has_voicing: bool, has_trail: bool, ok: bool) {
	if start >= end || end > bm.n_runes {
		return "", "", false, false, false
	}
	k0 := int(bm.bound_key[start])
	k1 := int(bm.bound_key[end])
	if k0 < 0 || k1 <= k0 || k1 > s.typed.count {
		return "", "", false, false, false
	}
	n_seg := k1 - k0
	if n_seg > len(seg_buf) {
		return "", "", false, false, false
	}
	for i in 0 ..< n_seg {
		e := s.typed.entries[k0 + i]
		if !is_printable_ascii(e.latin) {
			return "", "", false, false, false
		}
		if e.is_voicing {
			has_voicing = true
		}
		seg_buf[i] = e.latin
	}
	seg_surf = string(seg_buf[:n_seg])

	n_full := n_seg
	if include_trailing_pend && end == bm.n_runes && bm.trailing_pend_keys > 0 {
		n_full = s.typed.count - k0
		if n_full > len(full_buf) {
			return "", "", false, false, false
		}
		for i in 0 ..< n_full {
			e := s.typed.entries[k0 + i]
			if !is_printable_ascii(e.latin) {
				return "", "", false, false, false
			}
			full_buf[i] = e.latin
		}
		full_surf = string(full_buf[:n_full])
		has_trail = true
	} else {
		if n_seg > len(full_buf) {
			return "", "", false, false, false
		}
		copy(full_buf[:n_seg], seg_buf[:n_seg])
		full_surf = string(full_buf[:n_seg])
	}
	return seg_surf, full_surf, has_voicing, has_trail, true
}

// ---- Japanese per-rune Viterbi cost profile -------------------------------------------

@(private = "file")
Jp_Cost_Profile :: struct {
	n_runes:      u16,
	rune_cost:    [int(compose.MAX_READING)]i32,
	node_len:     [int(compose.MAX_READING)]u8,
	is_fallback:  [int(compose.MAX_READING)]bool,
	seg_boundary: [int(compose.MAX_READING) + 1]bool,
	node_bound:   [int(compose.MAX_READING) + 1]bool,
}

@(private = "package")
compute_jp_cost_profile :: proc(e: ^Engine, jp_cand: ^Candidate_Output, n_runes: u16) -> Jp_Cost_Profile {
	prof := Jp_Cost_Profile{n_runes = n_runes}
	if e == nil || jp_cand == nil || n_runes == 0 {
		return prof
	}
	prof.seg_boundary[0] = true
	prof.seg_boundary[n_runes] = true
	for sg in jp_cand.segs {
		if sg.start <= n_runes { prof.seg_boundary[sg.start] = true }
		if sg.end <= n_runes { prof.seg_boundary[sg.end] = true }
	}
	prof.node_bound[0] = true
	prof.node_bound[n_runes] = true

	if !e.has_lattice || jp_cand.path_len == 0 || !dict_loaded(e.dict) {
		for r in 0 ..< int(n_runes) {
			prof.rune_cost[r] = 4000
			prof.node_len[r] = 1
		}
		return prof
	}

	conns, pens, pos_cnt, bos_local := active_lattice_tables(e)
	k := int(jp_cand.path_len)
	for i in 0 ..< k {
		nid := jp_cand.path[i]
		if nid >= e.node_count {
			break
		}
		nd := e.nodes[nid]
		prev_rid := bos_local if i == 0 else e.nodes[jp_cand.path[i - 1]].rid
		step_cost := i32(nd.wcost) + i32(conns[u32(prev_rid) * pos_cnt + u32(nd.lid)])
		if i == 0 {
			step_cost += i32(pens[u32(nd.lid) * 2])
		}
		if i + 1 == k {
			step_cost += i32(pens[u32(nd.rid) * 2 + 1]) + i32(conns[u32(nd.rid) * pos_cnt])
		}
		span_len := max(i32(nd.end - nd.start), 1)
		per_rune := step_cost / span_len
		is_fb := (nd.flags & lattice.NODE_FLAG_FALLBACK) != 0
		if nd.start <= n_runes { prof.node_bound[nd.start] = true }
		if nd.end <= n_runes { prof.node_bound[nd.end] = true }
		for r := nd.start; r < nd.end && r < n_runes; r += 1 {
			prof.rune_cost[r] = per_rune
			prof.node_len[r] = u8(min(int(span_len), 255))
			prof.is_fallback[r] = is_fb
		}
	}
	return prof
}

// ---- Cheap evidence scoring for candidate typed spans ---------------------------------

@(private = "file")
Span_Eval :: struct {
	start:             u16,
	end:               u16,
	surf_buf:          [64]u8,
	surf_len:          u8,
	full_buf:          [64]u8,
	full_len:          u8,
	has_trailing_pend: bool,
	romaji_complete:   bool,
	all_digits:        bool,
	evidence:          f32, // higher = stronger evidence for typed span
	wcost:             u16, // lattice edge cost for mixed lattice
	passes_skip:       bool,
}

// Romaji spelling of a synthetic Japanese particle span produced by Pass B2 recovery.
@(private = "package")
synthetic_particle_romaji :: proc "contextless" (part: string) -> (romaji: string, ok: bool) {
	switch part {
	case "を": return "wo", true
	case "に": return "ni", true
	case "の": return "no", true
	case "は": return "ha", true
	case "と": return "to", true
	}
	return "", false
}

// Detect a Romaji consonant + Japanese particle fusion at the right end of `[start, end)`:
//   - `<k/g/t/d/s/z/h> + wo -> *ぉ`, `<l/x> + wo -> *wお`, `w + wo -> っを`  (`を`)
//   - `<n/x> + ni/no -> んい/んお`                                        (`に`/`の`)
//   - `<t/d/s/c/w> + ha -> てゃ/でゃ/しゃ/ちゃ/うぁ`, `z + ha -> ←あ`      (`は`)
//   - `<l/x> + to -> ltお/xtお`                                           (`と`)
// `strong` is true when the resulting kana/symbol sequence is virtually never native Japanese.
@(private = "file")
romaji_fused_particle_suffix :: proc(
	bm: ^Key_Boundary_Map,
	start: u16,
	end: u16,
	osurf: string,
) -> (stem_len: int, split_rune: u16, particle: string, strong: bool, ok: bool) {
	if bm == nil || end < start + 3 || len(osurf) < 4 || end > bm.n_runes {
		return 0, 0, "", false, false
	}
	r_prev := bm.runes[end - 2]
	r_last := bm.runes[end - 1]
	// 1. `<C> + wo` (`を`)
	if strings.has_suffix(osurf, "wo") {
		if r_last == 'ぉ' {
			return len(osurf) - 2, end - 1, "を", true, true
		}
		if r_last == 'お' && r_prev == 'w' {
			return len(osurf) - 2, end - 2, "を", true, true
		}
		if strings.has_suffix(osurf, "wwo") && r_prev == 'っ' && r_last == 'を' {
			return len(osurf) - 2, end - 1, "を", true, true
		}
	}
	// 2. `<n/x> + ni/no` (`に`/`の`)
	if r_prev == 'ん' {
		if (strings.has_suffix(osurf, "nni") || strings.has_suffix(osurf, "xni")) && r_last == 'い' {
			return len(osurf) - 2, end - 1, "に", false, true
		}
		if (strings.has_suffix(osurf, "nno") || strings.has_suffix(osurf, "xno")) && r_last == 'お' {
			return len(osurf) - 2, end - 1, "の", false, true
		}
	}
	// 3. `<t/d/s/c/w/z> + ha` (`は`)
	if strings.has_suffix(osurf, "ha") {
		if (strings.has_suffix(osurf, "tha") && r_prev == 'て' && r_last == 'ゃ') ||
		   (strings.has_suffix(osurf, "dha") && r_prev == 'で' && r_last == 'ゃ') ||
		   (strings.has_suffix(osurf, "wha") && r_prev == 'う' && r_last == 'ぁ') ||
		   (strings.has_suffix(osurf, "zha") && r_prev == '←' && r_last == 'あ') {
			return len(osurf) - 2, end - 1, "は", true, true
		}
		if (strings.has_suffix(osurf, "sha") && r_prev == 'し' && r_last == 'ゃ') ||
		   (strings.has_suffix(osurf, "cha") && r_prev == 'ち' && r_last == 'ゃ') {
			return len(osurf) - 2, end - 1, "は", false, true
		}
	}
	// 4. `<l/x> + to` (`と`)
	if (strings.has_suffix(osurf, "lto") || strings.has_suffix(osurf, "xto")) &&
	   r_prev == 't' && r_last == 'お' {
		return len(osurf) - 2, end - 2, "と", true, true
	}
	return 0, 0, "", false, false
}

@(private = "file")
span_has_incomplete_romaji :: proc(s: ^Session, bm: ^Key_Boundary_Map, start: u16, end: u16, has_trail: bool) -> bool {
	if s.kana_mode {
		return false
	}
	if has_trail {
		// Trailing pending other than single 'n' (which flushes to ん) is incomplete romaji;
		// single 'n' after raw ASCII (e.g. `pytho` + `n`) is also incomplete romaji.
		if !(s.kana_state.pending_len == 1 && s.kana_state.pending[0] == 'n') {
			return true
		}
	}
	for r := start; r < end; r += 1 {
		if bm.raw_ascii[r] {
			return true
		}
		ch := bm.runes[r]
		if (ch == '。' || ch == '．') && r + 1 < end {
			return true
		}
	}
	return false
}

@(private = "file")
evaluate_typed_span :: proc(
	s: ^Session,
	bm: ^Key_Boundary_Map,
	prof: ^Jp_Cost_Profile,
	start: u16,
	end: u16,
	include_trailing_pend: bool,
) -> (ev: Span_Eval, ok: bool) {
	seg_surf, full_surf, has_voicing, has_trail, sok := extract_span_typed(
		s, bm, start, end, ev.surf_buf[:], ev.full_buf[:], include_trailing_pend,
	)
	if !sok || has_voicing {
		return {}, false
	}
	L := len(full_surf)
	if L < MIN_MIXED_SPAN_KEYS || L > MAX_MIXED_SPAN_KEYS {
		return {}, false
	}
	if !is_mixed_allowed_start(full_surf[0]) || !is_mixed_allowed_end(full_surf[L - 1]) {
		return {}, false
	}

	n_letters := 0
	n_upper := 0
	n_digits := 0
	n_inner := 0
	n_sec := 0
	has_bad_sym := false
	for i in 0 ..< L {
		c := full_surf[i]
		if c >= 'a' && c <= 'z' {
			n_letters += 1
		} else if c >= 'A' && c <= 'Z' {
			n_letters += 1
			n_upper += 1
		} else if c >= '0' && c <= '9' {
			n_digits += 1
		} else if is_mixed_inner_symbol(c) {
			n_inner += 1
		} else if is_mixed_secondary_symbol(c) {
			n_sec += 1
		} else {
			has_bad_sym = true
		}
	}
	if has_bad_sym || (n_letters == 0 && n_digits == 0) {
		return {}, false
	}
	// Reject stray leading/trailing non-alnum unless accompanied by letters/digits in a plausible pattern.
	if n_sec > 0 && n_letters == 0 && n_digits == 0 {
		return {}, false
	}
	// In Kana mode, secondary symbols (`=`, `&`, `*`, `~`) map to ordinary Japanese kana (`へ`,
	// `ゃ`, `ゅ`, `ヶ`). Reject any Kana span containing a secondary symbol whose rune has good
	// Japanese cost so capitalized words never swallow trailing `へ`/`ゃ`/`ゅ`/`ヶ`.
	if s.kana_mode && n_sec > 0 {
		for r := start; r < end; r += 1 {
			rk0 := int(bm.bound_key[r])
			rk1 := int(bm.bound_key[r + 1])
			if rk0 < 0 || rk1 <= rk0 || rk1 > s.typed.count {
				continue
			}
			has_sec_key := false
			for ki in rk0 ..< rk1 {
				if is_mixed_secondary_symbol(s.typed.entries[ki].latin) {
					has_sec_key = true
					break
				}
			}
			if has_sec_key && prof.rune_cost[r] < MIXED_KANA_JP_COST_BAD && !prof.is_fallback[r] {
				return {}, false
			}
		}
	}
	// In Kana mode, digits map to the most common Japanese vowels (あうえおやゆよわ/ぬふ).
	// A span starting with a digit followed immediately by >= 2 lowercase letters (like `3qode`)
	// is overwhelmingly Japanese kana unless it is all-digits, digit+symbol, or short unit.
	if s.kana_mode && n_digits > 0 && n_letters >= 2 && full_surf[0] >= '0' && full_surf[0] <= '9' && n_upper == 0 && n_inner == 0 {
		// Allow only very short digit+unit patterns (e.g. `2d`, `3d`, `4k`, `5g`, `10px`, `64bit`) where
		// letters follow digits and total letters <= 3.
		if n_letters > 3 {
			return {}, false
		}
	}
	// In Kana mode, reject interior period/dash/slash when the surrounding kana reading is already
	// normal Japanese punctuation (`。`, `、`, `ー`, `・`) with good Japanese cost, unless part of an
	// ASCII token (e.g., `node.js`, `v2.1`, `UTF-8`, `foo_bar`, `a/b`).
	if s.kana_mode && n_inner > 0 && n_letters == 0 && n_digits == 0 {
		return {}, false
	}

	// Japanese cost features over [start, end).
	runes_n := int(end - start)
	sum_jp_cost: i64 = 0
	max_jp_cost: i32 = 0
	n_single := 0
	has_fb := false
	all_prot := true
	for r := start; r < end; r += 1 {
		c := prof.rune_cost[r]
		sum_jp_cost += i64(c)
		if c > max_jp_cost { max_jp_cost = c }
		if prof.node_len[r] <= 1 { n_single += 1 }
		if prof.is_fallback[r] { has_fb = true }
		if !bm.raw_ascii[r] { all_prot = false }
	}
	// If every rune in [start, end) is ALREADY protected ASCII matching `seg_surf` verbatim
	// (e.g. `mp3` in Romaji mode where reading is already `mp3`), it's already protected in `jp_best`!
	if all_prot && !has_trail {
		b0 := int(s.rune_offs[start])
		b1 := int(s.rune_offs[end])
		if active_reading(s)[b0:b1] == seg_surf {
			return {}, false
		}
	}

	avg_jp_cost := i32(sum_jp_cost / i64(max(runes_n, 1)))
	frag_frac := f32(n_single) / f32(max(runes_n, 1))
	lat_nll, lat_cnt := latin_word_nll(full_surf)
	incomp_romaji := span_has_incomplete_romaji(s, bm, start, end, has_trail)
	fused_stem_len := 0
	fused_strong := false
	has_fused := false
	if !s.kana_mode && !has_trail {
		fsl, _, _, fst, fok := romaji_fused_particle_suffix(bm, start, end, full_surf)
		if fok {
			fused_stem_len = fsl
			fused_strong = fst
			has_fused = true
		}
	}
	stem_nll := lat_nll
	stem_cnt := lat_cnt
	if has_fused && fused_stem_len >= MIN_MIXED_SPAN_KEYS {
		stem_nll, stem_cnt = latin_word_nll(full_surf[:fused_stem_len])
	}
	is_single_jp_node := int(prof.node_len[start]) >= runes_n
	romaji_complete := !s.kana_mode && !incomp_romaji && n_upper == 0 && n_digits == 0 && n_inner == 0 && n_sec == 0

	// Boundary alignment features.
	left_aligned := prof.seg_boundary[start] || prof.node_bound[start] || start == bm.tail_start
	after_particle := !s.kana_mode && start > 0 && is_trailing_kana_particle(bm.runes[start - 1]) && bm.bound_key[start] >= 0
	if after_particle {
		left_aligned = true
	}
	right_aligned := prof.seg_boundary[end] || prof.node_bound[end] || end == bm.n_runes
	before_particle := end < bm.n_runes && (is_trailing_kana_particle(bm.runes[end]) || bm.voiced_rune[end])
	if before_particle {
		right_aligned = true
	}

	// Count intentional non-kana capitals: in Kana mode, Shift+Z (っ), Shift+E (ぃ),
	// Shift+V (ゐ) are normal shifted kana, not intentional English uppercase.
	n_non_kana_upper := 0
	for i in 0 ..< L {
		c := full_surf[i]
		if c >= 'A' && c <= 'Z' {
			if !s.kana_mode || (c != 'Z' && c != 'E' && c != 'V') {
				n_non_kana_upper += 1
			}
		}
	}

	// Count raw-ASCII incomplete-Romaji runes inside [start, end) so bonus scales only with
	// actual incomplete runes (never rewarding swallowing clean Japanese `を` in `yamlwo`).
	n_incomp_runes := 0
	if !s.kana_mode {
		for r := start; r < end; r += 1 {
			if bm.raw_ascii[r] || ((bm.runes[r] == '。' || bm.runes[r] == '．') && r + 1 < end) {
				n_incomp_runes += 1
			}
		}
		if has_trail && !(s.kana_state.pending_len == 1 && s.kana_state.pending[0] == 'n') {
			n_incomp_runes += 1
		}
	}

	// Detect edges that swallow a clean low-cost multi-kana Japanese word (`した`, `から`, `です`,
	// `これ`, etc.) with a non-uppercase character so capitalized words never greedily absorb
	// surrounding Japanese text.
	swallows_clean_tail := end > start + 2 &&
		prof.rune_cost[end - 1] < 2200 && prof.node_len[end - 1] >= 2 &&
		!bm.raw_ascii[end - 1] && !(full_surf[L - 1] >= 'A' && full_surf[L - 1] <= 'Z')
	swallows_clean_head := end > start + 2 &&
		prof.rune_cost[start] < 2200 && prof.node_len[start] >= 2 &&
		!bm.raw_ascii[start] && !(full_surf[0] >= 'A' && full_surf[0] <= 'Z')

	// Skip gate: does this span carry genuine cheap evidence against pure Japanese?
	passes_skip := false
	if s.kana_mode {
		// In Kana mode, '.', '-', '_', '/', '0'..'9', and shifted 'Z'/'E'/'V' are ordinary
		// Japanese kana keys (`る`, `ほ`, `ー`, `め`, vowels, `っ`/`ぃ`/`ゐ`). They only
		// indicate ASCII when Japanese in [start, end) is actually poor or fragmented.
		// Genuine non-kana uppercase (e.g. `GitLab`, `UTF-8`, `API`, `CPU`) or non-kana
		// symbols (`+`, `#`, `@`, `:`, `%`, `$`) are strong signals on their own.
		has_non_kana_sym := false
		for i in 0 ..< L {
			c := full_surf[i]
			if c == '+' || c == '#' || c == '@' || c == ':' || c == '%' || c == '$' {
				has_non_kana_sym = true
				break
			}
		}
		// Dotted/hyphenated/digit-mixed ASCII tokens (e.g. `v2.1`, `cargo.toml`, `k8s`, `mp4`)
		// have letters+digits or letters+inner_sym with poor Japanese cost.
		has_mixed_alnum_sym := (n_letters >= 1 && n_digits >= 1) || (n_letters >= 2 && n_inner >= 1 && n_inner <= 2)
		good_latin := lat_cnt >= 2 && lat_nll <= MIXED_KANA_LATIN_MAX_NLL
		strong_latin := lat_cnt >= 2 && lat_nll <= MIXED_KANA_LATIN_STRONG_NLL
		bad_jp := avg_jp_cost >= MIXED_KANA_JP_COST_BAD || has_fb || (frag_frac >= 0.65 && avg_jp_cost >= 2700)
		mod_jp := avg_jp_cost >= MIXED_KANA_JP_COST_GOOD || frag_frac >= 0.50
		upper_plausible := (n_non_kana_upper == L) || has_mixed_alnum_sym ||
			(lat_cnt >= 2 && lat_nll <= 4.10) || (n_non_kana_upper >= 2 && L <= 6)
		if (n_non_kana_upper > 0 && upper_plausible && !swallows_clean_tail && !swallows_clean_head) || has_non_kana_sym {
			passes_skip = true
		} else if bad_jp && (n_letters >= 3 || (n_letters == 2 && (avg_jp_cost >= 4200 || lat_nll <= 3.5)) || n_digits >= 2 || has_mixed_alnum_sym) {
			passes_skip = true
		} else if has_mixed_alnum_sym && mod_jp && (lat_cnt < 2 || lat_nll <= 4.0) {
			passes_skip = true
		} else if good_latin && mod_jp && n_letters == L && L >= 3 {
			passes_skip = true
		} else if strong_latin && left_aligned && right_aligned && L >= 3 && n_letters == L && avg_jp_cost >= 2000 {
			passes_skip = true
		} else if strong_latin && start == 0 && end == bm.n_runes && L >= 3 && L <= 6 && n_letters == L {
			passes_skip = true
		} else if lat_cnt >= 4 && lat_nll <= 2.75 && left_aligned && right_aligned && n_letters == L {
			passes_skip = true
		}
	} else {
		// Romaji mode: letters are normal Japanese input!
		// Trigger on incomplete Romaji, capitals, digits, inner symbols, fused Romaji
		// consonant+particle merges, clearly poor Japanese, or long multi-node English runs.
		fused_right_ok := right_aligned || (has_fused && end > start + 1 && prof.node_bound[end - 1])
		if incomp_romaji || (n_upper > 0 && !swallows_clean_tail && !swallows_clean_head) || n_digits > 0 || n_inner > 0 || n_sec > 0 {
			passes_skip = true
		} else if fused_strong && left_aligned && fused_right_ok && stem_cnt >= MIXED_ROMAJI_FUSED_STRONG_MIN_STEM && stem_nll <= MIXED_ROMAJI_FUSED_STRONG_MAX_NLL && (avg_jp_cost >= MIXED_ROMAJI_FUSED_STRONG_AVG_COST || max_jp_cost >= MIXED_ROMAJI_FUSED_STRONG_MAX_COST) {
			passes_skip = true
		} else if has_fused && !is_single_jp_node && left_aligned && fused_right_ok && stem_cnt >= MIXED_ROMAJI_FUSED_WEAK_MIN_STEM &&
		          ((avg_jp_cost >= MIXED_ROMAJI_FUSED_WEAK_COST_MOD && stem_nll <= MIXED_ROMAJI_FUSED_WEAK_NLL_TIGHT) || (avg_jp_cost >= MIXED_ROMAJI_FUSED_WEAK_COST_HIGH && stem_nll <= MIXED_ROMAJI_FUSED_WEAK_NLL_MOD)) {
			passes_skip = true
		} else if !is_single_jp_node && left_aligned && right_aligned && n_letters == L && L >= MIXED_ROMAJI_LONG_MIN_KEYS &&
		          ((avg_jp_cost >= MIXED_ROMAJI_LONG_COST_LOW && lat_nll <= MIXED_ROMAJI_LONG_NLL_TIGHT) || (avg_jp_cost >= MIXED_ROMAJI_LONG_COST_MID && lat_nll <= MIXED_ROMAJI_LONG_NLL_MID) || (avg_jp_cost >= MIXED_ROMAJI_LONG_COST_HIGH && lat_nll <= MIXED_ROMAJI_LONG_NLL_LOOSE)) {
			passes_skip = true
		} else if (avg_jp_cost >= MIXED_ROMAJI_JP_COST_BAD || has_fb) && left_aligned && right_aligned && lat_cnt >= 3 && lat_nll <= MIXED_KANA_LATIN_MAX_NLL {
			passes_skip = true
		}
	}

	// Count digit and inner-symbol runes whose Kana rune does NOT have clean Japanese cost
	// (or any digit/inner-symbol rune in Romaji mode) so credits stay bounded to genuine ASCII
	// tokens (`v2.1`, `node.js`, `mp3`, `UTF-8`) and never reward swallowing clean Japanese
	// prefixes on digit/dot keys (`ふるい`, `あおい`, `おおきい`).
	n_bad_jp_digits := 0
	n_bad_jp_inner := 0
	for r := start; r < end; r += 1 {
		if s.kana_mode && !bm.raw_ascii[r] && !prof.is_fallback[r] && prof.rune_cost[r] < MIXED_KANA_JP_COST_GOOD {
			continue
		}
		rk0 := int(bm.bound_key[r])
		rk1 := int(bm.bound_key[r + 1])
		if rk0 < 0 || rk1 <= rk0 || rk1 > s.typed.count {
			continue
		}
		has_d := false
		has_in := false
		for ki in rk0 ..< rk1 {
			c := s.typed.entries[ki].latin
			if c >= '0' && c <= '9' {
				has_d = true
			} else if is_mixed_inner_symbol(c) {
				has_in = true
			}
		}
		if has_d { n_bad_jp_digits += 1 }
		if has_in { n_bad_jp_inner += 1 }
	}

	// Composite cheap evidence score (higher = better typed span) for ranking edges & unbroken runs.
	score := f32(0)
	score += f32(avg_jp_cost - 2500) / 800.0
	if has_fb { score += 3.0 }
	score += frag_frac * 1.5
	if lat_cnt >= 2 {
		score += (3.3 - lat_nll) * 1.8
	}
	if incomp_romaji { score += 3.0 + f32(min(n_incomp_runes, 4)) * 0.6 }
	if n_non_kana_upper > 0 { score += 1.6 + f32(min(n_non_kana_upper, 3)) * 0.4 }
	if n_bad_jp_inner > 0 { score += 1.5 }
	if n_bad_jp_digits > 0 && (n_letters > 0 || n_digits == L) { score += 1.2 }
	if left_aligned { score += 0.9 }
	if right_aligned { score += 0.9 }
	if before_particle { score += 0.7 }
	// Penalize swallowing a clean low-cost trailing Japanese particle (`を`/`に`/`の`/`と`/`は`/`で`)
	// or multi-kana Japanese word (`した`, `から`, `です`) when the span does not benefit from it.
	if end > start + 2 && is_trailing_kana_particle(bm.runes[end - 1]) && prof.rune_cost[end - 1] < 2400 && !bm.raw_ascii[end - 1] {
		score -= 0.9
	}
	if swallows_clean_tail { score -= 1.2 }
	if swallows_clean_head { score -= 1.2 }
	score += min(f32(L), 12.0) * 0.14

	// Convert cheap evidence into a competitive lattice node word cost `wcost`:
	// Moderate fixed base (950) so multi-span sentences (`PythonとRust`, `HTMLとCSS`) are not
	// double-penalized, while bounding uppercase, digit, and inner-symbol credits to the
	// qualifying characters themselves (never granting a flat per-rune discount across clean
	// surrounding Japanese kana).
	base_fixed := f32(950)
	per_rune := f32(1500)
	if lat_cnt >= 2 {
		per_rune += (lat_nll - 2.6) * 600.0
	} else if n_digits == L && n_bad_jp_digits > 0 {
		per_rune -= 300
	}
	if !left_aligned { base_fixed += 800 }
	if !right_aligned { base_fixed += 800 }
	if before_particle { base_fixed -= 300 }
	// Penalize swallowing a trailing clean Japanese particle or low-cost Japanese auxiliary (`した`).
	tail_penalty := f32(0)
	if end > start + 2 && is_trailing_kana_particle(bm.runes[end - 1]) && prof.rune_cost[end - 1] < 2400 && !bm.raw_ascii[end - 1] {
		tail_penalty += 1400
	}
	if swallows_clean_tail { tail_penalty += 1200 }
	if swallows_clean_head { tail_penalty += 1200 }
	if !s.kana_mode && end > start + 2 && bm.runes[end - 1] == 'を' && !bm.raw_ascii[end - 1] {
		tail_penalty += 2200
	}
	upper_credit := f32(min(n_non_kana_upper, 4)) * 750.0
	incomp_credit := f32(n_incomp_runes) * 900.0
	inner_credit := f32(min(n_bad_jp_inner, 3)) * 750.0
	digit_credit := f32(min(n_bad_jp_digits, 4)) * 600.0

	raw_wcost := i32(math.round(f64(max(base_fixed, f32(250))) + f64(max(per_rune, f32(300))) * f64(runes_n) - f64(upper_credit) - f64(incomp_credit) - f64(inner_credit) - f64(digit_credit) + f64(tail_penalty)))
	if raw_wcost < 500 { raw_wcost = 500 }
	if raw_wcost > i32(lattice.MAX_WORD_COST) { raw_wcost = i32(lattice.MAX_WORD_COST) }

	ev.start = start
	ev.end = end
	ev.surf_len = u8(len(seg_surf))
	ev.full_len = u8(len(full_surf))
	ev.has_trailing_pend = has_trail
	ev.romaji_complete = romaji_complete
	ev.all_digits = (n_digits == L)
	ev.evidence = score
	ev.wcost = u16(raw_wcost)
	ev.passes_skip = passes_skip
	return ev, true
}

// ---- Mixed lattice conversion (adds typed edges to Engine's lattice) ------------------

@(private = "file")
Typed_Lattice_Edge :: struct {
	start:             u16,
	end:               u16,
	surf_buf:          [64]u8,
	surf_len:          u8,
	full_buf:          [64]u8,
	full_len:          u8,
	lid:               u16,
	rid:               u16,
	wcost:             u16,
	romaji_complete:   bool,
	has_trailing_pend: bool,
}

@(private = "file")
NODE_FLAG_TYPED_MIXED :: lattice.NODE_FLAG_FIXED // marks typed edges in mixed lattice

@(private = "package")
particle_pos_id :: proc(e: ^Engine, particle: string) -> (lid: u16, rid: u16) {
	if e == nil || !dict_loaded(e.dict) || len(particle) == 0 {
		return 0, 0
	}
	v := e.dict
	enc_buf: [16]u8
	enc_len, enc_ok := dictfile.encode_key(particle, enc_buf[:])
	if !enc_ok || enc_len == 0 {
		return 0, 0
	}
	_, sp, found := dictfile.find_key_span(v, enc_buf[:enc_len])
	tok_total := dictfile.token_count(v)
	if !found || sp.start > tok_total || sp.count > tok_total - sp.start {
		return 0, 0
	}
	val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	best_lid := u16(0)
	best_rid := u16(0)
	best_score := max(i32)
	has_best := false
	for ti := sp.start; ti < sp.start + sp.count; ti += 1 {
		tok, tok_ok := dictfile.token_at(v, ti)
		if !tok_ok || u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
			continue
		}
		val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
		if val_ok && val_str == particle {
			sc := i32(tok.cost) + i32(dictfile.edge_cost(v, e.unknown_pos, tok.lid))
			if !has_best || sc < best_score {
				best_score = sc
				best_lid = tok.lid
				best_rid = tok.rid
				has_best = true
			}
		}
	}
	return best_lid, best_rid
}

// Run `Engine`'s Viterbi + backward A* lattice search with extra `typed_edges` added alongside
// normal dictionary edges. Invalidates `e`'s incremental Japanese cache afterwards so subsequent
// pure-Japanese calls stay clean.
@(private = "file")
convert_with_typed_edges :: proc(
	e: ^Engine,
	reading: string,
	constraints: []Constraint,
	typed_edges: []Typed_Lattice_Edge,
	bos_rid: u16,
	max_cands: u32,
	node_to_edge: []i16,
	allocator: runtime.Allocator,
) -> (cands: []Candidate_Output, err: Error) {
	if e == nil || len(reading) == 0 || !dict_loaded(e.dict) {
		return nil, .None
	}
	rune_count, perr := prepare_reading(e, reading)
	if perr != .None {
		return nil, perr
	}
	if cerr := validate_constraints(constraints, rune_count); cerr != .None {
		return nil, cerr
	}
	bos := bos_rid
	if u32(bos) >= e.dict.pos_count {
		bos = 0
	}

	// Build a fresh lattice column by column, injecting typed_edges ending at each column `col`.
	// Track which lattice node ID came from which `typed_edges[idx]` (-1 for Japanese nodes).
	e.lattice_epoch += 1
	reset_local_pos(e)
	_ = intern_local_pos(e, 0)
	e.local_bos_rid = intern_local_pos(e, bos)
	e.node_count = 0
	e.surf_len = 0
	e.end_offsets[0] = 0
	e.end_offsets[1] = 0

	published := false
	defer if !published {
		reset(e)
	}

	for col := u16(1); col <= rune_count; col += 1 {
		base_nid := e.node_count
		add_column_nodes(e, reading, col, constraints)
		for nid := base_nid; nid < e.node_count && int(nid) < len(node_to_edge); nid += 1 {
			node_to_edge[nid] = -1
		}
		// Append any typed_edges ending at `col` that do not conflict with `constraints`.
		for &te, ti in typed_edges {
			if te.end != col || te.start >= te.end || te.surf_len == 0 {
				continue
			}
			if len(constraints) > 0 {
				allowed, _, _ := span_allowed_by_constraints(te.start, te.end, constraints)
				if !allowed {
					continue
				}
			}
			nid := e.node_count
			if push_lattice_node(e, lattice.Node{
				start = te.start,
				end   = te.end,
				lid   = te.lid,
				rid   = te.rid,
				wcost = te.wcost,
				flags = NODE_FLAG_TYPED_MIXED,
			}, string(te.surf_buf[:te.surf_len]), false) {
				if int(nid) < len(node_to_edge) {
					node_to_edge[nid] = i16(ti)
				}
			}
		}
		e.end_offsets[col + 1] = e.node_count
	}

	if !sync_local_conns(e, 0, true) {
		return nil, .Out_Of_Memory
	}

	n := e.node_count
	conns, pens, pos_cnt, bos_local := active_lattice_tables(e)
	fwd_res := lattice.forward(
		e.nodes[:n],
		e.end_offsets[:int(rune_count) + 2],
		rune_count,
		1,
		bos_local,
		0,
		conns,
		pens,
		pos_cnt,
		e.fwd_cost[:n],
		e.fwd_prev[:n],
	)
	e.last_best_cost = fwd_res.best_cost
	e.last_reachable = fwd_res.reachable
	e.has_lattice = false // do not reuse mixed lattice as pure Japanese incremental cache

	if !fwd_res.reachable {
		return nil, .None
	}

	seed_astar_heap(e, rune_count, 0)
	col, cerr := collect_candidates(
		e,
		reading,
		rune_count,
		constraints,
		nil,
		min(max_cands, MAX_CANDIDATES),
		DEFAULT_MAX_POPS,
		false,
		allocator,
	)
	if cerr != .None {
		return nil, cerr
	}
	published = true
	return col.candidates, .None
}

// True iff `sp` holds a printable-ASCII typed surface (distinguishing typed spans from
// synthetic Japanese particle spans like `"を"`/`"に"`/`"の"` in Romaji particle recovery).
@(private = "package")
is_ascii_mixed_span :: proc "contextless" (sp: ^Mixed_Span) -> bool {
	if sp == nil || sp.surf_len == 0 || int(sp.surf_len) > len(sp.surf_buf) {
		return false
	}
	for i in 0 ..< int(sp.surf_len) {
		if !is_printable_ascii(sp.surf_buf[i]) {
			return false
		}
	}
	return true
}

// Sort `in_spans` by `start` and coalesce any contiguous touching ASCII typed spans
// (`prev.end == cur.start`) within `MAX_MIXED_SPAN_KEYS` with no intervening hard constraint,
// so a single typed word is never cut across two segments (Point 6).
@(private = "file")
normalize_mixed_spans :: proc(
	s: ^Session,
	bm: ^Key_Boundary_Map,
	in_spans: []Mixed_Span,
	out_spans: []Mixed_Span,
) -> (n: int, coalesced: bool) {
	if s == nil || len(in_spans) == 0 || len(in_spans) > len(out_spans) {
		return 0, false
	}
	sorted: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
	sn := min(len(in_spans), MAX_MIXED_SPANS_PER_CAND)
	for i in 0 ..< sn {
		cur := in_spans[i]
		j := i - 1
		for j >= 0 && sorted[j].start > cur.start {
			sorted[j + 1] = sorted[j]
			j -= 1
		}
		sorted[j + 1] = cur
	}

	has_touching := false
	for i in 1 ..< sn {
		if sorted[i - 1].end == sorted[i].start &&
		   is_ascii_mixed_span(&sorted[i - 1]) && is_ascii_mixed_span(&sorted[i]) {
			has_touching = true
			break
		}
	}
	if !has_touching {
		for i in 0 ..< sn {
			out_spans[i] = sorted[i]
		}
		return sn, false
	}

	local_bm: Key_Boundary_Map
	use_bm := bm
	if use_bm == nil {
		if extracted, ok := extract_key_boundaries(s, s.settled_end); ok {
			local_bm = extracted
			use_bm = &local_bm
		}
	}

	out_n := 0
	for i in 0 ..< sn {
		cur := sorted[i]
		if out_n > 0 && out_spans[out_n - 1].end == cur.start &&
		   is_ascii_mixed_span(&out_spans[out_n - 1]) && is_ascii_mixed_span(&cur) &&
		   use_bm != nil {
			prev_s := out_spans[out_n - 1].start
			cur_e := cur.end
			blocked := false
			for c in s.constraints {
				if c.start < cur_e && prev_s < c.end {
					blocked = true
					break
				}
			}
			if !blocked && cur_e <= use_bm.n_runes &&
			   use_bm.bound_key[prev_s] >= 0 && use_bm.bound_key[cur_e] >= 0 {
				sbuf: [64]u8
				fbuf: [64]u8
				ss, fs, hv, ht, sok := extract_span_typed(s, use_bm, prev_s, cur_e, sbuf[:], fbuf[:], cur.has_trailing_pend)
				if sok && !hv && len(ss) > 0 && len(fs) <= MAX_MIXED_SPAN_KEYS {
					p := s.eng.number_pos if is_all_digits_surface(fs) else s.eng.unknown_pos
					merged := Mixed_Span{
						start             = prev_s,
						end               = cur_e,
						surf_len          = u8(len(ss)),
						lid               = p,
						rid               = p,
						romaji_complete   = !s.kana_mode && !span_has_incomplete_romaji(s, use_bm, prev_s, cur_e, ht),
						has_trailing_pend = ht,
					}
					copy(merged.surf_buf[:len(ss)], transmute([]u8)ss)
					out_spans[out_n - 1] = merged
					coalesced = true
					continue
				}
			}
		}
		out_spans[out_n] = cur
		out_n += 1
	}
	return out_n, coalesced
}

// Active raw kana reading of `s` (borrowed from `s.reading_buf`).
session_reading :: proc(s: ^Session) -> string {
	if s == nil {
		return ""
	}
	return active_reading(s)
}

// Build the KKC reading string for `model.Request`: when `s.decided_mixed_count > 0`,
// substitutes each decided mixed span's surface (e.g. `cpu`) in place of its raw kana
// runes (`そせな`) so KKC scores the surrounding Japanese without a false mismatch at the
// Latin span. When no decided mixed spans are active, returns `active_reading(s)` directly.
session_model_reading :: proc(s: ^Session, buf: []u8) -> string {
	if s == nil {
		return ""
	}
	rd := active_reading(s)
	if len(rd) == 0 || s.decided_mixed_count == 0 {
		return rd
	}
	// Collect valid non-overlapping spans verified against `s.typed`, sorted by start.
	bm, bm_ok := extract_key_boundaries(s, s.settled_end)
	bm_ptr: ^Key_Boundary_Map = &bm if bm_ok else nil
	spans: [MAX_DECIDED_MIXED]Mixed_Span
	sn := 0
	dec_n := min(s.decided_mixed_count, MAX_DECIDED_MIXED)
	dec_slice := s.decided_mixed[:dec_n]
	for i in 0 ..< dec_n {
		sp := s.decided_mixed[i]
		if session_mixed_span_matches_typed(s, bm_ptr, &sp, dec_slice) {
			spans[sn] = sp
			sn += 1
		}
	}
	if sn == 0 {
		return rd
	}
	for i := 1; i < sn; i += 1 {
		cur := spans[i]
		j := i - 1
		for j >= 0 && spans[j].start > cur.start {
			spans[j + 1] = spans[j]
			j -= 1
		}
		spans[j + 1] = cur
	}
	pos := 0
	cur_rune := u16(0)
	for i in 0 ..< sn {
		sp := spans[i]
		if sp.start < cur_rune {
			continue
		}
		if sp.start > cur_rune {
			b0 := int(s.rune_offs[cur_rune])
			b1 := int(s.rune_offs[sp.start])
			if b0 < 0 || b1 < b0 || b1 > len(rd) || pos + (b1 - b0) > len(buf) {
				return rd
			}
			copy(buf[pos:pos + (b1 - b0)], transmute([]u8)rd[b0:b1])
			pos += b1 - b0
		}
		slen := int(sp.surf_len)
		if pos + slen > len(buf) {
			return rd
		}
		copy(buf[pos:pos + slen], sp.surf_buf[:slen])
		pos += slen
		cur_rune = sp.end
	}
	if cur_rune < s.comp.reading {
		b0 := int(s.rune_offs[cur_rune])
		b1 := int(s.rune_offs[s.comp.reading])
		if b0 < 0 || b1 < b0 || b1 > len(rd) || pos + (b1 - b0) > len(buf) {
			return rd
		}
		copy(buf[pos:pos + (b1 - b0)], transmute([]u8)rd[b0:b1])
		pos += b1 - b0
	}
	return string(buf[:pos])
}

// Build a single Mixed_Sentence_Cand from an already-converted Candidate_Output `top` and
// normalized spans `eff_spans`.
@(private = "file")
build_mixed_cand_from_output :: proc(
	s: ^Session,
	top: ^Candidate_Output,
	eff_spans: []Mixed_Span,
	cheap_score: f32,
	allocator: runtime.Allocator,
) -> (cand: Mixed_Sentence_Cand, ok: bool, err: Error) {
	if s == nil || top == nil || len(top.segs) == 0 || len(eff_spans) == 0 || len(eff_spans) > MAX_MIXED_SPANS_PER_CAND {
		return {}, false, .None
	}
	segs_out, serr := make([dynamic]Session_Segment, 0, len(top.segs), allocator)
	if serr != .None {
		return {}, false, .Out_Of_Memory
	}
	published := false
	defer if !published {
		clear_session_segs(&segs_out, allocator)
		delete(segs_out)
	}

	for csg in top.segs {
		rc, rerr := strings.clone(csg.reading, allocator)
		if rerr != .None { return {}, false, .Out_Of_Memory }
		sc, scerr := strings.clone(csg.surface, allocator)
		if scerr != .None {
			delete(rc, allocator)
			return {}, false, .Out_Of_Memory
		}
		is_fixed := csg.end <= s.settled_end
		for c in s.constraints {
			if c.value != "" && c.start == csg.start && c.end == csg.end {
				is_fixed = true
				break
			}
		}
		if _, aerr := append(&segs_out, Session_Segment{
			start           = csg.start,
			end             = csg.end,
			reading         = rc,
			surface         = sc,
			first_lid       = csg.first_lid,
			last_rid        = csg.last_rid,
			has_proper_noun = csg.has_proper_noun,
			fixed           = is_fixed,
		}); aerr != .None {
			delete(rc, allocator)
			delete(sc, allocator)
			return {}, false, .Out_Of_Memory
		}
	}

	// Build full surface (including trailing pending bytes if active).
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	full_surf: string
	if pend_n > 0 {
		pend_str := string(s.kana_state.pending[:pend_n])
		comb, comb_err := strings.concatenate({top.surface, pend_str}, allocator)
		if comb_err != .None {
			return {}, false, .Out_Of_Memory
		}
		full_surf = comb
	} else {
		cl, cl_err := strings.clone(top.surface, allocator)
		if cl_err != .None {
			return {}, false, .Out_Of_Memory
		}
		full_surf = cl
	}

	all_rc := true
	for sp, si in eff_spans {
		cand.spans[si] = sp
		if !sp.romaji_complete {
			all_rc = false
		}
	}
	cand.surface = full_surf
	cand.span_count = len(eff_spans)
	cand.segs = segs_out
	cand.cheap_score = cheap_score
	cand.romaji_complete = all_rc
	published = true
	return cand, true, .None
}

// Build a single Mixed_Sentence_Cand from a fixed list of typed spans using `convert` with
// constraints so the Japanese on BOTH sides of every typed span converts in its exact noun context.
// Preserves non-overlapping model-refined Japanese segments from `s.display_segs` when present so
// mixed candidates are not downgraded to dictionary top-1 homophones.
@(private = "package")
build_mixed_cand_from_spans :: proc(
	s: ^Session,
	spans: []Mixed_Span,
	cheap_score: f32,
	allocator: runtime.Allocator,
	bm: ^Key_Boundary_Map = nil,
) -> (cand: Mixed_Sentence_Cand, ok: bool, err: Error) {
	if s == nil || s.eng == nil || len(spans) == 0 || len(spans) > MAX_MIXED_SPANS_PER_CAND {
		return {}, false, .None
	}
	rd := active_reading(s)
	if len(rd) == 0 {
		return {}, false, .None
	}

	norm_buf: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
	norm_n, _ := normalize_mixed_spans(s, bm, spans, norm_buf[:])
	if norm_n == 0 {
		return {}, false, .None
	}
	eff_spans := norm_buf[:norm_n]

	// Combine existing hard constraints (settled / user-pinned) with `eff_spans`.
	cs_buf: [segs.MAX_SEGMENTS]Constraint
	cs_n := 0
	for c in s.constraints {
		if cs_n >= len(cs_buf) do break
		cs_buf[cs_n] = c
		cs_n += 1
	}
	for &sp in eff_spans {
		if sp.start >= sp.end || sp.end > s.comp.reading || sp.surf_len == 0 {
			return {}, false, .None
		}
		for j in 0 ..< cs_n {
			if cs_buf[j].start < sp.end && sp.start < cs_buf[j].end {
				return {}, false, .None
			}
		}
		if cs_n >= len(cs_buf) {
			return {}, false, .None
		}
		cs_buf[cs_n] = Constraint{
			start = sp.start,
			end   = sp.end,
			value = string(sp.surf_buf[:sp.surf_len]),
			lid   = sp.lid,
			rid   = sp.rid,
		}
		cs_n += 1
	}

	// Preserve non-overlapping model-refined Japanese segments from `s.display_segs` when Round 1
	// has already ranked the sentence, so mixed candidates inherit model-chosen homophones instead
	// of blindly reverting to dictionary top-1.
	base_cs_n := cs_n
	if s.comp.has_result && len(s.display_segs) > 0 && display_segs_valid(s, s.display_segs[:]) {
		for sg in s.display_segs {
			if cs_n >= len(cs_buf) do break
			if sg.start >= sg.end || sg.end > s.comp.reading || len(sg.surface) == 0 {
				continue
			}
			overlap := false
			for j in 0 ..< cs_n {
				if cs_buf[j].start < sg.end && sg.start < cs_buf[j].end {
					overlap = true
					break
				}
			}
			if overlap {
				continue
			}
			cs_buf[cs_n] = Constraint{
				start           = sg.start,
				end             = sg.end,
				value           = sg.surface,
				lid             = sg.first_lid,
				rid             = sg.last_rid,
				has_proper_noun = sg.has_proper_noun,
			}
			cs_n += 1
		}
	}

	cres, cerr := convert(s.eng, rd, cs_buf[:cs_n], s.bos_rid, 1, false, allocator)
	if cerr != .None {
		return {}, false, cerr
	}
	if (len(cres.candidates) == 0 || len(cres.candidates[0].segs) == 0) && cs_n > base_cs_n {
		free_convert_result(&cres, allocator)
		cres, cerr = convert(s.eng, rd, cs_buf[:base_cs_n], s.bos_rid, 1, false, allocator)
		if cerr != .None {
			return {}, false, cerr
		}
	}
	defer free_convert_result(&cres, allocator)
	if len(cres.candidates) == 0 || len(cres.candidates[0].segs) == 0 {
		return {}, false, .None
	}

	return build_mixed_cand_from_output(s, &cres.candidates[0], eff_spans, cheap_score, allocator)
}

@(private = "file")
MAX_SEEN_SPAN_SETS :: 48

@(private = "file")
Mixed_Span_Cache :: struct {
	spans: [MAX_SEEN_SPAN_SETS][MAX_MIXED_SPANS_PER_CAND]Mixed_Span,
	lens:  [MAX_SEEN_SPAN_SETS]u8,
	count: int,
}

@(private = "file")
span_cache_record :: proc(cache: ^Mixed_Span_Cache, spans: []Mixed_Span) -> bool {
	if cache == nil || len(spans) == 0 || len(spans) > MAX_MIXED_SPANS_PER_CAND {
		return false
	}
	for i in 0 ..< cache.count {
		if int(cache.lens[i]) == len(spans) && mixed_cand_spans_equal(cache.spans[i][:cache.lens[i]], spans) {
			return false
		}
	}
	if cache.count < MAX_SEEN_SPAN_SETS {
		idx := cache.count
		cache.lens[idx] = u8(len(spans))
		for sp, si in spans {
			cache.spans[idx][si] = sp
		}
		cache.count += 1
	}
	return true
}

@(private = "file")
span_cache_remove :: proc(cache: ^Mixed_Span_Cache, spans: []Mixed_Span) {
	if cache == nil || len(spans) == 0 {
		return
	}
	for i := 0; i < cache.count; i += 1 {
		if int(cache.lens[i]) == len(spans) && mixed_cand_spans_equal(cache.spans[i][:cache.lens[i]], spans) {
			last := cache.count - 1
			if i != last {
				cache.spans[i] = cache.spans[last]
				cache.lens[i] = cache.lens[last]
			}
			cache.count -= 1
			return
		}
	}
}

@(private = "file")
span_set_in_candidates :: proc(set: ^Mixed_Candidate_Set, spans: []Mixed_Span) -> bool {
	if set == nil || len(spans) == 0 {
		return false
	}
	for i in 0 ..< set.count {
		if set.cands[i].span_count == len(spans) && mixed_cand_spans_equal(set.cands[i].spans[:set.cands[i].span_count], spans) {
			return true
		}
	}
	return false
}

// If `spans` is already present in `set`, upgrade its `cheap_score` / protection in-place
// without running `convert()` so a confirmed lattice candidate in slots 2..5 is never evicted
// by a weaker expansion.
@(private = "file")
promote_existing_span_set :: proc(
	set: ^Mixed_Candidate_Set,
	prot: ^[MAX_MIXED_SPAN_CANDS]bool,
	spans: []Mixed_Span,
	gscore: f32,
	mark_protected: bool,
) -> bool {
	if set == nil || len(spans) == 0 {
		return false
	}
	for i in 0 ..< set.count {
		if set.cands[i].span_count == len(spans) && mixed_cand_spans_equal(set.cands[i].spans[:set.cands[i].span_count], spans) {
			if gscore > set.cands[i].cheap_score {
				set.cands[i].cheap_score = gscore
			}
			if mark_protected {
				prot[i] = true
			}
			return true
		}
	}
	return false
}

// Build a Mixed_Sentence_Cand directly from an already-optimal mixed-lattice A* candidate `lc`
// without running an extra `convert()`, splitting any segment where `segs.split_path` merged a
// typed span with a following particle so every typed span stays its own segment (Point 6).
@(private = "file")
build_mixed_cand_direct_from_lattice :: proc(
	s: ^Session,
	lc: ^Candidate_Output,
	spans: []Mixed_Span,
	cheap_score: f32,
	allocator: runtime.Allocator,
) -> (cand: Mixed_Sentence_Cand, ok: bool, err: Error) {
	if s == nil || lc == nil || len(lc.segs) == 0 || len(spans) == 0 || len(spans) > MAX_MIXED_SPANS_PER_CAND {
		return {}, false, .None
	}
	rd := active_reading(s)
	// First verify every span cleanly starts on a segment start in `lc.segs` and is either the
	// entire segment or a clean surface prefix with no other span overlapping the remainder.
	for &sp, si in spans {
		matched := false
		sp_surf := string(sp.surf_buf[:sp.surf_len])
		for csg in lc.segs {
			if csg.start == sp.start {
				if csg.end == sp.end && csg.surface == sp_surf {
					matched = true
				} else if csg.end > sp.end && len(csg.surface) > len(sp_surf) && strings.has_prefix(csg.surface, sp_surf) {
					overlap := false
					for o_sp, oi in spans {
						if oi != si && o_sp.start < csg.end && sp.end < o_sp.end {
							overlap = true
							break
						}
					}
					if !overlap {
						matched = true
					}
				}
				break
			}
		}
		if !matched {
			return {}, false, .None
		}
	}

	segs_out, serr := make([dynamic]Session_Segment, 0, len(lc.segs) + len(spans), allocator)
	if serr != .None {
		return {}, false, .Out_Of_Memory
	}
	published := false
	defer if !published {
		clear_session_segs(&segs_out, allocator)
		delete(segs_out)
	}

	for csg in lc.segs {
		split_sp: ^Mixed_Span = nil
		for &sp in spans {
			if sp.start == csg.start && sp.end < csg.end {
				split_sp = &sp
				break
			}
		}
		if split_sp != nil {
			sp := split_sp^
			sp_surf := string(sp.surf_buf[:sp.surf_len])
			b0 := int(s.rune_offs[sp.start])
			b1 := int(s.rune_offs[sp.end])
			b2 := int(s.rune_offs[csg.end])
			if b0 < 0 || b1 <= b0 || b2 <= b1 || b2 > len(rd) {
				return {}, false, .None
			}
			rc1, rerr1 := strings.clone(rd[b0:b1], allocator)
			if rerr1 != .None { return {}, false, .Out_Of_Memory }
			sc1, serr1 := strings.clone(sp_surf, allocator)
			if serr1 != .None {
				delete(rc1, allocator)
				return {}, false, .Out_Of_Memory
			}
			if _, aerr := append(&segs_out, Session_Segment{
				start           = sp.start,
				end             = sp.end,
				reading         = rc1,
				surface         = sc1,
				first_lid       = sp.lid,
				last_rid        = sp.rid,
				has_proper_noun = false,
				fixed           = sp.end <= s.settled_end,
			}); aerr != .None {
				delete(rc1, allocator)
				delete(sc1, allocator)
				return {}, false, .Out_Of_Memory
			}

			// Look up first_lid for the split-off trailing Japanese segment from lc.path if available.
			tail_lid: u16 = 0
			if s.eng != nil {
				for pi in 0 ..< int(lc.path_len) {
					nid := lc.path[pi]
					if nid < s.eng.node_count && s.eng.nodes[nid].start == sp.end {
						tail_lid = s.eng.nodes[nid].lid
						break
					}
				}
			}
			rc2, rerr2 := strings.clone(rd[b1:b2], allocator)
			if rerr2 != .None { return {}, false, .Out_Of_Memory }
			sc2, serr2 := strings.clone(csg.surface[len(sp_surf):], allocator)
			if serr2 != .None {
				delete(rc2, allocator)
				return {}, false, .Out_Of_Memory
			}
			if _, aerr := append(&segs_out, Session_Segment{
				start           = sp.end,
				end             = csg.end,
				reading         = rc2,
				surface         = sc2,
				first_lid       = tail_lid,
				last_rid        = csg.last_rid,
				has_proper_noun = csg.has_proper_noun,
				fixed           = csg.end <= s.settled_end,
			}); aerr != .None {
				delete(rc2, allocator)
				delete(sc2, allocator)
				return {}, false, .Out_Of_Memory
			}
		} else {
			rc, rerr := strings.clone(csg.reading, allocator)
			if rerr != .None { return {}, false, .Out_Of_Memory }
			sc, scerr := strings.clone(csg.surface, allocator)
			if scerr != .None {
				delete(rc, allocator)
				return {}, false, .Out_Of_Memory
			}
			is_fixed := csg.end <= s.settled_end
			for c in s.constraints {
				if c.value != "" && c.start == csg.start && c.end == csg.end {
					is_fixed = true
					break
				}
			}
			if _, aerr := append(&segs_out, Session_Segment{
				start           = csg.start,
				end             = csg.end,
				reading         = rc,
				surface         = sc,
				first_lid       = csg.first_lid,
				last_rid        = csg.last_rid,
				has_proper_noun = csg.has_proper_noun,
				fixed           = is_fixed,
			}); aerr != .None {
				delete(rc, allocator)
				delete(sc, allocator)
				return {}, false, .Out_Of_Memory
			}
		}
	}

	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	full_surf: string
	if pend_n > 0 {
		pend_str := string(s.kana_state.pending[:pend_n])
		comb, comb_err := strings.concatenate({lc.surface, pend_str}, allocator)
		if comb_err != .None { return {}, false, .Out_Of_Memory }
		full_surf = comb
	} else {
		cl, cl_err := strings.clone(lc.surface, allocator)
		if cl_err != .None { return {}, false, .Out_Of_Memory }
		full_surf = cl
	}

	all_rc := true
	for sp, si in spans {
		cand.spans[si] = sp
		if !sp.romaji_complete {
			all_rc = false
		}
	}
	cand.surface = full_surf
	cand.span_count = len(spans)
	cand.segs = segs_out
	cand.cheap_score = cheap_score
	cand.romaji_complete = all_rc
	published = true
	return cand, true, .None
}

// Extract spans and session segments from one mixed-lattice A* candidate, coalescing any adjacent
// contiguous typed edges (`prev.end == cur.start`) within `MAX_MIXED_SPAN_KEYS` so a single typed
// word is never cut across two segments (Point 6 & Point 4 alt@2).
@(private = "file")
extract_mixed_cand_from_lattice_cand :: proc(
	s: ^Session,
	bm: ^Key_Boundary_Map,
	lc: ^Candidate_Output,
	node_to_edge: []i16,
	typed_edges: []Typed_Lattice_Edge,
	seen_spans: ^Mixed_Span_Cache,
	cheap_score: f32,
	allocator: runtime.Allocator,
) -> (cand: Mixed_Sentence_Cand, ok: bool, err: Error) {
	if lc == nil || lc.path_len == 0 || len(lc.segs) == 0 {
		return {}, false, .None
	}
	raw_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
	raw_n := 0
	for pi in 0 ..< int(lc.path_len) {
		nid := lc.path[pi]
		if int(nid) >= len(node_to_edge) {
			continue
		}
		ei := node_to_edge[nid]
		if ei < 0 || int(ei) >= len(typed_edges) {
			continue
		}
		te := typed_edges[ei]
		if raw_n >= MAX_MIXED_SPANS_PER_CAND {
			return {}, false, .None
		}
		sp := Mixed_Span{
			start             = te.start,
			end               = te.end,
			surf_len          = te.surf_len,
			lid               = te.lid,
			rid               = te.rid,
			romaji_complete   = te.romaji_complete,
			has_trailing_pend = te.has_trailing_pend,
		}
		copy(sp.surf_buf[:te.surf_len], te.surf_buf[:te.surf_len])
		raw_spans[raw_n] = sp
		raw_n += 1
	}
	if raw_n == 0 {
		return {}, false, .None
	}
	spans_buf: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
	span_n, coalesced := normalize_mixed_spans(s, bm, raw_spans[:raw_n], spans_buf[:])
	if span_n == 0 {
		return {}, false, .None
	}
	if seen_spans != nil && !span_cache_record(seen_spans, spans_buf[:span_n]) {
		return {}, false, .None
	}
	if !coalesced && !s.comp.has_result {
		dcand, dok, derr := build_mixed_cand_direct_from_lattice(s, lc, spans_buf[:span_n], cheap_score, allocator)
		if derr != .None {
			return {}, false, derr
		}
		if dok {
			return dcand, true, .None
		}
	}
	// Coalesced, non-aligned, or model-refined session: rebuild cleanly through `build_mixed_cand_from_spans`
	// so non-overlapping model-refined Japanese segments are preserved.
	return build_mixed_cand_from_spans(s, spans_buf[:span_n], cheap_score, allocator, bm)
}

@(private = "file")
mixed_cand_spans_equal :: proc(a: []Mixed_Span, b: []Mixed_Span) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i].start != b[i].start || a[i].end != b[i].end || a[i].surf_len != b[i].surf_len {
			return false
		}
		if string(a[i].surf_buf[:a[i].surf_len]) != string(b[i].surf_buf[:b[i].surf_len]) {
			return false
		}
	}
	return true
}

@(private = "package")
append_mixed_cand_unique :: proc(
	set: ^Mixed_Candidate_Set,
	cand: ^Mixed_Sentence_Cand,
	replace_last_if_full := false,
) -> (idx: int, added: bool) {
	if len(cand.surface) == 0 || cand.surface == set.jp_surface {
		return -1, false
	}
	for i in 0 ..< set.count {
		if set.cands[i].surface == cand.surface {
			// Prefer fewer spans (merged single-segment word) over a fragmented multi-span duplicate.
			if cand.span_count > 0 && cand.span_count < set.cands[i].span_count {
				best_sc := max(set.cands[i].cheap_score, cand.cheap_score)
				free_single_mixed_cand(&set.cands[i], set.allocator)
				set.cands[i] = cand^
				set.cands[i].cheap_score = best_sc
				cand^ = {}
				return i, true
			}
			return i, false
		}
	}
	if set.count < MAX_MIXED_SPAN_CANDS {
		idx = set.count
		set.cands[idx] = cand^
		cand^ = {}
		set.count += 1
		return idx, true
	}
	if replace_last_if_full && set.count == MAX_MIXED_SPAN_CANDS {
		// Replace the last slot (unless it is `prev_decided_idx`, in which case replace second-to-last).
		slot := MAX_MIXED_SPAN_CANDS - 1
		if slot == set.prev_decided_idx && slot > 0 {
			slot -= 1
		}
		if len(set.cands[slot].surface) > 0 {
			delete(set.cands[slot].surface, set.allocator)
		}
		clear_session_segs(&set.cands[slot].segs, set.allocator)
		delete(set.cands[slot].segs)
		set.cands[slot] = cand^
		cand^ = {}
		return slot, true
	}
	return -1, false
}

@(private = "package")
free_single_mixed_cand :: proc(c: ^Mixed_Sentence_Cand, allocator: runtime.Allocator) {
	if len(c.surface) > 0 {
		delete(c.surface, allocator)
	}
	clear_session_segs(&c.segs, allocator)
	delete(c.segs)
	c^ = {}
}

// Compute the maximal unbroken non-voiced word-character span `[r_start, r_end)` containing `[a, b)`.
@(private = "file")
maximal_unbroken_span :: proc(s: ^Session, bm: ^Key_Boundary_Map, a: u16, b: u16) -> (u16, u16) {
	cur_s := a
	cur_e := b
	// Expand left while previous rune has a valid boundary, is not voiced, and its keys are word chars.
	for cur_s > bm.tail_start {
		prev := cur_s - 1
		for prev > bm.tail_start && bm.bound_key[prev] < 0 {
			prev -= 1
		}
		if bm.bound_key[prev] < 0 {
			break
		}
		if bm.voiced_rune[prev] {
			break
		}
		// Never cross a hard user/settled constraint.
		blocked := false
		for c in s.constraints {
			if c.start < cur_s && prev < c.end {
				blocked = true
				break
			}
		}
		if blocked {
			break
		}
		k0 := int(bm.bound_key[prev])
		k1 := int(bm.bound_key[cur_s])
		if k0 < 0 || k1 <= k0 {
			break
		}
		ok_keys := true
		for ki in k0 ..< k1 {
			e := s.typed.entries[ki]
			if e.is_voicing || !is_mixed_word_char(e.latin) {
				ok_keys = false
				break
			}
		}
		if !ok_keys {
			break
		}
		cur_s = prev
	}
	// Expand right similarly, stopping before voiced kana (が/で/ど/ば/ぱ).
	for cur_e < bm.n_runes {
		next := cur_e + 1
		for next < bm.n_runes && bm.bound_key[next] < 0 {
			next += 1
		}
		if bm.bound_key[next] < 0 {
			break
		}
		if bm.voiced_rune[next - 1] {
			break
		}
		blocked := false
		for c in s.constraints {
			if c.start < next && cur_e < c.end {
				blocked = true
				break
			}
		}
		if blocked {
			break
		}
		k0 := int(bm.bound_key[cur_e])
		k1 := int(bm.bound_key[next])
		if k0 < 0 || k1 <= k0 {
			break
		}
		ok_keys := true
		for ki in k0 ..< k1 {
			e := s.typed.entries[ki]
			if e.is_voicing || !is_mixed_word_char(e.latin) {
				ok_keys = false
				break
			}
		}
		if !ok_keys {
			break
		}
		if int(bm.bound_key[next] - bm.bound_key[cur_s]) > MAX_MIXED_SPAN_KEYS {
			break
		}
		cur_e = next
	}
	return cur_s, cur_e
}

// Build up to `MAX_MIXED_CANDS` (6) whole-sentence mixed candidates for `s` via the mixed
// lattice + cheap evidence. Sets `set.skipped = true` and does zero mixed-lattice work when
// Japanese is good everywhere (Point 7).
build_mixed_candidates :: proc(
	s: ^Session, allocator := context.allocator, regular := true,
) -> (Mixed_Candidate_Set, Error) {
	set := Mixed_Candidate_Set{allocator = allocator}
	if regular {
		head, err := build_regular_mixed_candidates(s, allocator)
		if err != .None do return {}, err
		set = head
		set.allocator = allocator
	}
	if err := append_bracket_readings(s, &set, allocator); err != .None {
		free_mixed_candidate_set(&set)
		return {}, err
	}
	return set, .None
}

@(private = "file")
build_regular_mixed_candidates :: proc(
	s: ^Session,
	allocator := context.allocator,
) -> (set: Mixed_Candidate_Set, err: Error) {
	if s == nil || s.eng == nil || !dict_loaded(s.eng.dict) || s.comp.reading < 2 ||
	   s.comp.secure || s.comp.pending_insert > 0 || s.english.suppress_auto {
		set.skipped = true
		return set, .None
	}
	// Do not run mixed detection while pending romaji has 0 emitted reading.
	if s.kana_mode && s.kana_state.pending_len > 0 {
		set.skipped = true
		return set, .None
	}

	bm, bm_ok := extract_key_boundaries(s, s.settled_end)
	if !bm_ok {
		set.skipped = true
		return set, .None
	}

	rd := active_reading(s)
	// 1. Obtain the pure-Japanese baseline (respecting only hard `s.constraints`, NOT `s.decided_mixed`)
	//    and its exact per-rune Viterbi cost profile. Reuse `s.eng`'s live Japanese lattice when
	//    it already matches `rd` with no active `decided_mixed` spans (avoids an extra `convert()`).
	jp_res: Convert_Result
	owns_jp_res := false
	defer if owns_jp_res {
		free_convert_result(&jp_res, allocator)
	}
	jp_top: ^Candidate_Output = nil
	if s.decided_mixed_count == 0 && session_lattice_matches(s, rd) &&
	   len(s.last_cands) > 0 && len(s.last_cands[0].segs) > 0 {
		jp_top = &s.last_cands[0]
	} else {
		cres, jerr := convert(s.eng, rd, s.constraints[:], s.bos_rid, 1, false, allocator)
		if jerr != .None {
			return {}, jerr
		}
		jp_res = cres
		owns_jp_res = true
		if len(jp_res.candidates) == 0 || len(jp_res.candidates[0].segs) == 0 {
			set.skipped = true
			return set, .None
		}
		jp_top = &jp_res.candidates[0]
	}

	prof := compute_jp_cost_profile(s.eng, jp_top, s.comp.reading)

	// 2. Scan all valid key-boundary spans [a, b) in [tail_start, comp.reading] with cheap evidence.
	bounds: [int(compose.MAX_READING) + 1]u16
	nb := 0
	for r := bm.tail_start; r <= bm.n_runes; r += 1 {
		if bm.bound_key[r] >= 0 {
			bounds[nb] = r
			nb += 1
		}
	}
	if nb < 2 && s.decided_mixed_count == 0 {
		set.skipped = true
		return set, .None
	}

	any_skip_trigger := s.decided_mixed_count > 0
	top_evals: [MAX_MIXED_TYPED_EDGES]Span_Eval
	n_evals := 0

	insert_eval :: proc(arr: ^[MAX_MIXED_TYPED_EDGES]Span_Eval, cnt: ^int, item: Span_Eval) {
		// Deduplicate by (start, end, has_trailing_pend).
		for i in 0 ..< cnt^ {
			if arr[i].start == item.start && arr[i].end == item.end && arr[i].has_trailing_pend == item.has_trailing_pend {
				if item.evidence > arr[i].evidence {
					arr[i] = item
				}
				return
			}
		}
		if cnt^ < MAX_MIXED_TYPED_EDGES {
			arr[cnt^] = item
			cnt^ += 1
		} else {
			worst := 0
			for i in 1 ..< cnt^ {
				if arr[i].evidence < arr[worst].evidence {
					worst = i
				}
			}
			if item.evidence > arr[worst].evidence {
				arr[worst] = item
			}
		}
	}

	for bi in 0 ..< nb {
		a := bounds[bi]
		for bj := bi + 1; bj < nb; bj += 1 {
			b := bounds[bj]
			// Check key count bound early.
			k_diff := int(bm.bound_key[b] - bm.bound_key[a])
			if b == bm.n_runes && bm.trailing_pend_keys > 0 {
				k_diff += bm.trailing_pend_keys
			}
			if k_diff < MIN_MIXED_SPAN_KEYS {
				continue
			}
			if k_diff > MAX_MIXED_SPAN_KEYS {
				break
			}
			// Never cross a hard constraint.
			blocked := false
			for c in s.constraints {
				if c.start < b && a < c.end {
					blocked = true
					break
				}
			}
			if blocked {
				continue
			}
			use_trail := (b == bm.n_runes && bm.trailing_pend_keys > 0)
			if ev, eok := evaluate_typed_span(s, &bm, &prof, a, b, use_trail); eok {
				if ev.passes_skip {
					any_skip_trigger = true
					insert_eval(&top_evals, &n_evals, ev)
				}
			}
		}
	}

	// Skip gate (Point 7): Japanese is good everywhere!
	if !any_skip_trigger || (n_evals == 0 && s.decided_mixed_count == 0) {
		set.skipped = true
		return set, .None
	}

	// Also add particle-boundary neighbors [a, b-1) and [a, b+1) for the top spans so
	// particle boundaries are always compared in the lattice, not guessed (Point 3).
	base_evals := n_evals
	for i in 0 ..< base_evals {
		ev := top_evals[i]
		// Neighbor shorter by 1 rune when last rune is a particle key (`threads` -> `thread` + `と`).
		if ev.end > ev.start + 1 && is_ambiguous_particle_key_rune(bm.runes[ev.end - 1]) && bm.bound_key[ev.end - 1] >= 0 {
			if n_ev, nok := evaluate_typed_span(s, &bm, &prof, ev.start, ev.end - 1, false); nok {
				n_ev.evidence = max(n_ev.evidence, ev.evidence - 0.5)
				insert_eval(&top_evals, &n_evals, n_ev)
			}
		}
		// Neighbor longer by 1 rune when next rune is an unvoiced particle key (`thread` + `と` -> `threads`).
		if ev.end < bm.n_runes && !bm.voiced_rune[ev.end] && is_ambiguous_particle_key_rune(bm.runes[ev.end]) && bm.bound_key[ev.end + 1] >= 0 {
			use_trail := (ev.end + 1 == bm.n_runes && bm.trailing_pend_keys > 0)
			if n_ev, nok := evaluate_typed_span(s, &bm, &prof, ev.start, ev.end + 1, use_trail); nok {
				n_ev.evidence = max(n_ev.evidence, ev.evidence - 0.5)
				insert_eval(&top_evals, &n_evals, n_ev)
			}
		}
	}

	// Allocate output `set` now that we know we are not skipping.
	set.allocator = allocator
	set.prev_decided_idx = -1
	published := false
	defer if !published {
		free_mixed_candidate_set(&set)
	}

	// Populate pure-Japanese baseline `jp_surface` and `jp_segs`.
	// Note: if current `s.display_segs` was already refined by Round 1 (and has no decided_mixed),
	// prefer the model-refined Japanese `s.display_segs` as the Japanese baseline so we compare
	// mixed candidates against the best Japanese (not just dictionary top-1)!
	use_display_as_jp := s.decided_mixed_count == 0 && len(s.display_segs) > 0 && display_segs_valid(s, s.display_segs[:])
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	pend_str := string(s.kana_state.pending[:pend_n]) if pend_n > 0 else ""

	if use_display_as_jp {
		sb, berr := strings.builder_make(0, len(rd) + pend_n + 16, allocator)
		if berr != .None { return {}, .Out_Of_Memory }
		defer strings.builder_destroy(&sb)
		jsegs, jserr := clone_segs_slice(s.display_segs[:], allocator)
		if jserr != .None { return {}, .Out_Of_Memory }
		set.jp_segs = jsegs
		for sg in set.jp_segs {
			strings.write_string(&sb, sg.surface)
		}
		if pend_n > 0 {
			strings.write_string(&sb, pend_str)
		}
		jstr, jclerr := strings.clone(strings.to_string(sb), allocator)
		if jclerr != .None { return {}, .Out_Of_Memory }
		set.jp_surface = jstr
	} else {
		jsegs, jserr := make([dynamic]Session_Segment, 0, len(jp_top.segs), allocator)
		if jserr != .None { return {}, .Out_Of_Memory }
		set.jp_segs = jsegs
		for csg in jp_top.segs {
			rc, rerr := strings.clone(csg.reading, allocator)
			if rerr != .None { return {}, .Out_Of_Memory }
			sc, scerr := strings.clone(csg.surface, allocator)
			if scerr != .None {
				delete(rc, allocator)
				return {}, .Out_Of_Memory
			}
			if _, aerr := append(&set.jp_segs, Session_Segment{
				start           = csg.start,
				end             = csg.end,
				reading         = rc,
				surface         = sc,
				first_lid       = csg.first_lid,
				last_rid        = csg.last_rid,
				has_proper_noun = csg.has_proper_noun,
				fixed           = csg.end <= s.settled_end,
			}); aerr != .None {
				delete(rc, allocator)
				delete(sc, allocator)
				return {}, .Out_Of_Memory
			}
		}
		if pend_n > 0 {
			comb, comb_err := strings.concatenate({jp_top.surface, pend_str}, allocator)
			if comb_err != .None { return {}, .Out_Of_Memory }
			set.jp_surface = comb
		} else {
			cl, cl_err := strings.clone(jp_top.surface, allocator)
			if cl_err != .None { return {}, .Out_Of_Memory }
			set.jp_surface = cl
		}
	}

	// Guarantee #4: If the session already has active `decided_mixed` spans, include the
	// continuation candidate keeping them intact FIRST (Point 5).
	seen_spans: Mixed_Span_Cache
	if s.decided_mixed_count > 0 {
		set.has_prev_decided = true
		active_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
		an := 0
		for i in 0 ..< min(s.decided_mixed_count, MAX_MIXED_SPANS_PER_CAND) {
			sp := s.decided_mixed[i]
			if sp.start >= s.settled_end && sp.end <= s.comp.reading && sp.surf_len > 0 {
				active_spans[an] = sp
				an += 1
			}
		}
		if an > 0 {
			_ = span_cache_record(&seen_spans, active_spans[:an])
			mc, mok, merr := build_mixed_cand_from_spans(s, active_spans[:an], 100.0, allocator)
			if merr != .None { return {}, merr }
			if mok {
				idx, added := append_mixed_cand_unique(&set, &mc)
				if added {
					set.prev_decided_idx = idx
				} else {
					free_single_mixed_cand(&mc, allocator)
				}
			}
		}
	}

	// 3. Build typed edges for the mixed lattice (sorted by descending cheap evidence).
	for i := 1; i < n_evals; i += 1 {
		cur := top_evals[i]
		j := i - 1
		for j >= 0 && top_evals[j].evidence < cur.evidence {
			top_evals[j + 1] = top_evals[j]
			j -= 1
		}
		top_evals[j + 1] = cur
	}

	edges: [MAX_MIXED_TYPED_EDGES]Typed_Lattice_Edge
	n_edges := 0
	for i in 0 ..< n_evals {
		ev := top_evals[i]
		p := s.eng.number_pos if ev.all_digits else s.eng.unknown_pos
		te := Typed_Lattice_Edge{
			start             = ev.start,
			end               = ev.end,
			surf_len          = ev.surf_len,
			full_len          = ev.full_len,
			lid               = p,
			rid               = p,
			wcost             = ev.wcost,
			romaji_complete   = ev.romaji_complete,
			has_trailing_pend = ev.has_trailing_pend,
		}
		copy(te.surf_buf[:ev.surf_len], ev.surf_buf[:ev.surf_len])
		copy(te.full_buf[:ev.full_len], ev.full_buf[:ev.full_len])
		edges[n_edges] = te
		n_edges += 1
	}

	if n_edges > 0 {
		node_to_edge_buf: [lattice.MAX_NODES]i16
		lcands, lerr := convert_with_typed_edges(
			s.eng, rd, s.constraints[:], edges[:n_edges], s.bos_rid, 10, node_to_edge_buf[:], allocator,
		)
		if lerr != .None {
			return {}, lerr
		}
		defer {
			for &c in lcands {
				free_candidate_output(&c, allocator)
			}
			if lcands != nil { delete(lcands, allocator) }
		}
		lat_rank := 0
		for &lc in lcands {
			if set.count >= MAX_MIXED_SPAN_CANDS {
				break
			}
			lat_score := f32(20.0) - f32(lat_rank) * 1.5
			mc, mok, merr := extract_mixed_cand_from_lattice_cand(
				s, &bm, &lc, node_to_edge_buf[:], edges[:n_edges], &seen_spans, lat_score, allocator,
			)
			if merr != .None { return {}, merr }
			if mok {
				_, added := append_mixed_cand_unique(&set, &mc)
				if added {
					lat_rank += 1
				} else {
					free_single_mixed_cand(&mc, allocator)
				}
			}
		}
	}

	// If lattice paths did not fill all 6 slots (or missed a high-evidence single span because its
	// Japanese competitor had slightly lower dictionary cost), directly synthesize top single spans!
	for i in 0 ..< min(n_evals, 6) {
		if set.count >= MAX_MIXED_SPAN_CANDS {
			break
		}
		ev := top_evals[i]
		p := s.eng.number_pos if ev.all_digits else s.eng.unknown_pos
		sp := Mixed_Span{
			start             = ev.start,
			end               = ev.end,
			surf_len          = ev.surf_len,
			lid               = p,
			rid               = p,
			romaji_complete   = ev.romaji_complete,
			has_trailing_pend = ev.has_trailing_pend,
		}
		copy(sp.surf_buf[:ev.surf_len], ev.surf_buf[:ev.surf_len])
		if !span_cache_record(&seen_spans, {sp}) {
			continue
		}
		mc, mok, merr := build_mixed_cand_from_spans(s, {sp}, min(ev.evidence, MIXED_DIRECT_SYNTH_MAX_SCORE), allocator)
		if merr != .None { return {}, merr }
		if mok {
			_, added := append_mixed_cand_unique(&set, &mc)
			if !added {
				free_single_mixed_cand(&mc, allocator)
			}
		}
	}

	// Guarantee #1 (Particle boundary pair), #2 (Whole unbroken run pair), #2b (Auxiliary / internal
	// particle split), #2c (Romaji consonant+wo recovery), #2d (Romaji n+ni/no recovery):
	// Rank replacement slots by `cheap_score` instead of blindly clobbering slot 2, so valid
	// full-word candidates in slots 0..2 are never overwritten by worse expansions.
	guaranteed_protected: [MAX_MIXED_SPAN_CANDS]bool

	find_replace_slot :: proc(set: ^Mixed_Candidate_Set, prot: ^[MAX_MIXED_SPAN_CANDS]bool, proposed_score: f32) -> int {
		if set.count < MAX_MIXED_SPAN_CANDS {
			return set.count
		}
		best_slot := -1
		worst_sc := proposed_score
		for i in 2 ..< MAX_MIXED_SPAN_CANDS {
			if i == set.prev_decided_idx || prot[i] {
				continue
			}
			if set.cands[i].cheap_score < worst_sc {
				worst_sc = set.cands[i].cheap_score
				best_slot = i
			}
		}
		return best_slot
	}

	add_guaranteed :: proc(
		set: ^Mixed_Candidate_Set,
		cand: ^Mixed_Sentence_Cand,
		prot: ^[MAX_MIXED_SPAN_CANDS]bool,
		seen_spans: ^Mixed_Span_Cache,
		mark_protected := false,
	) {
		if len(cand.surface) == 0 || cand.surface == set.jp_surface {
			free_single_mixed_cand(cand, set.allocator)
			return
		}
		for i in 0 ..< set.count {
			if set.cands[i].surface == cand.surface {
				if cand.cheap_score > set.cands[i].cheap_score {
					set.cands[i].cheap_score = cand.cheap_score
				}
				if mark_protected {
					prot[i] = true
				}
				if cand.span_count > 0 && cand.span_count < set.cands[i].span_count {
					best_sc := max(set.cands[i].cheap_score, cand.cheap_score)
					span_cache_remove(seen_spans, set.cands[i].spans[:set.cands[i].span_count])
					free_single_mixed_cand(&set.cands[i], set.allocator)
					set.cands[i] = cand^
					set.cands[i].cheap_score = best_sc
					cand^ = {}
					return
				}
				free_single_mixed_cand(cand, set.allocator)
				return
			}
		}
		if set.count < MAX_MIXED_SPAN_CANDS {
			idx := set.count
			set.cands[idx] = cand^
			cand^ = {}
			if mark_protected { prot[idx] = true }
			set.count += 1
			return
		}
		slot := find_replace_slot(set, prot, cand.cheap_score)
		if slot >= 2 && slot < MAX_MIXED_SPAN_CANDS {
			span_cache_remove(seen_spans, set.cands[slot].spans[:set.cands[slot].span_count])
			free_single_mixed_cand(&set.cands[slot], set.allocator)
			set.cands[slot] = cand^
			cand^ = {}
			if mark_protected { prot[slot] = true }
		} else {
			free_single_mixed_cand(cand, set.allocator)
		}
	}

	inspect_n := min(set.count, 2)
	// Pass A: 1a, 1a-left, 1b (particle-boundary pairs for top 2 candidates).
	for ci in 0 ..< inspect_n {
		c_spans_n := set.cands[ci].span_count
		if c_spans_n <= 0 || c_spans_n > MAX_MIXED_SPANS_PER_CAND {
			continue
		}
		for si in 0 ..< c_spans_n {
			orig_sp := set.cands[ci].spans[si]
			// 1a. Shrink right by 1 rune if span ends on a single-key particle (`threads` -> `threadと`).
			if orig_sp.end > orig_sp.start + 1 && is_ambiguous_particle_key_rune(bm.runes[orig_sp.end - 1]) && bm.bound_key[orig_sp.end - 1] >= 0 {
				sbuf: [64]u8
				fbuf: [64]u8
				ss, _, hv, _, sok := extract_span_typed(s, &bm, orig_sp.start, orig_sp.end - 1, sbuf[:], fbuf[:], false)
				if sok && !hv && len(ss) >= MIN_MIXED_SPAN_KEYS {
					alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
					for k in 0 ..< c_spans_n { alt_spans[k] = set.cands[ci].spans[k] }
					p := s.eng.number_pos if is_all_digits_surface(ss) else s.eng.unknown_pos
					alt_spans[si] = Mixed_Span{
						start           = orig_sp.start,
						end             = orig_sp.end - 1,
						surf_len        = u8(len(ss)),
						lid             = p,
						rid             = p,
						romaji_complete = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, orig_sp.start, orig_sp.end - 1, false),
					}
					copy(alt_spans[si].surf_buf[:len(ss)], transmute([]u8)ss)
					gscore := f32(16.0)
					if !promote_existing_span_set(&set, &guaranteed_protected, alt_spans[:c_spans_n], gscore, ci == 0) &&
					   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 && span_cache_record(&seen_spans, alt_spans[:c_spans_n]) {
						mc, mok, merr := build_mixed_cand_from_spans(s, alt_spans[:c_spans_n], gscore, allocator, &bm)
						if merr != .None { return {}, merr }
						if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, ci == 0) }
					}
				}
			}
			// 1a-left. Shrink left by 1 rune if span starts on a leading particle (`notitle` -> `の` + `title`).
			if orig_sp.end > orig_sp.start + 1 && is_trailing_kana_particle(bm.runes[orig_sp.start]) && bm.bound_key[orig_sp.start + 1] >= 0 {
				use_trail := (orig_sp.end == bm.n_runes && bm.trailing_pend_keys > 0)
				sbuf: [64]u8; fbuf: [64]u8
				ss, fs, hv, ht, sok := extract_span_typed(s, &bm, orig_sp.start + 1, orig_sp.end, sbuf[:], fbuf[:], use_trail)
				if sok && !hv && len(fs) >= MIN_MIXED_SPAN_KEYS {
					alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
					for k in 0 ..< c_spans_n { alt_spans[k] = set.cands[ci].spans[k] }
					p := s.eng.number_pos if is_all_digits_surface(fs) else s.eng.unknown_pos
					alt_spans[si] = Mixed_Span{
						start             = orig_sp.start + 1,
						end               = orig_sp.end,
						surf_len          = u8(len(ss)),
						lid               = p,
						rid               = p,
						romaji_complete   = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, orig_sp.start + 1, orig_sp.end, ht),
						has_trailing_pend = ht,
					}
					copy(alt_spans[si].surf_buf[:len(ss)], transmute([]u8)ss)
					gscore := f32(15.5)
					if !promote_existing_span_set(&set, &guaranteed_protected, alt_spans[:c_spans_n], gscore, false) &&
					   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 && span_cache_record(&seen_spans, alt_spans[:c_spans_n]) {
						mc, mok, merr := build_mixed_cand_from_spans(s, alt_spans[:c_spans_n], gscore, allocator, &bm)
						if merr != .None { return {}, merr }
						if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, false) }
					}
				}
			}
			// 1b. Extend right by 1 rune if followed by an unvoiced particle key (`threadと` -> `threads`),
			//     coalescing with a touching following span (`spans[si+1].start == orig_sp.end + 1`) so
			//     a single word with an internal particle-key rune is never cut across two segments.
			if orig_sp.end < bm.n_runes && !bm.voiced_rune[orig_sp.end] && is_ambiguous_particle_key_rune(bm.runes[orig_sp.end]) && bm.bound_key[orig_sp.end + 1] >= 0 {
				use_trail := (orig_sp.end + 1 == bm.n_runes && bm.trailing_pend_keys > 0)
				sbuf: [64]u8
				fbuf: [64]u8
				ss, fs, hv, ht, sok := extract_span_typed(s, &bm, orig_sp.start, orig_sp.end + 1, sbuf[:], fbuf[:], use_trail)
				if sok && !hv && len(fs) <= MAX_MIXED_SPAN_KEYS && is_mixed_allowed_end(fs[len(fs) - 1]) {
					overlaps_next := (si + 1 < c_spans_n && set.cands[ci].spans[si + 1].start < orig_sp.end + 1)
					if !overlaps_next {
						alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
						for k in 0 ..< c_spans_n { alt_spans[k] = set.cands[ci].spans[k] }
						p := s.eng.number_pos if is_all_digits_surface(fs) else s.eng.unknown_pos
						alt_spans[si] = Mixed_Span{
							start             = orig_sp.start,
							end               = orig_sp.end + 1,
							surf_len          = u8(len(ss)),
							lid               = p,
							rid               = p,
							romaji_complete   = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, orig_sp.start, orig_sp.end + 1, ht),
							has_trailing_pend = ht,
						}
						copy(alt_spans[si].surf_buf[:len(ss)], transmute([]u8)ss)
						norm_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
						norm_n, _ := normalize_mixed_spans(s, &bm, alt_spans[:c_spans_n], norm_spans[:])
						gscore := f32(16.0)
						if norm_n > 0 && !promote_existing_span_set(&set, &guaranteed_protected, norm_spans[:norm_n], gscore, ci == 0) &&
						   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 && span_cache_record(&seen_spans, norm_spans[:norm_n]) {
							mc, mok, merr := build_mixed_cand_from_spans(s, norm_spans[:norm_n], gscore, allocator, &bm)
							if merr != .None { return {}, merr }
							if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, ci == 0) }
						}
					}
				}
			}
		}
	}

	// Guarantee #3: If the whole composition is a single unbroken word-character ASCII span
	// (no constraints, not prefix-trimmed, length >= 2), guarantee it is present and protected
	// before Pass B/C (evicting the lowest-scoring unprotected slot if full, or replacing a
	// fragmented same-surface duplicate), AND when its final rune is an ambiguous particle key,
	// also guarantee its `[0, N-1)` trailing-particle twin (Point 4).
	if !s.typed.prefix_trimmed && len(s.constraints) == 0 && s.settled_end == 0 {
		use_trail := (!s.kana_mode && bm.trailing_pend_keys > 0)
		sbuf: [64]u8
		fbuf: [64]u8
		ss, fs, hv, ht, wok := extract_span_typed(s, &bm, 0, bm.n_runes, sbuf[:], fbuf[:], use_trail)
		if wok && !hv && len(fs) >= MIN_MIXED_SPAN_KEYS && len(fs) <= MAX_MIXED_SPAN_KEYS &&
		   is_mixed_allowed_start(fs[0]) && is_mixed_allowed_end(fs[len(fs) - 1]) &&
		   is_all_mixed_word_chars(fs) && fs != set.jp_surface {
			p := s.eng.number_pos if is_all_digits_surface(fs) else s.eng.unknown_pos
			w_sp := Mixed_Span{
				start             = 0,
				end               = bm.n_runes,
				surf_len          = u8(len(ss)),
				lid               = p,
				rid               = p,
				romaji_complete   = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, 0, bm.n_runes, ht),
				has_trailing_pend = ht,
			}
			copy(w_sp.surf_buf[:len(ss)], transmute([]u8)ss)
			gscore := f32(17.1)
			if !promote_existing_span_set(&set, &guaranteed_protected, {w_sp}, gscore, true) {
				has_frag_dup := false
				for i in 0 ..< set.count {
					if set.cands[i].surface == fs && set.cands[i].span_count > 1 {
						has_frag_dup = true
						break
					}
				}
				if (has_frag_dup || find_replace_slot(&set, &guaranteed_protected, gscore) >= 0) &&
				   span_cache_record(&seen_spans, {w_sp}) {
					mc, mok, merr := build_mixed_cand_from_spans(s, {w_sp}, gscore, allocator, &bm)
					if merr != .None { return {}, merr }
					if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, true) }
				}
			}
		}
		// Trailing-particle twin `[0, N-1)` when the whole composition ends on an ambiguous
		// particle key (covering both unvoiced `に/の/と/も/は/を` and voiced `で/が`).
		if bm.n_runes > 1 && is_ambiguous_particle_key_rune(bm.runes[bm.n_runes - 1]) && bm.bound_key[bm.n_runes - 1] >= 0 {
			sbuf2: [64]u8
			fbuf2: [64]u8
			ss2, fs2, hv2, _, wok2 := extract_span_typed(s, &bm, 0, bm.n_runes - 1, sbuf2[:], fbuf2[:], false)
			if wok2 && !hv2 && len(fs2) >= MIN_MIXED_SPAN_KEYS && len(fs2) <= MAX_MIXED_SPAN_KEYS &&
			   is_mixed_allowed_start(fs2[0]) && is_mixed_allowed_end(fs2[len(fs2) - 1]) &&
			   is_all_mixed_word_chars(fs2) {
				p2 := s.eng.number_pos if is_all_digits_surface(fs2) else s.eng.unknown_pos
				p_sp := Mixed_Span{
					start           = 0,
					end             = bm.n_runes - 1,
					surf_len        = u8(len(ss2)),
					lid             = p2,
					rid             = p2,
					romaji_complete = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, 0, bm.n_runes - 1, false),
				}
				copy(p_sp.surf_buf[:len(ss2)], transmute([]u8)ss2)
				gscore := f32(17.1)
				if !promote_existing_span_set(&set, &guaranteed_protected, {p_sp}, gscore, true) &&
				   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 &&
				   span_cache_record(&seen_spans, {p_sp}) {
					mc, mok, merr := build_mixed_cand_from_spans(s, {p_sp}, gscore, allocator, &bm)
					if merr != .None { return {}, merr }
					if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, true) }
				}
			}
		}
	}

	// Pass B: 2 (symmetric keep-whole twin), 2b (aux trim).
	for ci in 0 ..< inspect_n {
		c_spans_n := set.cands[ci].span_count
		if c_spans_n <= 0 || c_spans_n > MAX_MIXED_SPANS_PER_CAND {
			continue
		}
		for si in 0 ..< c_spans_n {
			orig_sp := set.cands[ci].spans[si]
			// 2. Keep-whole twin (SYMMETRIC left and right expansion), ranked by evidence so
			//    low-quality expansions spanning clean Japanese never clobber valid full-word
			//    candidates and both left/right expansions stop cleanly at joining particles.
			max_l, max_r := maximal_unbroken_span(s, &bm, orig_sp.start, orig_sp.end)
			if max_l < orig_sp.start || max_r > orig_sp.end {
				orig_nll, _ := latin_word_nll(string(orig_sp.surf_buf[:orig_sp.surf_len]))

				eval_expand_span :: proc(
					s: ^Session,
					bm: ^Key_Boundary_Map,
					prof: ^Jp_Cost_Profile,
					orig_start: u16,
					orig_end: u16,
					orig_nll: f32,
					rs: u16,
					re: u16,
				) -> (ev_w: Span_Eval, w_nll: f32, w_lcnt: int, ok: bool) {
					if rs >= re || re > bm.n_runes || bm.bound_key[rs] < 0 || bm.bound_key[re] < 0 {
						return {}, 0, 0, false
					}
					use_t := (re == bm.n_runes && bm.trailing_pend_keys > 0)
					ev, wok := evaluate_typed_span(s, bm, prof, rs, re, use_t)
					if !wok { return {}, 0, 0, false }
					added_jp_sum: i64 = 0
					added_jp_n := 0
					for r := rs; r < orig_start; r += 1 {
						added_jp_sum += i64(prof.rune_cost[r])
						added_jp_n += 1
					}
					for r := orig_end; r < re; r += 1 {
						added_jp_sum += i64(prof.rune_cost[r])
						added_jp_n += 1
					}
					wnll, wlcnt := latin_word_nll(string(ev.full_buf[:ev.full_len]))
					if added_jp_n > 0 && (added_jp_sum / i64(added_jp_n)) < 2200 &&
					   (wlcnt < 2 || (wnll > orig_nll + 0.55 && wnll > 3.5)) {
						return {}, 0, 0, false
					}
					return ev, wnll, wlcnt, true
				}

				try_add_span :: proc(
					s: ^Session,
					bm: ^Key_Boundary_Map,
					prof: ^Jp_Cost_Profile,
					set: ^Mixed_Candidate_Set,
					prot: ^[MAX_MIXED_SPAN_CANDS]bool,
					seen_spans: ^Mixed_Span_Cache,
					base_spans: []Mixed_Span,
					ci_rank: int,
					replace_idx: int,
					orig_start: u16,
					orig_end: u16,
					orig_nll: f32,
					rs: u16,
					re: u16,
					allocator: runtime.Allocator,
				) -> Error {
					ev_w, w_nll, w_lcnt, wok := eval_expand_span(s, bm, prof, orig_start, orig_end, orig_nll, rs, re)
					if !wok { return .None }
					gscore := f32(15.2) - f32(ci_rank) * 0.25 + clamp(ev_w.evidence * 0.20, f32(-2.5), f32(1.5))
					if w_lcnt >= 4 && w_nll <= 3.1 {
						gscore += 0.6
					}
					if re < bm.n_runes && is_trailing_kana_particle(bm.runes[re]) {
						gscore += 0.3
					}
					if rs == 0 || (rs > 0 && (bm.voiced_rune[rs - 1] || is_internal_joining_particle(bm.runes[rs - 1]) || (bm.bound_key[rs] > 0 && !is_mixed_word_char(s.typed.entries[bm.bound_key[rs] - 1].latin)))) {
						if w_lcnt >= 6 && w_nll <= 3.2 {
							gscore += 0.35
						}
					}
					// Keep unprotected Pass B expansions strictly below Pass C multi-word splits
					// and Guarantee #3 so expansions never block clean 2-span splits.
					gscore = min(gscore, f32(16.8))
					if find_replace_slot(set, prot, gscore) < 0 {
						return .None
					}
					p := s.eng.number_pos if ev_w.all_digits else s.eng.unknown_pos
					w_sp := Mixed_Span{
						start             = rs,
						end               = re,
						surf_len          = ev_w.surf_len,
						lid               = p,
						rid               = p,
						romaji_complete   = ev_w.romaji_complete,
						has_trailing_pend = ev_w.has_trailing_pend,
					}
					copy(w_sp.surf_buf[:ev_w.surf_len], ev_w.surf_buf[:ev_w.surf_len])
					alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
					an := 0
					for k in 0 ..< len(base_spans) {
						if k == replace_idx {
							alt_spans[an] = w_sp
							an += 1
						} else if !(base_spans[k].start < w_sp.end && w_sp.start < base_spans[k].end) {
							alt_spans[an] = base_spans[k]
							an += 1
						}
					}
					norm_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
					norm_n, _ := normalize_mixed_spans(s, bm, alt_spans[:an], norm_spans[:])
					if norm_n == 0 {
						return .None
					}
					if promote_existing_span_set(set, prot, norm_spans[:norm_n], gscore, false) {
						return .None
					}
					if find_replace_slot(set, prot, gscore) < 0 || !span_cache_record(seen_spans, norm_spans[:norm_n]) {
						return .None
					}
					mc, mok, merr := build_mixed_cand_from_spans(s, norm_spans[:norm_n], gscore, allocator, bm)
					if merr != .None { return merr }
					if mok { add_guaranteed(set, &mc, prot, seen_spans, false) }
					return .None
				}

				base_sp := set.cands[ci].spans[:c_spans_n]
				// Never cross a 1-rune joining particle separating neighboring spans in a
				// multi-span candidate (e.g. `docker` + `と` + `red`, `py`+`か`+`hon` + `と` + `ru`),
				// while still allowing keep-whole to bridge fragments of a single cut-inside word.
				for k := si; k > 0; k -= 1 {
					prev_end := base_sp[k - 1].end
					if prev_end + 1 == base_sp[k].start && is_internal_joining_particle(bm.runes[prev_end]) {
						if max_l < base_sp[k].start {
							max_l = base_sp[k].start
						}
						break
					}
				}
				for k := si; k + 1 < c_spans_n; k += 1 {
					next_start := base_sp[k + 1].start
					if base_sp[k].end + 1 == next_start && is_internal_joining_particle(bm.runes[base_sp[k].end]) {
						if max_r > base_sp[k].end {
							max_r = base_sp[k].end
						}
						break
					}
				}
				best_r := u16(0)
				best_r_ev := f32(-1e9)
				if max_r > orig_sp.end {
					// Always try the full right unbroken run `max_r` (if valid), AND symmetrically
					// scan `(orig_sp.end, max_r)` for the best interior particle or Japanese
					// segment/node boundary so cut-inside words before `<particle> + <verb>` stop
					// cleanly before the particle instead of overshooting.
					if !(max_r == orig_sp.end + 1 && is_ambiguous_particle_key_rune(bm.runes[orig_sp.end])) {
						if ev_m, _, _, ok_m := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, orig_sp.start, max_r); ok_m {
							best_r = max_r
							best_r_ev = ev_m.evidence
							if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, orig_sp.start, max_r, allocator); terr != .None { return {}, terr }
						}
					}
					if max_r > orig_sp.end + 1 && is_trailing_kana_particle(bm.runes[max_r - 1]) && bm.bound_key[max_r - 1] >= 0 {
						if ev_p, _, _, ok_p := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, orig_sp.start, max_r - 1); ok_p {
							if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, orig_sp.start, max_r - 1, allocator); terr != .None { return {}, terr }
							if best_r == 0 || ev_p.evidence > best_r_ev {
								best_r = max_r - 1
								best_r_ev = ev_p.evidence
							}
						}
					}
					best_r_in := u16(0)
					best_r_in_ev := f32(-1e9)
					for r := orig_sp.end + 1; r < max_r; r += 1 {
						is_cand_r := is_internal_joining_particle(bm.runes[r]) ||
							prof.seg_boundary[r] || prof.node_bound[r]
						if !is_cand_r {
							continue
						}
						if r == orig_sp.end + 1 && is_ambiguous_particle_key_rune(bm.runes[orig_sp.end]) {
							continue
						}
						ev_w, _, _, wok := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, orig_sp.start, r)
						if !wok { continue }
						if ev_w.evidence > best_r_in_ev {
							best_r_in = r
							best_r_in_ev = ev_w.evidence
						}
					}
					if best_r_in > orig_sp.end {
						if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, orig_sp.start, best_r_in, allocator); terr != .None { return {}, terr }
						if best_r == 0 || best_r_in_ev > best_r_ev {
							best_r = best_r_in
							best_r_ev = best_r_in_ev
						}
					}
				}

				best_l := orig_sp.start
				best_l_ev := f32(-1e9)
				if max_l < orig_sp.start {
					if ev_m, _, _, ok_m := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, max_l, orig_sp.end); ok_m {
						best_l = max_l
						best_l_ev = ev_m.evidence
						if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, max_l, orig_sp.end, allocator); terr != .None { return {}, terr }
					}
					// Symmetrically mirror right-side particle trimming: if `max_l` starts on a
					// leading joining particle (`の`/`と`/`に`/...), also try `[max_l + 1, orig_sp.end)`.
					if max_l + 1 < orig_sp.start && is_trailing_kana_particle(bm.runes[max_l]) && bm.bound_key[max_l + 1] >= 0 {
						if ev_lp, _, _, ok_lp := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, max_l + 1, orig_sp.end); ok_lp {
							if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, max_l + 1, orig_sp.end, allocator); terr != .None { return {}, terr }
							if best_l == orig_sp.start || ev_lp.evidence > best_l_ev {
								best_l = max_l + 1
								best_l_ev = ev_lp.evidence
							}
						}
					}
					best_l_in := orig_sp.start
					best_l_in_ev := f32(-1e9)
					for l := max_l + 1; l < orig_sp.start; l += 1 {
						is_cand_l := prof.seg_boundary[l] || prof.node_bound[l] ||
							(l > 0 && is_internal_joining_particle(bm.runes[l - 1]))
						if !is_cand_l {
							continue
						}
						ev_w, _, _, wok := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, l, orig_sp.end)
						if !wok { continue }
						if ev_w.evidence > best_l_in_ev {
							best_l_in = l
							best_l_in_ev = ev_w.evidence
						}
					}
					if best_l_in < orig_sp.start {
						if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, best_l_in, orig_sp.end, allocator); terr != .None { return {}, terr }
						if best_l == orig_sp.start || best_l_in_ev > best_l_ev {
							best_l = best_l_in
							best_l_ev = best_l_in_ev
						}
						if best_l_in + 1 < orig_sp.start && is_trailing_kana_particle(bm.runes[best_l_in]) && bm.bound_key[best_l_in + 1] >= 0 {
							if ev_lp, _, _, ok_lp := eval_expand_span(s, &bm, &prof, orig_sp.start, orig_sp.end, orig_nll, best_l_in + 1, orig_sp.end); ok_lp {
								if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, best_l_in + 1, orig_sp.end, allocator); terr != .None { return {}, terr }
								if best_l == orig_sp.start || ev_lp.evidence > best_l_ev {
									best_l = best_l_in + 1
									best_l_ev = ev_lp.evidence
								}
							}
						}
					}
				}

				if best_l < orig_sp.start && best_r > orig_sp.end {
					if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, best_l, best_r, allocator); terr != .None { return {}, terr }
					if best_l + 1 < orig_sp.start && is_trailing_kana_particle(bm.runes[best_l]) && bm.bound_key[best_l + 1] >= 0 {
						if terr := try_add_span(s, &bm, &prof, &set, &guaranteed_protected, &seen_spans, base_sp, ci, si, orig_sp.start, orig_sp.end, orig_nll, best_l + 1, best_r, allocator); terr != .None { return {}, terr }
					}
				}
			}

			// 2b. Clean tail trim when a typed span swallowed a common 2-kana Japanese auxiliary.
			if orig_sp.end >= orig_sp.start + 4 && bm.bound_key[orig_sp.end - 2] >= 0 {
				t_end := orig_sp.end - 2
				if prof.rune_cost[t_end] < 2400 && prof.rune_cost[t_end + 1] < 2400 && !bm.raw_ascii[t_end] && !bm.raw_ascii[t_end + 1] {
					sbuf: [64]u8; fbuf: [64]u8
					ss, _, hv, _, sok := extract_span_typed(s, &bm, orig_sp.start, t_end, sbuf[:], fbuf[:], false)
					if sok && !hv && len(ss) >= MIN_MIXED_SPAN_KEYS {
						orig_nll, _ := latin_word_nll(string(orig_sp.surf_buf[:orig_sp.surf_len]))
						trim_nll, _ := latin_word_nll(ss)
						if trim_nll + 0.25 < orig_nll {
							alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
							for k in 0 ..< c_spans_n { alt_spans[k] = set.cands[ci].spans[k] }
							p := s.eng.number_pos if is_all_digits_surface(ss) else s.eng.unknown_pos
							alt_spans[si] = Mixed_Span{
								start           = orig_sp.start,
								end             = t_end,
								surf_len        = u8(len(ss)),
								lid             = p,
								rid             = p,
								romaji_complete = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, orig_sp.start, t_end, false),
							}
							copy(alt_spans[si].surf_buf[:len(ss)], transmute([]u8)ss)
							gscore := f32(15.0)
							if !promote_existing_span_set(&set, &guaranteed_protected, alt_spans[:c_spans_n], gscore, false) &&
							   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 && span_cache_record(&seen_spans, alt_spans[:c_spans_n]) {
								mc, mok, merr := build_mixed_cand_from_spans(s, alt_spans[:c_spans_n], gscore, allocator, &bm)
								if merr != .None { return {}, merr }
								if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, false) }
							}
						}
					}
				}
			}
		}
	}

	// Pass B2 (Romaji mode only): recover all Romaji consonant+particle merges across all
	// candidates currently in `set` (including whole-composition spans from Guarantee #3):
	//   2c. `<C> + wo` (`を`: `*ぉ`, `lwお/xwお`, `wwo -> っを`)
	//   2d. `<n/x> + ni/no` (`に`/`の`: `んい`/`んお`, both fused and across boundary)
	//   2e. `<t/d/s/c/w/z> + ha` (`は`: `てゃ/でゃ/しゃ/ちゃ/うぁ/←あ`)
	//   2f. `<l/x> + to` (`と`: `ltお/xtお`)
	if !s.kana_mode {
		n_before_romaji_part := set.count
		for ci in 0 ..< n_before_romaji_part {
			c_spans_n := set.cands[ci].span_count
			if c_spans_n <= 0 || c_spans_n >= MAX_MIXED_SPANS_PER_CAND {
				continue
			}
			for si in 0 ..< c_spans_n {
				orig_sp := set.cands[ci].spans[si]
				if !is_ascii_mixed_span(&orig_sp) || orig_sp.surf_len < 3 {
					continue
				}
				osurf := string(orig_sp.surf_buf[:orig_sp.surf_len])
				stem := ""
				part_str := ""
				stem_end := u16(0)
				part_end := u16(0)

				if fsl, split_r, part_s, _, fok := romaji_fused_particle_suffix(&bm, orig_sp.start, orig_sp.end, osurf); fok {
					stem = osurf[:fsl]
					part_str = part_s
					stem_end = split_r
					part_end = orig_sp.end
				} else if orig_sp.end < bm.n_runes && orig_sp.end >= orig_sp.start + 2 && bm.bound_key[orig_sp.end + 1] >= 0 {
					overlaps_next := (si + 1 < c_spans_n && set.cands[ci].spans[si + 1].start < orig_sp.end + 1)
					if !overlaps_next && strings.has_suffix(osurf, "nn") && bm.runes[orig_sp.end - 1] == 'ん' {
						if bm.runes[orig_sp.end] == 'い' {
							stem = osurf[:len(osurf) - 1]
							part_str = "に"
							stem_end = orig_sp.end
							part_end = orig_sp.end + 1
						} else if bm.runes[orig_sp.end] == 'お' {
							stem = osurf[:len(osurf) - 1]
							part_str = "の"
							stem_end = orig_sp.end
							part_end = orig_sp.end + 1
						}
					}
				}

				if len(stem) >= MIN_MIXED_SPAN_KEYS && len(part_str) > 0 && stem_end > orig_sp.start && part_end > stem_end {
					p_lid, p_rid := particle_pos_id(s.eng, part_str)
					alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
					an := 0
					for k in 0 ..< c_spans_n {
						if k == si {
							p := s.eng.number_pos if is_all_digits_surface(stem) else s.eng.unknown_pos
							sp_stem := Mixed_Span{
								start           = orig_sp.start,
								end             = stem_end,
								surf_len        = u8(len(stem)),
								lid             = p,
								rid             = p,
								romaji_complete = orig_sp.romaji_complete,
							}
							copy(sp_stem.surf_buf[:len(stem)], transmute([]u8)stem)
							alt_spans[an] = sp_stem
							an += 1
							sp_p := Mixed_Span{
								start           = stem_end,
								end             = part_end,
								surf_len        = u8(len(part_str)),
								lid             = p_lid,
								rid             = p_rid,
								romaji_complete = orig_sp.romaji_complete,
							}
							copy(sp_p.surf_buf[:len(part_str)], transmute([]u8)part_str)
							alt_spans[an] = sp_p
							an += 1
						} else {
							alt_spans[an] = set.cands[ci].spans[k]
							an += 1
						}
					}
					gscore := f32(17.1)
					if !promote_existing_span_set(&set, &guaranteed_protected, alt_spans[:an], gscore, true) &&
					   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 && span_cache_record(&seen_spans, alt_spans[:an]) {
						mc, mok, merr := build_mixed_cand_from_spans(s, alt_spans[:an], gscore, allocator, &bm)
						if merr != .None { return {}, merr }
						if mok { add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, true) }
					}
				}
			}
		}
	}

	// Pass C: 1c. Internal particle split across all merged candidates in `set` (both capitalized
	// and lowercase multi-span sentences joined by an interior `と/に/の/も/は/を/へ`).
	// Runs after keep-whole so even merged spans recovered by Pass B (`dockersredis`, `pythonsrust`)
	// are split into clean 2-span candidates. Tracks up to top-2 distinct NEW splits per span
	// (skipping any `mid` already in `set`) and guards lowercase splits against cutting clean/short
	// single English words.
	n_before_1c := set.count
	splits_built := 0
	for ci := 0; ci < n_before_1c && splits_built < 4; ci += 1 {
		c_spans_n := set.cands[ci].span_count
		if c_spans_n <= 0 || c_spans_n >= MAX_MIXED_SPANS_PER_CAND {
			continue
		}
		for si := 0; si < c_spans_n && splits_built < 4; si += 1 {
			orig_sp := set.cands[ci].spans[si]
			if orig_sp.end < orig_sp.start + 5 || !is_ascii_mixed_span(&orig_sp) {
				continue
			}
			use_trail := orig_sp.has_trailing_pend && orig_sp.end == bm.n_runes && bm.trailing_pend_keys > 0
			obuf: [64]u8; ofbuf: [64]u8
			_, full_orig, ohv, _, ook := extract_span_typed(s, &bm, orig_sp.start, orig_sp.end, obuf[:], ofbuf[:], use_trail)
			if !ook || ohv {
				continue
			}
			nll_orig, _ := latin_word_nll(full_orig)

			Split_Choice :: struct {
				mid:    u16,
				score:  f32,
				strong: bool,
				sp1:    Mixed_Span,
				sp2:    Mixed_Span,
			}
			top_splits: [2]Split_Choice
			top_splits[0].score = f32(-1e9)
			top_splits[1].score = f32(-1e9)

			for mid := orig_sp.start + 2; mid + 2 < orig_sp.end; mid += 1 {
				if !is_internal_joining_particle(bm.runes[mid]) || bm.bound_key[mid] < 0 || bm.bound_key[mid + 1] < 0 {
					continue
				}
				sb1: [64]u8; fb1: [64]u8
				sb2: [64]u8; fb2: [64]u8
				s1, f1, hv1, _, ok1 := extract_span_typed(s, &bm, orig_sp.start, mid, sb1[:], fb1[:], false)
				s2, f2, hv2, ht2, ok2 := extract_span_typed(s, &bm, mid + 1, orig_sp.end, sb2[:], fb2[:], use_trail)
				if !ok1 || !ok2 || hv1 || hv2 || len(f1) < MIN_MIXED_SPAN_KEYS || len(f2) < MIN_MIXED_SPAN_KEYS {
					continue
				}
				if !is_mixed_allowed_start(f1[0]) || !is_mixed_allowed_end(f1[len(f1) - 1]) ||
				   !is_mixed_allowed_start(f2[0]) || !is_mixed_allowed_end(f2[len(f2) - 1]) {
					continue
				}
				nll1, cnt1 := latin_word_nll(f1)
				nll2, cnt2 := latin_word_nll(f2)
				w_nll := nll_orig
				if cnt1 + cnt2 > 0 {
					w_nll = (nll1 * f32(cnt1) + nll2 * f32(cnt2)) / f32(cnt1 + cnt2)
				}
				gain := nll_orig - w_nll
				next_is_upper := f2[0] >= 'A' && f2[0] <= 'Z'
				boundary_digit := (f1[len(f1) - 1] >= '0' && f1[len(f1) - 1] <= '9') || (f2[0] >= '0' && f2[0] <= '9')
				non_letter_part := (bm.runes[mid] == 'を' || bm.runes[mid] == 'へ')
				has_strong_signal := next_is_upper || boundary_digit || non_letter_part

				plausible := false
				if has_strong_signal {
					plausible = (cnt1 < 2 || nll1 <= 5.8) && (cnt2 < 2 || nll2 <= 5.8)
				} else if len(full_orig) <= 7 {
					// Never split clean/short single lowercase English words (e.g. `formats`, `summary`,
					// `monitor`) unless the merged string shows clear NLL corruption (e.g. `apissdk`).
					plausible = nll_orig > 2.85 && gain >= 0.30
				} else if len(full_orig) == 8 {
					plausible = nll_orig > 2.80 && gain >= 0.15
				} else {
					if nll_orig > 2.80 && cnt1 + cnt2 >= 4 && gain >= 0.10 {
						plausible = true
					} else if cnt1 >= 4 && cnt2 >= 4 && (gain >= 0.10 || (nll1 <= 2.45 && nll2 <= 2.45 && gain >= -0.05)) {
						plausible = true
					}
				}
				if !plausible {
					continue
				}

				is_strong := has_strong_signal ||
					(nll_orig > 2.80 && gain >= 0.20) ||
					(cnt1 >= 4 && cnt2 >= 4 && gain >= 0.25)

				p1 := s.eng.number_pos if is_all_digits_surface(f1) else s.eng.unknown_pos
				p2 := s.eng.number_pos if is_all_digits_surface(f2) else s.eng.unknown_pos
				cand_sp1 := Mixed_Span{
					start           = orig_sp.start,
					end             = mid,
					surf_len        = u8(len(s1)),
					lid             = p1,
					rid             = p1,
					romaji_complete = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, orig_sp.start, mid, false),
				}
				copy(cand_sp1.surf_buf[:len(s1)], transmute([]u8)s1)
				cand_sp2 := Mixed_Span{
					start             = mid + 1,
					end               = orig_sp.end,
					surf_len          = u8(len(s2)),
					lid               = p2,
					rid               = p2,
					romaji_complete   = !s.kana_mode && !span_has_incomplete_romaji(s, &bm, mid + 1, orig_sp.end, ht2),
					has_trailing_pend = ht2,
				}
				copy(cand_sp2.surf_buf[:len(s2)], transmute([]u8)s2)

				alt_check: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
				an_check := 0
				for k in 0 ..< c_spans_n {
					if k == si {
						alt_check[an_check] = cand_sp1
						an_check += 1
						alt_check[an_check] = cand_sp2
						an_check += 1
					} else {
						alt_check[an_check] = set.cands[ci].spans[k]
						an_check += 1
					}
				}
				// If this split is already present in `set`, promote it in-place and skip it
				// so a colliding adjacent particle (e.g. `<word1>と<s-word2>`) never blocks the
				// other distinct interior split from being emitted.
				if span_set_in_candidates(&set, alt_check[:an_check]) {
					gscore := f32(17.5) if is_strong else f32(17.0)
					_ = promote_existing_span_set(&set, &guaranteed_protected, alt_check[:an_check], gscore, is_strong)
					continue
				}

				split_score := gain
				if next_is_upper { split_score += 0.6 }
				if boundary_digit { split_score += 0.4 }
				if non_letter_part { split_score += 0.5 }
				choice := Split_Choice{
					mid    = mid,
					score  = split_score,
					strong = is_strong,
					sp1    = cand_sp1,
					sp2    = cand_sp2,
				}
				if split_score > top_splits[0].score {
					top_splits[1] = top_splits[0]
					top_splits[0] = choice
				} else if split_score > top_splits[1].score {
					top_splits[1] = choice
				}
			}

			for ti in 0 ..< len(top_splits) {
				if top_splits[ti].mid == 0 || splits_built >= 4 {
					break
				}
				ch := top_splits[ti]
				alt_spans: [MAX_MIXED_SPANS_PER_CAND]Mixed_Span
				an := 0
				for k in 0 ..< c_spans_n {
					if k == si {
						alt_spans[an] = ch.sp1
						an += 1
						alt_spans[an] = ch.sp2
						an += 1
					} else {
						alt_spans[an] = set.cands[ci].spans[k]
						an += 1
					}
				}
				gscore := f32(17.5) if ch.strong else f32(17.0)
				if !promote_existing_span_set(&set, &guaranteed_protected, alt_spans[:an], gscore, ch.strong) &&
				   find_replace_slot(&set, &guaranteed_protected, gscore) >= 0 && span_cache_record(&seen_spans, alt_spans[:an]) {
					mc, mok, merr := build_mixed_cand_from_spans(s, alt_spans[:an], gscore, allocator, &bm)
					if merr != .None { return {}, merr }
					if mok {
						add_guaranteed(&set, &mc, &guaranteed_protected, &seen_spans, ch.strong)
						splits_built += 1
					}
				}
			}
		}
	}

	// Pass D: Japanese homophone N-best expansion for the top mixed span sets.
	// When a mixed candidate contains Japanese text (>= 2 runes outside its Latin spans),
	// add up to `MAX_MIXED_JP_VARIANTS` distinct constrained Japanese lattice conversions
	// with the exact same mixed spans so Self-LM scores Japanese homophones conditioned on
	// the resolved Latin span(s) in the same single MIXED_ROUND pass (zero extra round trips).
	n_span_cands := set.count
	if n_span_cands > 0 && set.count < MAX_MIXED_CANDS {
		base_order: [MAX_MIXED_SPAN_CANDS]int
		n_ord := min(n_span_cands, MAX_MIXED_SPAN_CANDS)
		for i in 0 ..< n_ord {
			base_order[i] = i
		}
		for i := 1; i < n_ord; i += 1 {
			cur := base_order[i]
			j := i - 1
			for j >= 0 && set.cands[base_order[j]].cheap_score < set.cands[cur].cheap_score {
				base_order[j + 1] = base_order[j]
				j -= 1
			}
			base_order[j + 1] = cur
		}
		expanded_bases := 0
		for oi in 0 ..< n_ord {
			if expanded_bases >= MAX_MIXED_JP_EXPAND_BASES || set.count >= MAX_MIXED_CANDS {
				break
			}
			bi := base_order[oi]
			base := &set.cands[bi]
			if base.span_count <= 0 {
				continue
			}
			span_runes := 0
			for si in 0 ..< base.span_count {
				span_runes += int(base.spans[si].end - base.spans[si].start)
			}
			if span_runes + 2 > int(s.comp.reading) {
				continue
			}

			// Build constraints for hard constraints + base.spans only (allowing the Japanese
			// parts to vary freely across dictionary homophones).
			cs_buf: [segs.MAX_SEGMENTS]Constraint
			cs_n := 0
			for c in s.constraints {
				if cs_n >= len(cs_buf) do break
				cs_buf[cs_n] = c
				cs_n += 1
			}
			spans_ok := true
			for si in 0 ..< base.span_count {
				sp := &base.spans[si]
				if sp.start >= sp.end || sp.end > s.comp.reading || sp.surf_len == 0 {
					spans_ok = false
					break
				}
				for j in 0 ..< cs_n {
					if cs_buf[j].start < sp.end && sp.start < cs_buf[j].end {
						spans_ok = false
						break
					}
				}
				if !spans_ok || cs_n >= len(cs_buf) {
					spans_ok = false
					break
				}
				cs_buf[cs_n] = Constraint{
					start = sp.start,
					end   = sp.end,
					value = string(sp.surf_buf[:sp.surf_len]),
					lid   = sp.lid,
					rid   = sp.rid,
				}
				cs_n += 1
			}
			if !spans_ok {
				continue
			}

			cres, cerr := convert(s.eng, rd, cs_buf[:cs_n], s.bos_rid, 6, false, allocator)
			if cerr != .None {
				return {}, cerr
			}
			best_cost := cres.candidates[0].cost if len(cres.candidates) > 0 else i32(0)
			added_here := 0
			for ci in 0 ..< len(cres.candidates) {
				if added_here >= MAX_MIXED_JP_VARIANTS || set.count >= MAX_MIXED_CANDS {
					break
				}
				alt := &cres.candidates[ci]
				if ci > 0 && alt.cost - best_cost > MIXED_JP_VARIANT_MAX_COST_DELTA {
					break
				}
				if len(alt.surface) == 0 || len(alt.segs) == 0 || contains_disallowed_fullwidth_ascii(rd, alt.surface) {
					continue
				}
				mc, mok, merr := build_mixed_cand_from_output(s, alt, base.spans[:base.span_count], base.cheap_score, allocator)
				if merr != .None {
					free_convert_result(&cres, allocator)
					return {}, merr
				}
				if !mok {
					continue
				}
				dup := (len(mc.surface) == 0 || mc.surface == set.jp_surface)
				if !dup {
					for ei in 0 ..< set.count {
						if set.cands[ei].surface == mc.surface {
							dup = true
							break
						}
					}
				}
				if dup {
					free_single_mixed_cand(&mc, allocator)
					continue
				}
				set.cands[set.count] = mc
				set.count += 1
				added_here += 1
			}
			free_convert_result(&cres, allocator)
			expanded_bases += 1
		}
	}

	if set.count == 0 {
		free_mixed_candidate_set(&set)
		set.skipped = true
		return set, .None
	}

	published = true
	return set, .None
}

// ---- Scoring preparation (appends `。` for scoring only when nothing follows) ----------

@(private = "file")
ends_with_eos_punct :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	r, _ := utf8.decode_last_rune_in_string(s)
	return r == '。' || r == '！' || r == '？' || r == '.' || r == '!' || r == '?' || r == '．'
}

// Format `[jp_surface, cand_0, ..., cand_{k-1}]` into `out_cands` using `arena_buf`.
// Appends `"。"` to every candidate for scoring only when nothing lexical follows the
// composition (Point 4: `concurrentに`, `threadに`, `commitも` become right!).
prepare_mixed_scoring_candidates :: proc(
	set: ^Mixed_Candidate_Set,
	right: string,
	cr: model.Context_Range,
	out_cands: []string,
	arena_buf: []u8,
) -> (n: int, appended_eos: bool) {
	if set == nil || set.count <= 0 || len(out_cands) < set.count + 1 {
		return 0, false
	}
	has_right := model.has_lexical_right_context(right, cr)
	add_eos := !has_right && !ends_with_eos_punct(set.jp_surface)
	eos := "。"

	pos := 0
	write_one :: proc(dst: []u8, pos: ^int, text: string, add_eos: bool, eos: string) -> (string, bool) {
		need := len(text) + (len(eos) if add_eos else 0)
		if pos^ + need > len(dst) {
			return "", false
		}
		start := pos^
		copy(dst[start:start + len(text)], transmute([]u8)text)
		pos^ += len(text)
		if add_eos {
			copy(dst[pos^:pos^ + len(eos)], transmute([]u8)eos)
			pos^ += len(eos)
		}
		return string(dst[start:pos^]), true
	}

	s0, ok0 := write_one(arena_buf, &pos, set.jp_surface, add_eos, eos)
	if !ok0 {
		return 0, false
	}
	out_cands[0] = s0
	n = 1
	for i in 0 ..< set.count {
		si, oki := write_one(arena_buf, &pos, set.cands[i].surface, add_eos, eos)
		if !oki {
			break
		}
		out_cands[n] = si
		n += 1
	}
	for &cand in set.brackets[:set.bracket_count] {
		if n == len(out_cands) do break
		surface, ok := write_one(arena_buf, &pos, cand.surface, add_eos, eos)
		if !ok do break
		out_cands[n] = surface
		n += 1
	}
	return n, add_eos
}

// ---- Whole-sentence decision rules (Point 4 & Point 5) --------------------------------

// True iff candidate `longer` extends a cut-inside typed span in `shorter` within an unbroken
// non-voiced run, and does NOT merely swallow a single trailing kana particle (Point 4).
@(private = "package")
candidate_keeps_word_whole :: proc(
	s: ^Session,
	shorter: ^Mixed_Sentence_Cand,
	longer: ^Mixed_Sentence_Cand,
	use_particle_guard: bool = true,
) -> bool {
	if shorter == nil || longer == nil || shorter.span_count == 0 || longer.span_count == 0 {
		return false
	}
	rd := active_reading(s)
	// Check if some span `sp_l` in `longer` strictly contains a span `sp_s` in `shorter`
	// (with same start or containing it), and the extra extension is NOT just 1 trailing kana particle.
	for li in 0 ..< longer.span_count {
		sp_l := longer.spans[li]
		// Never treat merging two distinct spans separated by an intervening 1-rune joining
		// particle (e.g. `clientとserver` -> `clientsserver`) as keeping a cut-inside word whole.
		bridges_particle_spans := false
		for k in 0 ..< shorter.span_count - 1 {
			sp_a := shorter.spans[k]
			sp_b := shorter.spans[k + 1]
			if sp_l.start <= sp_a.start && sp_b.end <= sp_l.end &&
			   sp_a.end + 1 == sp_b.start {
				b0 := int(s.rune_offs[sp_a.end])
				b1 := int(s.rune_offs[sp_a.end + 1])
				if b0 >= 0 && b1 > b0 && b1 <= len(rd) {
					mid_r, _ := utf8.decode_rune_in_string(rd[b0:b1])
					if is_internal_joining_particle(mid_r) {
						bridges_particle_spans = true
						break
					}
				}
			}
		}
		if bridges_particle_spans {
			continue
		}
		for si in 0 ..< shorter.span_count {
			sp_s := shorter.spans[si]
			if sp_l.start <= sp_s.start && sp_s.end <= sp_l.end &&
			   (sp_l.start < sp_s.start || sp_l.end > sp_s.end) {
				// Synthetic Romaji particle guard (`2c`/`2d`/`2e`): NEVER override `<stem> + は/を/に/の`
				// with the fused `<stem>ha/wo/nni/nno` span when the extra runes are the recovered particle.
				if use_particle_guard && sp_l.start == sp_s.start &&
				   si + 1 < shorter.span_count &&
				   shorter.spans[si + 1].start == sp_s.end &&
				   shorter.spans[si + 1].end == sp_l.end &&
				   !is_ascii_mixed_span(&shorter.spans[si + 1]) {
					continue
				}
				// Leading particle guard (Romaji mode): NEVER override when the ONLY difference is
				// swallowing 1 leading kana particle at `sp_l.start` after preceding Japanese
				// (`にcodereview` vs `に`+`codereview`, `todatabase` vs `と`+`database`).
				// Restricted to Romaji mode because in Kana mode `s/f/i/k/m` are ordinary English letters.
				if !s.kana_mode && use_particle_guard && sp_l.start > 0 && sp_l.start + 1 == sp_s.start && sp_l.end == sp_s.end {
					b0 := int(s.rune_offs[sp_l.start])
					b1 := int(s.rune_offs[sp_l.start + 1])
					if b0 >= 0 && b1 > b0 && b1 <= len(rd) {
						first_r, _ := utf8.decode_rune_in_string(rd[b0:b1])
						if is_trailing_kana_particle(first_r) {
							continue
						}
					}
				}
				// Particle guard (Point 4): NEVER override when the ONLY difference is
				// swallowing 1 trailing rune at `sp_s.end` that is a kana particle, unless
				// `sp_l` itself is immediately followed by a trailing Japanese particle (not
				// the start of another typed span in `shorter`).
				if use_particle_guard && sp_l.start == sp_s.start && sp_l.end == sp_s.end + 1 {
					b0 := int(s.rune_offs[sp_s.end])
					b1 := int(s.rune_offs[sp_s.end + 1])
					if b0 >= 0 && b1 > b0 && b1 <= len(rd) {
						last_r, _ := utf8.decode_rune_in_string(rd[b0:b1])
						if is_trailing_kana_particle(last_r) {
							followed_by_particle := false
							if sp_l.end < s.comp.reading {
								next_in_typed := false
								for sj in 0 ..< shorter.span_count {
									if shorter.spans[sj].start <= sp_l.end && sp_l.end < shorter.spans[sj].end {
										next_in_typed = true
										break
									}
								}
								if !next_in_typed {
									nb0 := int(s.rune_offs[sp_l.end])
									nb1 := int(s.rune_offs[sp_l.end + 1])
									if nb0 >= 0 && nb1 > nb0 && nb1 <= len(rd) {
										next_r, _ := utf8.decode_rune_in_string(rd[nb0:nb1])
										followed_by_particle = is_trailing_kana_particle(next_r)
									}
								}
							}
							if !followed_by_particle {
								continue
							}
						}
					}
				}
				return true
			}
		}
	}
	return false
}

// Decide among `[jp, cand_0, ..., cand_{count-1}]` given Self-LM scores `scores[0..count]`.
decide_mixed_candidate :: proc(
	s: ^Session,
	set: ^Mixed_Candidate_Set,
	scores: []model.Score,
	left: string,
	right: string,
	cr: model.Context_Range = {},
	use_keep_whole: bool = true,
	use_particle_guard: bool = true,
) -> Mixed_Decision {
	dec := Mixed_Decision{winner_idx = -1}
	if s == nil || set == nil || set.count <= 0 || len(scores) < set.count + 1 {
		return dec
	}

	diffs: [MAX_MIXED_CANDS]f32
	valid: [MAX_MIXED_CANDS]bool
	best_idx := -1
	best_d := f32(-1e9)
	for i in 0 ..< set.count {
		d, ok := english_self_lm_diff(scores[0], scores[i + 1])
		if !ok {
			continue
		}
		diffs[i] = d
		valid[i] = true
		if best_idx < 0 || d > best_d {
			best_idx = i
			best_d = d
		}
	}
	if best_idx < 0 {
		return dec
	}

	// Rule: Keep typed words whole when it is close (Point 4: margin 0.5, particle guard).
	winner := best_idx
	if use_keep_whole {
		best_len := 0
		for si in 0 ..< set.cands[winner].span_count {
			best_len += int(set.cands[winner].spans[si].end - set.cands[winner].spans[si].start)
		}
		for i in 0 ..< set.count {
			if i == winner || !valid[i] {
				continue
			}
			if diffs[best_idx] - diffs[i] <= MIXED_KEEP_WHOLE_MARGIN &&
			   candidate_keeps_word_whole(s, &set.cands[best_idx], &set.cands[i], use_particle_guard) {
				cand_len := 0
				for si in 0 ..< set.cands[i].span_count {
					cand_len += int(set.cands[i].spans[si].end - set.cands[i].spans[si].start)
				}
				if cand_len > best_len || (cand_len == best_len && diffs[i] > diffs[winner]) {
					winner = i
					best_len = cand_len
				}
			}
		}
	}

	win_d := diffs[winner]
	dec.best_diff = win_d

	// Margin check (including Point 5 hysteresis for already-decided spans!).
	if set.has_prev_decided && set.prev_decided_idx >= 0 && set.prev_decided_idx < set.count && valid[set.prev_decided_idx] {
		prev_d := diffs[set.prev_decided_idx]
		// If a better mixed candidate beats pure JP by the normal margin AND beats prev_decided,
		// allow upgrading (e.g. re-deciding `threadとめもり` vs `threadsめもり`!).
		margin := MIXED_KANA_MARGIN
		if !s.kana_mode && set.cands[winner].romaji_complete {
			margin = MIXED_ROMAJI_COMPLETE_MARGIN
		}
		same_spans := mixed_cand_spans_equal(
			set.cands[winner].spans[:set.cands[winner].span_count],
			set.cands[set.prev_decided_idx].spans[:set.cands[set.prev_decided_idx].span_count],
		)
		if winner != set.prev_decided_idx && win_d > prev_d && ((same_spans && win_d >= -MIXED_KEEP_DECIDED_MARGIN) || win_d > margin) {
			dec.accept = true
			dec.winner_idx = winner
		} else if prev_d >= -MIXED_KEEP_DECIDED_MARGIN {
			// Keep the previously decided span unless pure Japanese beats it by > 0.5!
			dec.accept = true
			dec.winner_idx = set.prev_decided_idx
			dec.best_diff = prev_d
		} else {
			dec.accept = false
			dec.reverted_to_jp = true
		}
	} else {
		margin := MIXED_KANA_MARGIN
		if !s.kana_mode {
			if set.cands[winner].romaji_complete {
				// Whole-composition complete-kana Romaji (e.g. `make`, `you`, `name`) stays
				// governed by TASK-symbols right/left-baseline rules; only sub-spans inside a
				// Japanese sentence use the mixed margin here.
				w_cand := &set.cands[winner]
				is_whole_comp := w_cand.span_count == 1 && w_cand.spans[0].start == 0 && w_cand.spans[0].end == s.comp.reading
				if is_whole_comp {
					has_left, has_right := english_has_context(left, right, cr)
					if !has_right && !has_left {
						return dec
					}
					if has_right {
						margin = ENGLISH_WITH_RIGHT_MARGIN
					} else {
						// Left-only whole-composition complete-kana is handled by ENGLISH_BASE_ROUND.
						return dec
					}
				} else {
					margin = MIXED_ROMAJI_COMPLETE_MARGIN
				}
			} else {
				margin = MIXED_ROMAJI_INCOMP_MARGIN
			}
		}
		if win_d > margin {
			dec.accept = true
			dec.winner_idx = winner
		}
	}

	return dec
}

// Fast zero-allocation precheck: true iff `s` could possibly have a mixed typed span
// worth inspecting at calm pause.
session_may_need_mixed :: proc(s: ^Session) -> bool {
	if s == nil || s.model_off || !s.comp.live || s.comp.secure || s.comp.escaped ||
	   s.comp.mode != .Edit || s.comp.pending_insert > 0 || s.english.suppress_auto ||
	   s.english.visible || s.comp.reading < 2 || s.typed.overflowed || s.typed.count < 2 {
		return false
	}
	if s.kana_mode && s.kana_state.pending_len > 0 {
		return false
	}
	return true
}

// True iff `w` contains a printable ASCII symbol outside the standard word-internal set
// (e.g. `a==b`, `(ok)`, `a[0]`, `~/tmp`, `*.txt`, `f(x)`), handled as a whole-comp symbol token.
has_whole_ascii_symbol_token :: proc(w: string) -> bool {
	if len(w) < 2 {
		return false
	}
	for i in 0 ..< len(w) {
		c := w[i]
		if is_printable_ascii(c) && !is_ascii_alnum(c) && !is_mixed_inner_symbol(c) {
			return true
		}
	}
	return false
}

// True iff `set` represents a pure single whole-composition word (`[0, N)`) with no
// particle-boundary ambiguity, so the 2-candidate `ENGLISH_ROUND` path handles it
// directly without appending `。`.
mixed_set_is_simple_whole_word :: proc(s: ^Session, set: ^Mixed_Candidate_Set) -> bool {
	if s == nil || set == nil || set.count <= 0 || s.decided_mixed_count > 0 || s.english.count == 0 {
		return false
	}
	if s.typed.prefix_trimmed || len(s.constraints) > 0 || s.settled_end > 0 || s.comp.reading > 6 {
		return false
	}
	top := &set.cands[0]
	if top.span_count != 1 || top.spans[0].start != 0 || top.spans[0].end != s.comp.reading {
		return false
	}
	if top.surface != typed_ascii_word(s) {
		return false
	}
	rd := active_reading(s)
	if len(rd) > 0 {
		last_r, _ := utf8.decode_last_rune_in_string(rd)
		if is_ambiguous_particle_key_rune(last_r) {
			return false
		}
	}
	// If Romaji particle recovery (Rules 2c/2d/2e) produced a synthetic `<stem> + particle`
	// candidate (`を`/`に`/`の`/`は`), keep MIXED_ROUND so the particle reading is scored.
	for i in 1 ..< set.count {
		for si in 0 ..< set.cands[i].span_count {
			if !is_ascii_mixed_span(&set.cands[i].spans[si]) {
				return false
			}
		}
	}
	return true
}

// Install a winning mixed decision into `s.display_segs` and `s.decided_mixed` atomically.
session_apply_mixed_decision :: proc(
	s: ^Session,
	set: ^Mixed_Candidate_Set,
	dec: Mixed_Decision,
) -> (changed: bool, err: Error) {
	if s == nil || set == nil || s.comp.reading == 0 {
		return false, .None
	}
	if !dec.accept {
		if dec.reverted_to_jp && s.decided_mixed_count > 0 {
			decided_mixed_clear(s)
			if len(set.jp_segs) > 0 && display_segs_valid(s, set.jp_segs[:]) {
				next_disp, cerr := clone_segs_slice(set.jp_segs[:], s.allocator)
				if cerr != .None { return false, .Out_Of_Memory }
				pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
				if rerr := reserve(&s.out_marked.buf, display_segs_surface_bytes(next_disp[:]) + pend_n); rerr != .None {
					clear_session_segs(&next_disp, s.allocator)
					delete(next_disp)
					return false, .Out_Of_Memory
				}
				clear_session_segs(&s.display_segs, s.allocator)
				delete(s.display_segs)
				s.display_segs = next_disp
				clear_pending_model(s)
				_ = sync_prev_segs_from_display(s)
				return true, .None
			}
		}
		return false, .None
	}

	if dec.winner_idx < 0 || dec.winner_idx >= set.count {
		return false, .None
	}
	return session_apply_mixed_sentence(s, &set.cands[dec.winner_idx])
}

session_apply_mixed_sentence :: proc(s: ^Session, win: ^Mixed_Sentence_Cand) -> (bool, Error) {
	if s == nil || win == nil || len(win.segs) == 0 || !display_segs_valid(s, win.segs[:]) {
		return false, .None
	}
	// Verify every winning mixed span matches the current composition's exact typed keys
	// before installing it into `s.decided_mixed` or `s.display_segs`.
	bm, bm_ok := extract_key_boundaries(s, s.settled_end)
	bm_ptr: ^Key_Boundary_Map = &bm if bm_ok else nil
	span_n := min(win.span_count, MAX_DECIDED_MIXED)
	win_slice := win.spans[:span_n]
	for i in 0 ..< span_n {
		sp := win.spans[i]
		if !session_mixed_span_matches_typed(s, bm_ptr, &sp, win_slice) {
			return false, .None
		}
		for j in i + 1 ..< span_n {
			sp2 := win.spans[j]
			if sp.start < sp2.end && sp2.start < sp.end {
				return false, .None
			}
		}
	}

	// Check if surface actually differs from current display_segs.
	cur_buf: [MAX_MIXED_SURF_BYTES]u8
	cur_pos := 0
	for sg in s.display_segs {
		if cur_pos + len(sg.surface) <= len(cur_buf) {
			copy(cur_buf[cur_pos:cur_pos + len(sg.surface)], transmute([]u8)sg.surface)
			cur_pos += len(sg.surface)
		}
	}
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if pend_n > 0 && cur_pos + pend_n <= len(cur_buf) {
		copy(cur_buf[cur_pos:cur_pos + pend_n], s.kana_state.pending[:pend_n])
		cur_pos += pend_n
	}
	cur_surf := string(cur_buf[:cur_pos])

	is_whole_single := win.span_count == 1 && win.spans[0].start == 0 && win.spans[0].end == s.comp.reading &&
		s.english.count > 0 && typed_ascii_word(s) == win.surface


	if is_whole_single {
		s.decided_mixed = {}
		s.decided_mixed_count = 1
		s.decided_mixed[0] = win.spans[0]
		// Whole-composition single typed word: keep `display_segs` uncollapsed (preserving
		// Japanese segment structure for Space) and display via `english.visible = true`.
		s.english.pair_visible = false
		s.english.visible = true
		session_set_kana_list_decision(s, s.comp.gen, true, false)
		return true, .None
	}

	next_disp, cerr := clone_segs_slice(win.segs[:], s.allocator)
	if cerr != .None {
		return false, .Out_Of_Memory
	}
	if rerr := reserve(&s.out_marked.buf, display_segs_surface_bytes(next_disp[:]) + pend_n); rerr != .None {
		clear_session_segs(&next_disp, s.allocator)
		delete(next_disp)
		return false, .Out_Of_Memory
	}

	// Record active decided mixed spans (Point 5 persistence).
	s.decided_mixed = {}
	s.decided_mixed_count = min(win.span_count, MAX_DECIDED_MIXED)
	for i in 0 ..< s.decided_mixed_count {
		s.decided_mixed[i] = win.spans[i]
	}

	fpos, has_fpos := focused_reading_pos(s)
	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	s.display_segs = next_disp
	resolve_focused_seg(s, fpos, has_fpos)
	s.english.pair_visible = false
	s.english.visible = false
	clear_pending_model(s)

	_ = sync_prev_segs_from_display(s)
	return cur_surf != win.surface, .None
}

// ---- Candidate list: unbroken typed runs & place-2 particle alternates (Points 4 & 6) -

@(private = "file")
place_span_candidate :: proc(
	s: ^Session,
	surface: string,
	target_idx: int,
	span_start: u16,
	span_end: u16,
	span_split: u16,
	cand_kind: Seg_Candidate_Kind = .Halfwidth_Ascii,
) -> Error {
	if s == nil || len(surface) == 0 || span_end <= span_start {
		return .None
	}
	for c, i in s.seg_cands {
		if c.surface != surface do continue
		if c.bracket_reading {
			// Late letters-first scores can add the original span after the bracket
			// reading. Keep the original scope and position without a second row.
			p := translit_pos_id(s.eng, surface, cand_kind) if s.eng != nil else u16(0)
			s.seg_cands[i] = {surface = c.surface, kind = cand_kind, first_lid = p, last_rid = p,
			                  span_start = span_start, span_end = span_end, span_split = span_split}
		} else {
			same_span := c.span_start == span_start && c.span_end == span_end && c.span_split == span_split
			whole_span := c.whole_comp && span_start == 0 && span_end == s.comp.reading && span_split == 0
			if !same_span && !whole_span do continue
		}
		// Promote to target_idx if currently later and not focused.
		dst := clamp(target_idx, 1, max(1, len(s.seg_cands) - 1))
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

	cloned, cerr := strings.clone(surface, s.allocator)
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
	p := translit_pos_id(s.eng, surface, cand_kind) if s.eng != nil else u16(0)
	expanded[insert_at] = Seg_Candidate{
		surface    = cloned,
		kind       = cand_kind,
		first_lid  = p,
		last_rid   = p,
		span_start = span_start,
		span_end   = span_end,
		span_split = span_split,
	}
	if insert_at < n {
		copy(expanded[insert_at + 1:], s.seg_cands[insert_at:])
	}
	if s.seg_cands != nil {
		delete(s.seg_cands, s.allocator)
	}
	s.seg_cands = expanded
	if s.focused_cand >= insert_at && n > 0 {
		s.focused_cand += 1
	}
	sync_cand_scroll_to_focus(s)
	return .None
}

// Inject:
// 1. Place-2 (index 1) particle-boundary alternate when focused segment is a displayed typed
//    word ending in or followed by an ambiguous particle key (`threads` <-> `threadと`,
//    `concurrentに` <-> `concurrenti`, etc.; Point 4).
// 2. Unbroken multi-segment typed runs around `s.focused_seg` (up to 3 plausible runs, best
//    first, BEFORE the segment's own typed letters; works with `model_off = true` too; Point 6).
@(private = "package")
inject_mixed_run_candidates :: proc(s: ^Session, seg_typed_idx: int) -> Error {
	if s == nil || len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	if s.comp.reading < 2 || s.typed.overflowed || s.typed.count < 2 {
		return .None
	}
	bm, bm_ok := extract_key_boundaries(s, s.settled_end)
	if !bm_ok {
		return .None
	}
	sg := s.display_segs[s.focused_seg]
	if sg.start < s.settled_end {
		return .None
	}

	// Check if focused segment (or whole-comp lead at index 0) is currently displaying typed ASCII.
	sg_buf: [64]u8
	sg_fbuf: [64]u8
	sg_typed, _, sg_hv, _, has_sg_typed := extract_span_typed(s, &bm, sg.start, sg.end, sg_buf[:], sg_fbuf[:], false)
	is_displayed_typed := (has_sg_typed && !sg_hv && len(sg_typed) >= 2 && sg.surface == sg_typed)
	is_lead_typed := len(s.seg_cands) > 0 &&
		(s.seg_cands[0].typed_slot == .First_Whole || s.seg_cands[0].typed_slot == .First_Seg)

	// 1. Place-2 particle-boundary alternate (Point 4).
	//    Check a FOLLOWING particle segment FIRST (`canvas` + `に` -> `canvasi` even though
	//    `canvas` itself ends in `s`), and check tail-particle split (`threads` -> `threadと`)
	//    when no particle follows!
	if is_displayed_typed || is_lead_typed {
		// Determine active span `[sp_s, sp_e)` of the leading typed word.
		sp_s := u16(0) if (is_lead_typed && s.seg_cands[0].typed_slot == .First_Whole) else sg.start
		sp_e := s.comp.reading if (is_lead_typed && s.seg_cands[0].typed_slot == .First_Whole) else sg.end
		if sp_e < bm.n_runes && is_ambiguous_particle_key_rune(bm.runes[sp_e]) && bm.bound_key[sp_e + 1] >= 0 {
			// Displayed `thread` + `と` (or `canvas` + `に` / `で` / `を`) -> offer `threads` / `canvasi` / `canvasw[` / `canvas)` at index 1 (place 2).
			// When a second trailing particle immediately follows (e.g. `canva` + `とは`), show the
			// combined `<extended><next_particle>` (`canvasは`) at index 1 with `span_split = sp_e + 1`.
			ebuf: [64]u8
			efbuf: [64]u8
			es, _, _, _, eok := extract_span_typed(s, &bm, sp_s, sp_e + 1, ebuf[:], efbuf[:], false)
			if eok && len(es) >= MIN_MIXED_SPAN_KEYS {
				if sp_e + 1 < bm.n_runes && is_trailing_kana_particle(bm.runes[sp_e + 1]) && bm.bound_key[sp_e + 2] >= 0 {
					nb0 := int(s.rune_offs[sp_e + 1])
					nb1 := int(s.rune_offs[sp_e + 2])
					p_kana := active_reading(s)[nb0:nb1]
					comb_buf: [80]u8
					if len(es) + len(p_kana) <= len(comb_buf) {
						copy(comb_buf[:len(es)], transmute([]u8)es)
						copy(comb_buf[len(es):len(es) + len(p_kana)], transmute([]u8)p_kana)
						if err := place_span_candidate(s, string(comb_buf[:len(es) + len(p_kana)]), 1, sp_s, sp_e + 2, sp_e + 1); err != .None {
							return err
						}
						return .None
					}
				}
				if err := place_span_candidate(s, es, 1, sp_s, sp_e + 1, 0); err != .None {
					return err
				}
				return .None
			}
		} else if sp_e > sp_s + 2 && is_ambiguous_particle_key_rune(bm.runes[sp_e - 1]) && bm.bound_key[sp_e - 1] >= 0 {
			// Displayed `threads` (no following particle) -> offer `threadと` at index 1 (place 2).
			pbuf: [64]u8
			pfbuf: [64]u8
			ps, _, phv, _, pok := extract_span_typed(s, &bm, sp_s, sp_e - 1, pbuf[:], pfbuf[:], false)
			if pok && !phv && len(ps) >= MIN_MIXED_SPAN_KEYS {
				pb0 := int(s.rune_offs[sp_e - 1])
				pb1 := int(s.rune_offs[sp_e])
				p_kana := active_reading(s)[pb0:pb1]
				comb_buf: [80]u8
				if len(ps) + len(p_kana) <= len(comb_buf) {
					copy(comb_buf[:len(ps)], transmute([]u8)ps)
					copy(comb_buf[len(ps):len(ps) + len(p_kana)], transmute([]u8)p_kana)
					if err := place_span_candidate(s, string(comb_buf[:len(ps) + len(p_kana)]), 1, sp_s, sp_e, sp_e - 1); err != .None {
						return err
					}
					return .None
				}
			}
		}
	}

	// 2. Unbroken multi-segment typed runs around `sg` (Point 6: `これはarchtype` -> `archtype`
	//    before `;farchtype` and before `ar` / `chtype`; works with `model_off = true` too!).
	if len(s.display_segs) < 2 {
		return .None
	}

	// Check if an adjacent segment is a displayed typed span (for single-key segment `と` after `thread`).
	adj_is_typed := false
	if s.focused_seg > 0 {
		prev_sg := s.display_segs[s.focused_seg - 1]
		tb: [64]u8; tfb: [64]u8
		if tw, _, _, _, tok := extract_span_typed(s, &bm, prev_sg.start, prev_sg.end, tb[:], tfb[:], false); tok && len(tw) >= 2 && prev_sg.surface == tw {
			adj_is_typed = true
		}
	}
	if !adj_is_typed && s.focused_seg + 1 < len(s.display_segs) {
		next_sg := s.display_segs[s.focused_seg + 1]
		tb: [64]u8; tfb: [64]u8
		if tw, _, _, _, tok := extract_span_typed(s, &bm, next_sg.start, next_sg.end, tb[:], tfb[:], false); tok && len(tw) >= 2 && next_sg.surface == tw {
			adj_is_typed = true
		}
	}

	// For a 1-key Japanese segment NOT adjacent to a typed span (e.g. `か` in `地理か`), keep its
	// own letter (`"t"`) at index 1 and place wider runs right after it (preserving single-key rule).
	is_one_key_jp := (sg.end == sg.start + 1) && !adj_is_typed
	insert_base := seg_typed_idx
	if is_one_key_jp {
		insert_base = max(seg_typed_idx, 2)
	} else {
		insert_base = clamp(seg_typed_idx, 1, max(1, len(s.seg_cands)))
	}

	// Collect up to 3 plausible multi-segment runs touching `[sg.start, sg.end)`:
	Run_Cand :: struct {
		start: u16,
		end:   u16,
		surf:  [64]u8,
		slen:  u8,
		score: f32,
	}
	runs: [6]Run_Cand
	n_runs := 0

	add_run :: proc(
		s: ^Session,
		bm: ^Key_Boundary_Map,
		runs: ^[6]Run_Cand,
		n_runs: ^int,
		rs: u16,
		re: u16,
		sg_start: u16,
		sg_end: u16,
	) {
		if rs >= re || re > bm.n_runes || rs < bm.tail_start {
			return
		}
		// Must strictly extend beyond the single segment `[sg_start, sg_end)` and touch it.
		if !(rs <= sg_start && re >= sg_end && (rs < sg_start || re > sg_end)) {
			return
		}
		// Do not duplicate the whole-composition candidate if already placed on segment 0.
		if s.focused_seg == 0 && rs == 0 && re == s.comp.reading && !s.typed.prefix_trimmed {
			return
		}
		// Never cross a hard user/settled constraint.
		for c in s.constraints {
			if c.value != "" && c.start < re && rs < c.end {
				return
			}
		}
		sbuf: [64]u8
		fbuf: [64]u8
		ss, _, hv, _, sok := extract_span_typed(s, bm, rs, re, sbuf[:], fbuf[:], false)
		if !sok || hv || len(ss) < MIN_MIXED_SPAN_KEYS || len(ss) > MAX_MIXED_SPAN_KEYS {
			return
		}
		for i in 0 ..< n_runs^ {
			if runs[i].start == rs && runs[i].end == re {
				return
			}
			if int(runs[i].slen) == len(ss) && string(runs[i].surf[:runs[i].slen]) == ss {
				return
			}
		}
		if n_runs^ >= len(runs^) {
			return
		}
		// Score run by cheap evidence: Latin trigram quality + clean boundaries + penalty for
		// leading/trailing stray symbols (`;` in `;farchtype`) or swallowing good Japanese segments.
		lat_nll, lat_cnt := latin_word_nll(ss)
		sc := f32(0)
		if lat_cnt >= 2 {
			sc += (3.5 - lat_nll) * 2.5
		}
		// Penalty for non-word symbols (like `;`, `'`, `,`) inside/at ends of the run.
		for bi in 0 ..< len(ss) {
			c := ss[bi]
			if !is_mixed_word_char(c) {
				sc -= 3.0
			}
		}
		if !is_mixed_allowed_start(ss[0]) { sc -= 2.5 }
		if !is_mixed_allowed_end(ss[len(ss) - 1]) { sc -= 2.5 }
		// Bonus when `rs` aligns cleanly with a Japanese segment start AND `re` aligns with a segment end
		// (or stops cleanly before a trailing particle).
		starts_on_seg := false
		ends_on_seg := false
		for dsg in s.display_segs {
			if dsg.start == rs { starts_on_seg = true }
			if dsg.end == re { ends_on_seg = true }
		}
		if starts_on_seg { sc += 1.8 }
		if ends_on_seg { sc += 1.5 }
		if re < bm.n_runes && (is_trailing_kana_particle(bm.runes[re]) || bm.voiced_rune[re]) {
			sc += 1.2
		}
		// Penalty if `rs` cuts into a preceding segment that starts at 0 and looks like a
		// multi-kana Japanese prefix (e.g. `これは` -> `b;f` where `;` is inside `これは`).
		for dsg in s.display_segs {
			if dsg.start < rs && rs < dsg.end {
				sc -= 2.0
			}
			if dsg.start < re && re < dsg.end {
				sc -= 1.5
			}
		}
		rc := Run_Cand{start = rs, end = re, slen = u8(len(ss)), score = sc}
		copy(rc.surf[:len(ss)], transmute([]u8)ss)
		runs[n_runs^] = rc
		n_runs^ += 1
	}

	// Candidate 1: Maximal pure word-char (`alnum` + inner symbols) unbroken run around `sg`.
	max_l, max_r := maximal_unbroken_span(s, &bm, sg.start, sg.end)
	add_run(s, &bm, &runs, &n_runs, max_l, max_r, sg.start, sg.end)

	// Candidate 2: Trimmed to clean Japanese segment boundaries inside `[max_l, max_r]`
	// (e.g. for `これはarchtype` = `b;farchtype`, `max_l` stops after `;` at `f` (`[2, 11)` = `farchtype`),
	// while segment 1 starts at `[3, 11)` = `archtype`!).
	seg_l := max_l
	for dsg in s.display_segs {
		if dsg.start >= max_l && dsg.start <= sg.start && dsg.start > seg_l {
			// Check if dsg.start is the first segment boundary strictly after max_l (leaving good
			// Japanese prefix before it, like `これは` `[0, 3)`).
			seg_l = dsg.start
			add_run(s, &bm, &runs, &n_runs, seg_l, max_r, sg.start, sg.end)
		}
	}
	// Also try trimming trailing particle off `max_r` (e.g. `archtype` before `です` / `に`).
	if max_r > sg.end && is_trailing_kana_particle(bm.runes[max_r - 1]) && bm.bound_key[max_r - 1] >= 0 {
		add_run(s, &bm, &runs, &n_runs, max_l, max_r - 1, sg.start, sg.end)
		if seg_l > max_l {
			add_run(s, &bm, &runs, &n_runs, seg_l, max_r - 1, sg.start, sg.end)
		}
	}
	// Also try trimming to display segment end right before a trailing Japanese suffix (e.g. `です`).
	for dsg in s.display_segs {
		if dsg.end >= sg.end && dsg.end < max_r {
			add_run(s, &bm, &runs, &n_runs, seg_l, dsg.end, sg.start, sg.end)
			if seg_l != max_l {
				add_run(s, &bm, &runs, &n_runs, max_l, dsg.end, sg.start, sg.end)
			}
		}
	}

	// Candidate 3: Wider run extending left across one adjacent non-voicing printable ASCII key
	// (e.g. `;farchtype` from `[1, 11)` so the user still has the wider run after `archtype`).
	if max_l > bm.tail_start {
		wider_l := max_l - 1
		if bm.bound_key[wider_l] >= 0 && !bm.voiced_rune[wider_l] {
			add_run(s, &bm, &runs, &n_runs, wider_l, max_r, sg.start, sg.end)
		}
	}

	if n_runs == 0 {
		return .None
	}

	// Sort descending by cheap score and offer top 3 plausible runs BEFORE segment's own letters!
	for i := 1; i < n_runs; i += 1 {
		cur := runs[i]
		j := i - 1
		for j >= 0 && runs[j].score < cur.score {
			runs[j + 1] = runs[j]
			j -= 1
		}
		runs[j + 1] = cur
	}
	limit := min(n_runs, 3)
	sg_nll, sg_lcnt := latin_word_nll(sg_typed)
	before_inserted := 0
	for i in 0 ..< limit {
		r := runs[i]
		rs_str := string(r.surf[:r.slen])
		nll, lcnt := latin_word_nll(rs_str)
		has_sig := false
		for bi in 0 ..< len(rs_str) {
			c := rs_str[bi]
			if (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || is_mixed_inner_symbol(c) {
				has_sig = true
				break
			}
		}
		// Place a wider run AFTER the segment's own typed letters when the wider run is
		// clearly worse non-Latin gibberish (e.g. swallowing preceding `fd` keys into `fdfdalt`)
		// than the segment's own typed letters.
		worse_gibberish := !has_sig && (lcnt < 2 || nll > 3.6) &&
			((s.focused_seg > 0 && r.start == 0 && r.end == s.comp.reading) ||
			 (has_sg_typed && sg_lcnt >= 2 && nll > sg_nll + 0.6))
		target: int
		if worse_gibberish {
			target = max(insert_base + before_inserted + 1, 2)
		} else {
			target = insert_base + before_inserted
			before_inserted += 1
		}
		if err := place_span_candidate(s, rs_str, target, r.start, r.end, 0); err != .None {
			return err
		}
	}
	return .None
}

// Build preview text into `s.mixed_preview_buf` for a `Seg_Candidate` with `span_end > span_start`,
// leaving `s.display_segs` untouched so Escape restores cleanly!
@(private = "package")
preview_typed_span_candidate :: proc(s: ^Session, cand: Seg_Candidate) -> Error {
	if s == nil || cand.span_end <= cand.span_start || cand.span_end > s.comp.reading {
		return .None
	}
	rd := active_reading(s)
	// Build constraints replacing `[span_start, span_end)` with `cand` (or `[span_start, span_split)` for split).
	fix_end := cand.span_split if (cand.span_split > cand.span_start && cand.span_split < cand.span_end) else cand.span_end
	fix_val := cand.surface
	if cand.span_split > cand.span_start && cand.span_split < cand.span_end {
		// Extract the typed prefix before the particle rune.
		bm, bm_ok := extract_key_boundaries(s, s.settled_end)
		if bm_ok {
			sbuf: [64]u8; fbuf: [64]u8
			if ps, _, _, _, pok := extract_span_typed(s, &bm, cand.span_start, cand.span_split, sbuf[:], fbuf[:], false); pok && len(ps) > 0 {
				fix_val = ps
			}
		}
	}

	cs_buf: [segs.MAX_SEGMENTS]Constraint
	cs_n := 0
	for c in s.constraints {
		if c.start < cand.span_end && cand.span_start < c.end {
			continue
		}
		if cs_n < len(cs_buf) {
			cs_buf[cs_n] = c
			cs_n += 1
		}
	}
	if cs_n < len(cs_buf) {
		p := translit_pos_id(s.eng, fix_val, cand.kind) if s.eng != nil else u16(0)
		cs_buf[cs_n] = Constraint{
			start = cand.span_start,
			end   = fix_end,
			value = fix_val,
			lid   = p,
			rid   = p,
		}
		cs_n += 1
	}

	surf_out := ""
	cres, cerr := convert(s.eng, rd, cs_buf[:cs_n], s.bos_rid, 1, false, s.allocator)
	if cerr == .None && len(cres.candidates) > 0 {
		defer free_convert_result(&cres, s.allocator)
		surf_out = cres.candidates[0].surface
		if len(surf_out) <= len(s.mixed_preview_buf) {
			pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
			if rerr := reserve(&s.out_marked.buf, len(surf_out) + pend_n); rerr != .None {
				return .Out_Of_Memory
			}
			copy(s.mixed_preview_buf[:len(surf_out)], transmute([]u8)surf_out)
			s.mixed_preview_len = len(surf_out)
			s.mixed_span_preview = true
			return .None
		}
	} else if cerr == .None {
		free_convert_result(&cres, s.allocator)
	}
	return .None
}

// Apply a multi-segment typed-run or particle-split candidate (`cand.span_end > cand.span_start`):
// merges touched segments into one fixed segment (or splits at `span_split`) and re-converts
// the Japanese left and right of it in the new noun context (Point 3, Point 4, Point 6).
@(private = "package")
apply_typed_span_choice :: proc(s: ^Session, cand: Seg_Candidate) -> Error {
	if s == nil || cand.span_end <= cand.span_start || cand.span_end > s.comp.reading {
		return .None
	}
	fix_end := cand.span_split if (cand.span_split > cand.span_start && cand.span_split < cand.span_end) else cand.span_end
	fix_buf: [64]u8
	fix_val := cand.surface
	if cand.span_split > cand.span_start && cand.span_split < cand.span_end {
		bm, bm_ok := extract_key_boundaries(s, s.settled_end)
		if bm_ok {
			fbuf: [64]u8
			if ps, _, _, _, pok := extract_span_typed(s, &bm, cand.span_start, cand.span_split, fix_buf[:], fbuf[:], false); pok && len(ps) > 0 {
				fix_val = ps
			}
		}
	}

	// Remove any overlapping constraints and decided_mixed in [span_start, span_end).
	decided_mixed_remove_overlapping(s, cand.span_start, cand.span_end)
	ci := 0
	for ci < len(s.constraints) {
		c := s.constraints[ci]
		if c.start < cand.span_end && cand.span_start < c.end {
			if c.value != "" do delete(c.value, s.allocator)
			ordered_remove(&s.constraints, ci)
		} else {
			ci += 1
		}
	}

	p := translit_pos_id(s.eng, fix_val, cand.kind) if s.eng != nil else u16(0)
	if uerr := upsert_constraint(s, cand.span_start, fix_end, fix_val, p, p, false); uerr != .None {
		return .Out_Of_Memory
	}
	// If splitting off a trailing particle (`thread` + `と`), also keep `[span_split, span_end)`
	// as its own particle boundary so the particle stays clean.
	if cand.span_split > cand.span_start && cand.span_split < cand.span_end {
		pb0 := int(s.rune_offs[cand.span_split])
		pb1 := int(s.rune_offs[cand.span_end])
		p_kana := active_reading(s)[pb0:pb1]
		if uerr2 := upsert_constraint(s, cand.span_split, cand.span_end, p_kana, 0, 0, false); uerr2 != .None {
			return .Out_Of_Memory
		}
	}

	s.mixed_span_preview = false
	s.whole_comp_preview = false
	s.raw_last_seg = false
	if cerr := run_conversion(s, false); cerr != .None {
		return cerr
	}
	for i in 0 ..< len(s.display_segs) {
		if s.display_segs[i].start == cand.span_start {
			s.focused_seg = i
			break
		}
	}
	return .None
}

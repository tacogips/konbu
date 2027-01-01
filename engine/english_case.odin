package engine

// Offers a typed English word also in capitals and with a capital first letter (`github`, `GITHUB`,
// `Github`). The word as it was typed keeps its place before them.


MIN_CASE_WORD_LEN :: 2

@(private = "file")
Letter_Case :: enum u8 {
	Upper,
	Title,
	Lower,
}

// A word which starts with a letter and has only letters and digits (`github`, `mp3`).
@(private = "file")
has_letter_cases :: proc "contextless" (word: string) -> bool {
	if len(word) < MIN_CASE_WORD_LEN || !is_ascii_letter(word[0]) {
		return false
	}
	for i in 1 ..< len(word) {
		if !is_ascii_alnum(word[i]) do return false
	}
	return true
}

@(private = "file")
write_letter_case :: proc "contextless" (word: string, form: Letter_Case, buf: []u8) -> string {
	if len(word) > len(buf) {
		return ""
	}
	for i in 0 ..< len(word) {
		c := word[i]
		upper := form == .Upper || (form == .Title && i == 0)
		if upper && c >= 'a' && c <= 'z' {
			c -= 'a' - 'A'
		} else if !upper && c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		buf[i] = c
	}
	return string(buf[:len(word)])
}

@(private = "file")
typed_word_index :: proc(s: ^Session, word: string, whole, single_seg: bool) -> int {
	for c, i in s.seg_cands {
		if c.surface == word && (c.whole_comp == whole || single_seg) do return i
	}
	return -1
}

// First index from `from` on which is not another reading of the typed keys.
@(private = "file")
skip_same_keys :: proc(s: ^Session, word: string, from: int) -> int {
	for i in from ..< len(s.seg_cands) {
		c := s.seg_cands[i]
		// `threadと` and `benchmarkk` for `thread` and `benchmark`, but not the part `downloa` of `download`.
		other_span := c.span_end > c.span_start && (c.span_split > 0 || len(c.surface) > len(word))
		if !other_span && c.typed_slot == .None && !english_split_candidate_valid(word, c.surface) do return i
	}
	return len(s.seg_cands)
}

// Place the forms behind the typed word and the other readings of the same keys (split words,
// `threadと`), when the list is about an English word. If the keys are also a Japanese word, that word
// stays second. Where Japanese leads (`kyou`), the forms go to the end of the list, so that no Japanese
// candidate moves down.
@(private = "package")
inject_letter_case_candidates :: proc(s: ^Session) -> Error {
	if s == nil || s.comp.secure || len(s.seg_cands) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	sg := s.display_segs[s.focused_seg]
	single_seg := len(s.display_segs) == 1 && sg.start == 0 && sg.end == s.comp.reading
	buf: [MAX_TYPED_KEYS]u8
	word, _, ok := typed_keys_span(s, sg.start, sg.end, buf[:], min_len = MIN_CASE_WORD_LEN)
	whole := false
	base := typed_word_index(s, word, whole, single_seg) if ok else -1
	if base != 0 && !single_seg && s.focused_seg == 0 && !s.typed.prefix_trimmed {
		// The Japanese of the first segment leads, or the whole text is one English word.
		word, _, ok = typed_keys_span(s, 0, s.comp.reading, buf[:], min_len = MIN_CASE_WORD_LEN)
		whole = true
		base = typed_word_index(s, word, whole, single_seg) if ok else -1
	}
	if base < 0 || !has_letter_cases(word) {
		return .None
	}
	// Keys which are complete kana (`ちりか` for `alt`) can also be Japanese, `ぎthub` cannot.
	japanese := s.kana_mode || romaji_forms_complete_kana(s)
	english := base == 0 || english_split_candidate_valid(word, s.seg_cands[0].surface) || (single_seg && !is_plausible_japanese(s))
	at := len(s.seg_cands)
	if english {
		at = skip_same_keys(s, word, base + 1)
		if base == 0 && japanese do at = skip_same_keys(s, word, min(at + 1, len(s.seg_cands)))
	}
	form_buf: [MAX_TYPED_KEYS]u8
	for form in Letter_Case {
		cased := write_letter_case(word, form, form_buf[:])
		if len(cased) == 0 || cased == word {
			continue
		}
		if err := place_typed_candidate(s, cased, at, .None, whole); err != .None {
			return err
		}
		for &c, i in s.seg_cands {
			if c.surface != cased || c.whole_comp != whole do continue
			c.case_form = true
			if i == at do at += 1
			break
		}
	}
	return .None
}

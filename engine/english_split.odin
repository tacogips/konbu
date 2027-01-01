package engine

import "core:strings"

// Splitting joined English words by conversion (TASK.md Section 4):
// - Pure, provider-injected algorithm (macOS NSSpellChecker in production, fake provider in tests).
// - Preserves exact typed letters in the same order and case, adding only spaces or hyphens.
// - At most ENGLISH_SPLIT_MAX_CANDS (3) split candidates per word.
// - Bounded length (<= 40 letters) and bounded check_word calls (<= 160 per word).
// - Fewest words first; no one-letter part except `a`/`A` (not trailing) and `I` (or `i` in
//   all-lowercase words, not trailing).
// - Order: split comes first ONLY if the joined form is NOT a known word itself.
//   Single words (`javascript`, `screenshot`, `laptop`) and unsplittable names/identifiers
//   (`konbu`, `macOS`, `iPhone`) stay first as typed.

ENGLISH_SPLIT_MIN_LEN         :: 4
ENGLISH_SPLIT_MAX_LEN         :: 40
ENGLISH_SPLIT_MAX_CANDS       :: 3
ENGLISH_SPLIT_MAX_PARTS       :: 6
ENGLISH_SPLIT_MAX_CHECK_CALLS :: 160
ENGLISH_SPLIT_MAX_GUESSES     :: 16

Spell_Checker :: struct {
	ctx:             rawptr,
	check_word:      proc(ctx: rawptr, word: string) -> (known: bool, ok: bool),
	guesses:         proc(ctx: rawptr, word: string, out_bufs: [][]u8, out_lens: []int) -> (count: int, ok: bool),
	max_check_calls: int,
}

English_Split_Result :: struct {
	word_buf:        [ENGLISH_SPLIT_MAX_LEN]u8,
	word_len:        u8,
	joined_is_known: bool, // true -> as-typed stays before splits; false -> top split may lead as-typed
	cands:           [ENGLISH_SPLIT_MAX_CANDS][ENGLISH_SPLIT_MAX_LEN * 2]u8,
	cand_lens:       [ENGLISH_SPLIT_MAX_CANDS]u8,
	count:           int,
	calls_used:      int,
	checker_ok:      bool,
}

english_split_word :: proc "contextless" (r: ^English_Split_Result) -> string {
	if r == nil || r.word_len == 0 {
		return ""
	}
	return string(r.word_buf[:r.word_len])
}

english_split_cand :: proc "contextless" (r: ^English_Split_Result, i: int) -> string {
	if r == nil || i < 0 || i >= r.count || i >= ENGLISH_SPLIT_MAX_CANDS {
		return ""
	}
	return string(r.cands[i][:r.cand_lens[i]])
}

// True iff `w` is an ASCII-letter-only word within `[ENGLISH_SPLIT_MIN_LEN, ENGLISH_SPLIT_MAX_LEN]`.
is_english_split_eligible :: proc "contextless" (w: string) -> bool {
	if len(w) < ENGLISH_SPLIT_MIN_LEN || len(w) > ENGLISH_SPLIT_MAX_LEN {
		return false
	}
	for i in 0 ..< len(w) {
		c := w[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
			return false
		}
	}
	return true
}

@(private = "file")
ascii_lower_byte :: proc "contextless" (c: u8) -> u8 {
	return c + ('a' - 'A') if (c >= 'A' && c <= 'Z') else c
}

@(private = "file")
is_all_lower_ascii :: proc "contextless" (w: string) -> bool {
	for i in 0 ..< len(w) {
		if w[i] < 'a' || w[i] > 'z' {
			return false
		}
	}
	return len(w) > 0
}

@(private = "file")
is_ascii_upper_byte :: proc "contextless" (c: u8) -> bool {
	return c >= 'A' && c <= 'Z'
}

@(private = "file")
is_ascii_lower_byte :: proc "contextless" (c: u8) -> bool {
	return c >= 'a' && c <= 'z'
}

// One-letter part rule: no 1-letter part except `a`/`A` (not at end) and `I`
// (or lowercase `i` only in all-lowercase inputs and not at end, so `iPhone`/`iPad` never split).
@(private = "file")
one_letter_part_allowed :: proc "contextless" (ch: u8, all_lower: bool, is_last: bool) -> bool {
	if is_last {
		return false
	}
	if ch == 'a' || ch == 'A' || ch == 'I' {
		return true
	}
	if ch == 'i' && all_lower {
		return true
	}
	return false
}

// Project a spell-checker guess onto `typed`, verifying that `guess` consists ONLY of the
// exact letters of `typed` in the same order (case-insensitively) plus `' '` or `'-'`
// separators, and obeys the one-letter part rule.
// Returns `(out_str, has_sep, ok)`:
// - `has_sep == false && ok == true` means `guess` equals `typed` case-insensitively (proving `typed` is a known word!).
// - `has_sep == true && ok == true` writes the case-preserved split into `out_buf`.
@(private = "file")
project_guess_onto_typed :: proc(
	typed: string,
	guess: string,
	out_buf: []u8,
) -> (out_str: string, has_sep: bool, ok: bool) {
	if len(typed) == 0 || len(guess) == 0 || len(out_buf) < len(typed) * 2 {
		return "", false, false
	}
	all_lower := is_all_lower_ascii(typed)
	ti := 0
	opos := 0
	prev_sep := true
	part_start := 0
	parts := 0

	for gi := 0; gi < len(guess); gi += 1 {
		gc := guess[gi]
		if gc == ' ' || gc == '-' {
			if prev_sep || ti == 0 {
				return "", false, false
			}
			part_len := ti - part_start
			if part_len == 1 && !one_letter_part_allowed(typed[part_start], all_lower, false) {
				return "", false, false
			}
			if opos >= len(out_buf) {
				return "", false, false
			}
			out_buf[opos] = gc
			opos += 1
			prev_sep = true
			has_sep = true
			part_start = ti
			parts += 1
			continue
		}
		if ti >= len(typed) {
			return "", false, false
		}
		if ascii_lower_byte(gc) != ascii_lower_byte(typed[ti]) {
			return "", false, false
		}
		if opos >= len(out_buf) {
			return "", false, false
		}
		out_buf[opos] = typed[ti]
		opos += 1
		ti += 1
		prev_sep = false
	}
	if prev_sep || ti != len(typed) {
		return "", false, false
	}
	last_len := ti - part_start
	if has_sep && last_len == 1 && !one_letter_part_allowed(typed[part_start], all_lower, true) {
		return "", false, false
	}
	return string(out_buf[:opos]), has_sep, true
}

// Verify strict candidate invariant: stripping `' '` and `'-'` yields exact `typed` (same case),
// at least one separator, no leading/trailing/adjacent separators.
english_split_candidate_valid :: proc "contextless" (typed: string, cand: string) -> bool {
	if len(typed) == 0 || len(cand) <= len(typed) {
		return false
	}
	ti := 0
	prev_sep := true
	has_sep := false
	for i in 0 ..< len(cand) {
		c := cand[i]
		if c == ' ' || c == '-' {
			if prev_sep {
				return false
			}
			prev_sep = true
			has_sep = true
		} else {
			if ti >= len(typed) || c != typed[ti] {
				return false
			}
			ti += 1
			prev_sep = false
		}
	}
	return has_sep && !prev_sep && ti == len(typed)
}

@(private = "file")
push_split_cand :: proc(res: ^English_Split_Result, typed: string, cand: string) {
	if res == nil || res.count >= ENGLISH_SPLIT_MAX_CANDS {
		return
	}
	if !english_split_candidate_valid(typed, cand) || len(cand) > len(res.cands[0]) {
		return
	}
	for i in 0 ..< res.count {
		if english_split_cand(res, i) == cand {
			return
		}
	}
	n := copy(res.cands[res.count][:], transmute([]u8)cand)
	res.cand_lens[res.count] = u8(n)
	res.count += 1
}

// Common short tech tokens that NSSpellChecker may not list as lowercase dictionary words
// (e.g. "git", "github", "api", "sql", "macos") while genuinely appearing in compound terms
// like `githubactions` and `gitcommit`.
@(private = "file")
is_builtin_known_split_part :: proc(lower_part: string) -> bool {
	switch lower_part {
	case "git", "github", "api", "app", "cli", "cpu", "css", "gpu", "gui",
	     "html", "http", "https", "ios", "json", "jwt", "linux", "macos",
	     "npm", "oauth", "pdf", "sdk", "sql", "ssh", "tcp", "tls", "udp",
	     "ui", "uri", "url", "usb", "utf", "ux", "vim", "web", "wifi", "xml", "yaml":
		return true
	}
	return false
}

// True iff `w` has a single leading uppercase letter and all remaining letters lowercase
// (e.g. `Cloudflare`, `Homebrew`, `Raycast`, `Tailscale`), unlike CamelCase (`MachineLearning`)
// or all-lowercase (`machinelearning`). Proper nouns / product names follow this pattern.
@(private = "file")
is_title_case_ascii :: proc "contextless" (w: string) -> bool {
	if len(w) < 2 || !is_ascii_upper_byte(w[0]) {
		return false
	}
	for i in 1 ..< len(w) {
		if !is_ascii_lower_byte(w[i]) {
			return false
		}
	}
	return true
}

// Reject obscure 2-letter fragments that AppleSpell sometimes accepts as abbreviations
// (e.g. "st", "nd", "rd", "th", "co", "re", "ex", "al", "el", "la", "le", "de", "en", "di", "bi", "tri")
// by requiring 2-letter parts in the DP splitter to be genuine common English 2-letter words.
@(private = "file")
is_allowed_two_letter_word :: proc(lower_part: string) -> bool {
	switch lower_part {
	case "am", "an", "as", "at", "be", "by", "do", "go", "he", "hi",
	     "if", "in", "is", "it", "me", "my", "no", "of", "ok", "on",
	     "or", "so", "to", "up", "us", "we", "ui", "ux", "io", "id", "os", "ai", "db", "ip":
		return true
	}
	return false
}

@(private = "file")
Split_Memo :: struct {
	checker:   ^Spell_Checker,
	typed:     string,
	lower_buf: [ENGLISH_SPLIT_MAX_LEN]u8,
	lower:     string,
	all_lower: bool,
	calls:     int,
	max_calls: int,
	failed:    bool,
	// 0 = unqueried, 1 = false, 2 = true
	memo:      [ENGLISH_SPLIT_MAX_LEN + 1][ENGLISH_SPLIT_MAX_LEN + 1]u8,
}

@(private = "file")
memo_part_known :: proc(m: ^Split_Memo, s: int, e: int) -> bool {
	if m == nil || s < 0 || e <= s || e > len(m.typed) {
		return false
	}
	if cached := m.memo[s][e]; cached != 0 {
		return cached == 2
	}
	plen := e - s
	is_last := (e == len(m.typed))
	if plen == 1 {
		ok := one_letter_part_allowed(m.typed[s], m.all_lower, is_last)
		m.memo[s][e] = 2 if ok else 1
		return ok
	}
	lsub := m.lower[s:e]
	if plen == 2 {
		ok := is_allowed_two_letter_word(lsub)
		m.memo[s][e] = 2 if ok else 1
		return ok
	}
	if is_builtin_known_split_part(lsub) {
		m.memo[s][e] = 2
		return true
	}
	if m.calls >= m.max_calls || m.failed || m.checker == nil || m.checker.check_word == nil {
		return false
	}
	// Check lowercase part with spell checker (exact case if CamelCase part starts uppercase).
	m.calls += 1
	known, ok := m.checker.check_word(m.checker.ctx, lsub)
	if !ok {
		m.failed = true
		return false
	}
	if !known && is_ascii_upper_byte(m.typed[s]) && m.typed[s:e] != lsub && m.calls < m.max_calls {
		m.calls += 1
		k2, ok2 := m.checker.check_word(m.checker.ctx, m.typed[s:e])
		if !ok2 {
			m.failed = true
			return false
		}
		known = k2
	}
	m.memo[s][e] = 2 if known else 1
	return known
}

@(private = "file")
format_cuts :: proc(typed: string, cuts: []int, sep: u8, buf: []u8) -> (string, bool) {
	pos := 0
	prev := 0
	for c in cuts {
		if c <= prev || c > len(typed) {
			return "", false
		}
		if prev > 0 {
			if pos >= len(buf) do return "", false
			buf[pos] = sep
			pos += 1
		}
		seg := typed[prev:c]
		if pos + len(seg) > len(buf) do return "", false
		copy(buf[pos:pos + len(seg)], transmute([]u8)seg)
		pos += len(seg)
		prev = c
	}
	if prev != len(typed) {
		return "", false
	}
	return string(buf[:pos]), true
}

// Extract CamelCase part endpoints (e.g. "MachineLearning" -> [7, 15], "FaceToFace" -> [4, 6, 10]).
@(private = "file")
extract_camel_cuts :: proc(typed: string, out_cuts: []int) -> int {
	n := len(typed)
	if n < ENGLISH_SPLIT_MIN_LEN {
		return 0
	}
	cnt := 0
	for i := 1; i < n; i += 1 {
		prev := typed[i - 1]
		cur := typed[i]
		is_boundary := (is_ascii_lower_byte(prev) && is_ascii_upper_byte(cur)) ||
			(i + 1 < n && is_ascii_upper_byte(prev) && is_ascii_upper_byte(cur) && is_ascii_lower_byte(typed[i + 1]))
		if is_boundary {
			if cnt + 1 >= len(out_cuts) {
				return 0
			}
			out_cuts[cnt] = i
			cnt += 1
		}
	}
	if cnt == 0 {
		return 0
	}
	out_cuts[cnt] = n
	cnt += 1
	return cnt
}

// Breadth-first layered DP over `k = 2 .. ENGLISH_SPLIT_MAX_PARTS` parts:
// finds the partition with FEWEST words first, breaking ties among equal part counts by
// maximizing sum of squared part lengths (prefers balanced real words over short fragments).
@(private = "file")
dp_find_best_split :: proc(m: ^Split_Memo, out_cuts: []int) -> (n_parts: int, found: bool) {
	n := len(m.typed)
	if n < ENGLISH_SPLIT_MIN_LEN || n > ENGLISH_SPLIT_MAX_LEN {
		return 0, false
	}

	// Best path to position `pos` using exactly `k` words.
	// `prev_cut[k][pos]` = start index of the k-th word ending at `pos` (-1 if unreachable).
	prev_cut: [ENGLISH_SPLIT_MAX_PARTS + 1][ENGLISH_SPLIT_MAX_LEN + 1]i8
	score: [ENGLISH_SPLIT_MAX_PARTS + 1][ENGLISH_SPLIT_MAX_LEN + 1]i32
	for k in 0 ..= ENGLISH_SPLIT_MAX_PARTS {
		for i in 0 ..= n {
			prev_cut[k][i] = -1
			score[k][i] = -1
		}
	}
	prev_cut[0][0] = 0
	score[0][0] = 0

	// Layer 1: find all valid 1-word prefixes `word[0:e]` (e < n).
	// Try longer prefixes first so likely real words are checked well within the call budget.
	for e := n - 1; e >= 1; e -= 1 {
		if m.calls >= m.max_calls || m.failed {
			break
		}
		if memo_part_known(m, 0, e) {
			prev_cut[1][e] = 0
			score[1][e] = i32(e * e)
		}
	}

	// Layers k = 2 .. ENGLISH_SPLIT_MAX_PARTS:
	// First test closing transitions directly to `n` so `k = 2` finishes in minimal calls!
	for k := 2; k <= ENGLISH_SPLIT_MAX_PARTS; k += 1 {
		if m.calls >= m.max_calls || m.failed {
			break
		}
		// Check transitions from layer (k-1) directly to `n` (preferring higher-scored prefixes).
		best_s := -1
		best_sc: i32 = -1
		for s := 1; s < n; s += 1 {
			if prev_cut[k - 1][s] < 0 {
				continue
			}
			if m.calls >= m.max_calls || m.failed {
				break
			}
			if memo_part_known(m, s, n) {
				plen := n - s
				sc := score[k - 1][s] + i32(plen * plen)
				if sc > best_sc {
					best_sc = sc
					best_s = s
				}
			}
		}
		if best_s > 0 {
			prev_cut[k][n] = i8(best_s)
			score[k][n] = best_sc
			// Reconstruct cuts backwards.
			pos := n
			for step := k - 1; step >= 0; step -= 1 {
				out_cuts[step] = pos
				pos = int(prev_cut[step + 1][pos])
			}
			return k, true
		}

		// No k-word finish yet: expand intermediate prefixes for layer k (if k < max).
		if k < ENGLISH_SPLIT_MAX_PARTS {
			for s := 1; s < n - 1; s += 1 {
				if prev_cut[k - 1][s] < 0 {
					continue
				}
				for e := n - 1; e > s; e -= 1 {
					if m.calls >= m.max_calls || m.failed {
						break
					}
					if memo_part_known(m, s, e) {
						plen := e - s
						sc := score[k - 1][s] + i32(plen * plen)
						if sc > score[k][e] {
							score[k][e] = sc
							prev_cut[k][e] = i8(s)
						}
					}
				}
			}
		}
	}

	return 0, false
}

// Split a joined English word using `checker` (`guesses` first, then bounded DP over `check_word`).
// Never mutates the spell checker, never logs, and never allocates.
split_english_word :: proc(word: string, checker: ^Spell_Checker) -> English_Split_Result {
	res := English_Split_Result{}
	if !is_english_split_eligible(word) || checker == nil || checker.check_word == nil {
		return res
	}
	res.word_len = u8(copy(res.word_buf[:], transmute([]u8)word))

	m := Split_Memo{
		checker   = checker,
		typed     = word,
		all_lower = is_all_lower_ascii(word),
		max_calls = checker.max_check_calls if checker.max_check_calls > 0 else ENGLISH_SPLIT_MAX_CHECK_CALLS,
	}
	for i in 0 ..< len(word) {
		m.lower_buf[i] = ascii_lower_byte(word[i])
	}
	m.lower = string(m.lower_buf[:len(word)])

	// 1. Check whether the joined form is itself a known single word.
	m.calls += 1
	known, ok := checker.check_word(checker.ctx, word)
	if !ok {
		res.calls_used = m.calls
		return res
	}
	res.checker_ok = true
	if known {
		res.joined_is_known = true
	} else if !m.all_lower && m.calls < m.max_calls {
		// Also check lowercase spelling so e.g. capitalized "Laptop" or "Software" is recognized as known.
		m.calls += 1
		k_low, ok_low := checker.check_word(checker.ctx, m.lower)
		if ok_low && k_low {
			res.joined_is_known = true
		}
	}
	// Product-name / proper-noun safety ("if unsure, as typed first"):
	// TitleCase words (single leading capital, rest lowercase) stay first as typed,
	// with any splits placed after them.
	if !res.joined_is_known && is_title_case_ascii(word) {
		res.joined_is_known = true
	}

	// 2. Ask `NSSpellChecker.guesses` first (fast 2-word compound splits + capitalization check).
	space_cands: [ENGLISH_SPLIT_MAX_CANDS][ENGLISH_SPLIT_MAX_LEN * 2]u8
	space_lens: [ENGLISH_SPLIT_MAX_CANDS]u8
	space_n := 0
	hyphen_cands: [ENGLISH_SPLIT_MAX_CANDS][ENGLISH_SPLIT_MAX_LEN * 2]u8
	hyphen_lens: [ENGLISH_SPLIT_MAX_CANDS]u8
	hyphen_n := 0

	if checker.guesses != nil {
		g_storage: [ENGLISH_SPLIT_MAX_GUESSES][128]u8
		g_slices: [ENGLISH_SPLIT_MAX_GUESSES][]u8
		g_lens: [ENGLISH_SPLIT_MAX_GUESSES]int
		for i in 0 ..< ENGLISH_SPLIT_MAX_GUESSES {
			g_slices[i] = g_storage[i][:]
		}
		gn, gok := checker.guesses(checker.ctx, word, g_slices[:], g_lens[:])
		if gok {
			res.checker_ok = true
			proj_buf: [ENGLISH_SPLIT_MAX_LEN * 2]u8
			for i in 0 ..< min(gn, ENGLISH_SPLIT_MAX_GUESSES) {
				gstr := string(g_storage[i][:g_lens[i]])
				pstr, has_sep, pok := project_guess_onto_typed(word, gstr, proj_buf[:])
				if !pok {
					continue
				}
				if !has_sep {
					// Guess matched exact letters with different capitalization (e.g. "javascript" -> "JavaScript"):
					// the joined form IS a known single word!
					res.joined_is_known = true
					continue
				}
				if strings.index_byte(pstr, '-') >= 0 && strings.index_byte(pstr, ' ') < 0 {
					if hyphen_n < ENGLISH_SPLIT_MAX_CANDS {
						dup := false
						for h in 0 ..< hyphen_n {
							if string(hyphen_cands[h][:hyphen_lens[h]]) == pstr { dup = true; break }
						}
						if !dup {
							hyphen_lens[hyphen_n] = u8(copy(hyphen_cands[hyphen_n][:], transmute([]u8)pstr))
							hyphen_n += 1
						}
					}
				} else {
					if space_n < ENGLISH_SPLIT_MAX_CANDS {
						dup := false
						for sp in 0 ..< space_n {
							if string(space_cands[sp][:space_lens[sp]]) == pstr { dup = true; break }
						}
						if !dup {
							space_lens[space_n] = u8(copy(space_cands[space_n][:], transmute([]u8)pstr))
							space_n += 1
						}
					}
				}
			}
		}
	}

	// 3. CamelCase fast path (e.g. `MachineLearning` -> `Machine Learning`, `FaceToFace` -> `Face To Face`).
	camel_cuts: [ENGLISH_SPLIT_MAX_PARTS]int
	n_camel := extract_camel_cuts(word, camel_cuts[:])
	if space_n == 0 && n_camel >= 2 {
		all_ok := true
		prev := 0
		for ci in 0 ..< n_camel {
			if !memo_part_known(&m, prev, camel_cuts[ci]) {
				all_ok = false
				break
			}
			prev = camel_cuts[ci]
		}
		if all_ok {
			fbuf: [ENGLISH_SPLIT_MAX_LEN * 2]u8
			if sstr, fok := format_cuts(word, camel_cuts[:n_camel], ' ', fbuf[:]); fok && space_n < ENGLISH_SPLIT_MAX_CANDS {
				space_lens[space_n] = u8(copy(space_cands[space_n][:], transmute([]u8)sstr))
				space_n += 1
			}
			if n_camel == 2 && hyphen_n == 0 {
				if hstr, hok := format_cuts(word, camel_cuts[:n_camel], '-', fbuf[:]); hok && hyphen_n < ENGLISH_SPLIT_MAX_CANDS {
					hyphen_lens[hyphen_n] = u8(copy(hyphen_cands[hyphen_n][:], transmute([]u8)hstr))
					hyphen_n += 1
				}
			}
		}
	}

	// 4. Bounded DP search over `check_word` when `guesses` gave no space split (3+ words, tech terms, etc.).
	if space_n == 0 && !m.failed {
		dp_cuts: [ENGLISH_SPLIT_MAX_PARTS]int
		n_dp, dp_ok := dp_find_best_split(&m, dp_cuts[:])
		if dp_ok && n_dp >= 2 {
			fbuf: [ENGLISH_SPLIT_MAX_LEN * 2]u8
			if sstr, fok := format_cuts(word, dp_cuts[:n_dp], ' ', fbuf[:]); fok && space_n < ENGLISH_SPLIT_MAX_CANDS {
				space_lens[space_n] = u8(copy(space_cands[space_n][:], transmute([]u8)sstr))
				space_n += 1
			}
			if n_dp == 2 && hyphen_n == 0 {
				if hstr, hok := format_cuts(word, dp_cuts[:n_dp], '-', fbuf[:]); hok && hyphen_n < ENGLISH_SPLIT_MAX_CANDS {
					hyphen_lens[hyphen_n] = u8(copy(hyphen_cands[hyphen_n][:], transmute([]u8)hstr))
					hyphen_n += 1
				}
			}
		}
	}

	// If a 2-word space split was found (e.g. from guesses) and no hyphen variant exists yet,
	// add the hyphenated variant (`machine learning` -> `machine-learning`).
	if space_n > 0 && hyphen_n == 0 {
		first_sp := string(space_cands[0][:space_lens[0]])
		sp_count := 0
		for i in 0 ..< len(first_sp) {
			if first_sp[i] == ' ' do sp_count += 1
		}
		if sp_count == 1 {
			hbuf: [ENGLISH_SPLIT_MAX_LEN * 2]u8
			copy(hbuf[:len(first_sp)], transmute([]u8)first_sp)
			for i in 0 ..< len(first_sp) {
				if hbuf[i] == ' ' do hbuf[i] = '-'
			}
			hyphen_lens[hyphen_n] = u8(copy(hyphen_cands[hyphen_n][:], hbuf[:len(first_sp)]))
			hyphen_n += 1
		}
	}

	// Emit up to ENGLISH_SPLIT_MAX_CANDS (3): space splits first, then hyphen variant.
	for i in 0 ..< space_n {
		push_split_cand(&res, word, string(space_cands[i][:space_lens[i]]))
	}
	for i in 0 ..< hyphen_n {
		push_split_cand(&res, word, string(hyphen_cands[i][:hyphen_lens[i]]))
	}
	res.calls_used = m.calls
	return res
}

// Surface of `s.display_segs[seg_idx]` in the shown conversion before `.Choose` previewing.
@(private = "file")
shown_seg_surface :: proc(s: ^Session, seg_idx: int) -> string {
	if s.comp.mode == .Choose && s.pre_list_valid && s.pre_list_seg_idx == seg_idx {
		return s.pre_list_surface
	}
	return s.display_segs[seg_idx].surface
}

// True iff `surf` in the shown conversion consists of ASCII English letters (optionally
// already split by spaces or hyphens), as opposed to Japanese text or non-letter symbols.
@(private = "file")
is_shown_english_letters :: proc "contextless" (surf: string) -> bool {
	if len(surf) == 0 {
		return false
	}
	has_letter := false
	for i in 0 ..< len(surf) {
		c := surf[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
			has_letter = true
		} else if c != ' ' && c != '-' {
			return false
		}
	}
	return has_letter
}

// True iff reading span `[span_s, span_e)` covers a complete run of typed letters:
// each end is either an end of the composition (`0` / `s.comp.reading`) or a border
// between letters (inside the span) and Japanese/non-letters (outside the span) in the
// shown conversion. Never returns true for a cut-off part of a longer run of letters.
@(private = "file")
span_covers_complete_letter_run :: proc(s: ^Session, span_s: u16, span_e: u16) -> bool {
	if s == nil || s.comp.reading == 0 || span_s >= span_e || span_e > s.comp.reading {
		return false
	}
	if span_s == 0 && span_e == s.comp.reading {
		return true
	}
	if len(s.display_segs) == 0 {
		return false
	}
	left_ok := (span_s == 0)
	if !left_ok {
		prev_i := -1
		next_i := -1
		for sg, i in s.display_segs {
			if sg.end == span_s {
				prev_i = i
			}
			if sg.start == span_s {
				next_i = i
			}
		}
		if prev_i >= 0 && next_i >= 0 {
			left_ok = !is_shown_english_letters(shown_seg_surface(s, prev_i)) &&
				is_shown_english_letters(shown_seg_surface(s, next_i))
		}
	}
	if !left_ok {
		return false
	}
	right_ok := (span_e == s.comp.reading)
	if !right_ok {
		prev_i := -1
		next_i := -1
		for sg, i in s.display_segs {
			if sg.end == span_e {
				prev_i = i
			}
			if sg.start == span_e {
				next_i = i
			}
		}
		if prev_i >= 0 && next_i >= 0 {
			right_ok = is_shown_english_letters(shown_seg_surface(s, prev_i)) &&
				!is_shown_english_letters(shown_seg_surface(s, next_i))
		}
	}
	return right_ok
}

// True iff candidate `c` in `s.seg_cands` is split-eligible and covers a complete run of typed letters.
// Only the word as typed is split, never its other letter cases.
@(private = "file")
seg_cand_covers_complete_letter_run :: proc(s: ^Session, c: Seg_Candidate) -> bool {
	if s == nil || c.pair_form != 0 || c.case_form || !is_english_split_eligible(c.surface) {
		return false
	}
	if c.whole_comp {
		return true
	}
	// The whole composition is shown as one word of letters: every other span is a part of it, also
	// when Japanese segments from before that decision are still behind it.
	if len(s.seg_cands) > 0 && s.seg_cands[0].whole_comp && is_shown_english_letters(s.seg_cands[0].surface) {
		return false
	}
	if c.span_end > c.span_start {
		if c.span_split > 0 {
			return false
		}
		return span_covers_complete_letter_run(s, c.span_start, c.span_end)
	}
	if s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return false
	}
	sg := s.display_segs[s.focused_seg]
	return span_covers_complete_letter_run(s, sg.start, sg.end)
}

// Every typed key of the composition as one ASCII word, also while the last romaji letters are
// not kana yet (`machinelearnin` + pending `g`): the word that Space will offer.
@(private = "file")
typed_keys_whole :: proc(s: ^Session, buf: []u8) -> (word: string, ok: bool) {
	if s.typed.overflowed || s.typed.count < ENGLISH_SPLIT_MIN_LEN || s.typed.count > len(buf) {
		return "", false
	}
	for i in 0 ..< s.typed.count {
		c := s.typed.entries[i].latin
		if !is_printable_ascii(c) {
			return "", false
		}
		buf[i] = c
	}
	return string(buf[:s.typed.count]), true
}

// Collect unique split-eligible ASCII words present in the current composition (for calm-pause
// prefetch or Space lookup). Never returns anything in secure fields.
session_collect_split_targets :: proc(
	s: ^Session,
	out_bufs: [][ENGLISH_SPLIT_MAX_LEN]u8,
	out_lens: []int,
) -> int {
	if s == nil || s.comp.secure || s.comp.reading == 0 || len(out_bufs) == 0 || len(out_lens) == 0 {
		return 0
	}
	cap_n := min(len(out_bufs), len(out_lens))
	count := 0

	push_word :: proc(
		out_bufs: [][ENGLISH_SPLIT_MAX_LEN]u8,
		out_lens: []int,
		count: ^int,
		cap_n: int,
		w: string,
	) {
		if count^ >= cap_n || !is_english_split_eligible(w) {
			return
		}
		for i in 0 ..< count^ {
			if string(out_bufs[i][:out_lens[i]]) == w {
				return
			}
		}
		n := copy(out_bufs[count^][:], transmute([]u8)w)
		out_lens[count^] = n
		count^ += 1
	}

	// 1. In Choose mode, inspect only candidates in the active list that cover a complete run
	//    of typed letters (never cut-off parts of a longer run).
	if s.comp.mode == .Choose {
		for c in s.seg_cands {
			if seg_cand_covers_complete_letter_run(s, c) {
				push_word(out_bufs, out_lens, &count, cap_n, c.surface)
			}
		}
		return count
	}

	// 2. Whole-composition typed ASCII word (including trailing pending romaji during Edit calm pause).
	tbuf: [MAX_TYPED_KEYS]u8
	if !s.typed.prefix_trimmed {
		if aw := typed_ascii_word(s); len(aw) >= ENGLISH_SPLIT_MIN_LEN {
			push_word(out_bufs, out_lens, &count, cap_n, aw)
		}
		if tw, tok := typed_keys_whole(s, tbuf[:]); tok {
			push_word(out_bufs, out_lens, &count, cap_n, tw)
		}
	}

	// 3. Individual display segments that already show a complete run of letters.
	for sg in s.display_segs {
		if is_english_split_eligible(sg.surface) && span_covers_complete_letter_run(s, sg.start, sg.end) {
			push_word(out_bufs, out_lens, &count, cap_n, sg.surface)
		}
	}

	return count
}

@(private = "file")
insert_seg_cand_at :: proc(s: ^Session, idx: int, cand: Seg_Candidate) -> Error {
	n := len(s.seg_cands)
	at := clamp(idx, 0, n)
	expanded, merr := make([]Seg_Candidate, n + 1, s.allocator)
	if merr != .None {
		return .Out_Of_Memory
	}
	if at > 0 {
		copy(expanded[:at], s.seg_cands[:at])
	}
	expanded[at] = cand
	if at < n {
		copy(expanded[at + 1:], s.seg_cands[at:])
	}
	if s.seg_cands != nil {
		delete(s.seg_cands, s.allocator)
	}
	s.seg_cands = expanded
	return .None
}

// Apply an `English_Split_Result` into the currently open `.Choose` candidate list (`s.seg_cands`).
// - When `allow_reorder == true` (Space open within 30 ms or calm-pause cache hit):
//   - If `!res.joined_is_known`: places `cands[0]` (`machine learning`) BEFORE `typed` (`machinelearning`),
//     and `cands[1..]` (`machine-learning`) right AFTER `typed`, promoting to index 0 when appropriate
//     (never displacing a `.User_Dict` candidate).
//   - If `res.joined_is_known` (`javascript`, `screenshot`, `laptop`): keeps `typed` first and places
//     any split right AFTER `typed`.
// - When `allow_reorder == false` (late arrival > 30 ms):
//   - Inserts split candidates strictly AFTER `s.focused_cand` without moving the focused row
//     or changing the previewed text.
session_apply_english_splits :: proc(
	s: ^Session,
	res: ^English_Split_Result,
	allow_reorder: bool,
) -> (changed: bool, preview_changed: bool) {
	if s == nil || res == nil || res.count <= 0 || s.comp.mode != .Choose || s.comp.secure || len(s.seg_cands) == 0 {
		return false, false
	}
	target := english_split_word(res)
	if len(target) == 0 {
		return false, false
	}

	// Find the matching base candidate in `s.seg_cands` (including decided `is_typed_ascii`
	// segment candidates whose `kind` is `.Homophone` and `typed_slot == .None`),
	// only when it covers a complete run of typed letters.
	base_idx := -1
	for c, i in s.seg_cands {
		if c.surface == target && seg_cand_covers_complete_letter_run(s, c) {
			base_idx = i
			break
		}
	}
	if base_idx < 0 {
		return false, false
	}
	base := s.seg_cands[base_idx]

	// Filter to up to ENGLISH_SPLIT_MAX_CANDS non-duplicate valid split candidates.
	to_add: [ENGLISH_SPLIT_MAX_CANDS]string
	add_n := 0
	for i in 0 ..< min(res.count, ENGLISH_SPLIT_MAX_CANDS) {
		cs := english_split_cand(res, i)
		if !english_split_candidate_valid(target, cs) {
			continue
		}
		dup := false
		for existing in s.seg_cands {
			if existing.surface == cs &&
			   existing.whole_comp == base.whole_comp &&
			   existing.span_start == base.span_start &&
			   existing.span_end == base.span_end &&
			   existing.span_split == base.span_split {
				dup = true
				break
			}
		}
		if !dup {
			to_add[add_n] = cs
			add_n += 1
		}
	}
	if add_n == 0 {
		return false, false
	}

	make_split_cand :: proc(s: ^Session, base: Seg_Candidate, surf: string, slot: Typed_Slot) -> (Seg_Candidate, bool) {
		cl, cerr := strings.clone(surf, s.allocator)
		if cerr != .None {
			return {}, false
		}
		p := translit_pos_id(s.eng, surf, .Halfwidth_Ascii) if s.eng != nil else base.first_lid
		return Seg_Candidate{
			surface    = cl,
			kind       = .Halfwidth_Ascii,
			first_lid  = p,
			last_rid   = p,
			whole_comp = base.whole_comp,
			typed_slot = slot,
			span_start = base.span_start,
			span_end   = base.span_end,
			span_split = base.span_split,
		}, true
	}

	// Late arrival: insert strictly after the focused row so `focused_cand` and marked preview NEVER move.
	if !allow_reorder {
		ins_at := min(max(base_idx + 1, s.focused_cand + 1), len(s.seg_cands))
		for k in 0 ..< add_n {
			sc, ok := make_split_cand(s, base, to_add[k], .None)
			if !ok {
				break
			}
			if insert_seg_cand_at(s, ins_at + k, sc) != .None {
				delete(sc.surface, s.allocator)
				break
			}
			changed = true
		}
		if changed {
			s.seg_cands_gen += 1
		}
		return changed, false
	}

	// Initial Space open: joined known word stays first; splits follow right after `base_idx`.
	if res.joined_is_known {
		ins_at := base_idx + 1
		added := 0
		for k in 0 ..< add_n {
			sc, ok := make_split_cand(s, base, to_add[k], .None)
			if !ok {
				break
			}
			if insert_seg_cand_at(s, ins_at + added, sc) != .None {
				delete(sc.surface, s.allocator)
				break
			}
			added += 1
		}
		if added > 0 {
			if s.focused_cand >= ins_at {
				s.focused_cand += added
				sync_cand_scroll_to_focus(s)
			}
			s.seg_cands_gen += 1
			changed = true
		}
		return changed, false
	}

	// Unknown joined word (`!res.joined_is_known`): `to_add[0]` (`machine learning`) leads `base`
	// (`machinelearning`), followed by `to_add[1..]` (`machine-learning`).
	single_seg := len(s.display_segs) == 1 && s.focused_seg == 0 &&
		s.display_segs[0].start == 0 && s.display_segs[0].end == s.comp.reading
	is_whole_like := base.whole_comp || single_seg
	can_promote_to_zero := base_idx > 0 &&
		is_whole_like &&
		base.span_end <= base.span_start &&
		s.seg_cands[0].kind != .User_Dict &&
		s.focused_cand == 0 &&
		!s.choose_touched &&
		!s.english.suppress_auto &&
		(!romaji_forms_complete_kana(s) || s.kana_mode || s.english.restore_visible)

	if can_promote_to_zero {
		// Move `base` to index 0 first so `[0: to_add[0], 1: base, 2: to_add[1..]]`.
		item := s.seg_cands[base_idx]
		for j := base_idx; j > 0; j -= 1 {
			s.seg_cands[j] = s.seg_cands[j - 1]
		}
		s.seg_cands[0] = item
		base_idx = 0
	}

	// 1. Insert `to_add[0]` immediately BEFORE `base_idx`.
	lead_slot := Typed_Slot.None
	if base_idx == 0 {
		lead_slot = .First_Whole if base.whole_comp else (.First_Seg if base.span_end <= base.span_start else .None)
	}
	sc0, ok0 := make_split_cand(s, base, to_add[0], lead_slot)
	if !ok0 {
		return false, false
	}
	if insert_seg_cand_at(s, base_idx, sc0) != .None {
		delete(sc0.surface, s.allocator)
		return false, false
	}
	changed = true
	// `base` is now at `base_idx + 1`.
	new_base_idx := base_idx + 1
	if base_idx == 0 {
		if s.seg_cands[new_base_idx].typed_slot == .First_Whole {
			s.seg_cands[new_base_idx].typed_slot = .Second_Whole
		} else if s.seg_cands[new_base_idx].typed_slot == .First_Seg {
			s.seg_cands[new_base_idx].typed_slot = .Second_Seg
		}
	}

	// 2. Insert `to_add[1..]` immediately AFTER `new_base_idx`.
	tail_added := 0
	for k in 1 ..< add_n {
		sck, okk := make_split_cand(s, base, to_add[k], .None)
		if !okk {
			break
		}
		if insert_seg_cand_at(s, new_base_idx + 1 + tail_added, sck) != .None {
			delete(sck.surface, s.allocator)
			break
		}
		tail_added += 1
	}

	if base_idx == 0 && s.focused_cand == 0 {
		// Index 0 is now `to_add[0]` (`machine learning`): preview it cleanly.
		if preview_focused_candidate(s) == .None {
			preview_changed = true
		}
	} else if s.focused_cand >= base_idx {
		// Shift focus only if it was after the inserted items.
		if s.focused_cand > base_idx {
			s.focused_cand += 1 + tail_added
		} else {
			s.focused_cand += 1
		}
		sync_cand_scroll_to_focus(s)
	}
	s.seg_cands_gen += 1
	return changed, preview_changed
}


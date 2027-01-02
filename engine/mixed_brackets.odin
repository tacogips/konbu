// Bracket edges belong to pause and Space search. Their coordinates refer to
// the same typed-key log as ordinary mixed edges.
package engine

import "base:runtime"
import "core:unicode/utf8"
import "konbu:core/partition"
import "konbu:model"

BRACKET_WHOLE_SLOT :: 4
MAX_BRACKET_CANDS :: BRACKET_WHOLE_SLOT + 1
BRACKET_DECIDED_SLOT :: MAX_BRACKET_CANDS
#assert(MAX_MIXED_CANDS + MAX_BRACKET_CANDS + 1 <= model.MAX_CANDIDATES)
BRACKET_TYPED_SPAN_COST    :: f32(1.25)
BRACKET_OPEN_MARK_COST     :: f32(0.25)
BRACKET_JAPANESE_BODY_COST :: f32(8)

@(private = "file")
bracket_close :: proc "contextless" (r: rune) -> rune {
	switch r {
	case '(': return ')'
	case '[': return ']'
	case '{': return '}'
	case '"': return '"'
	case '`': return '`'
	case '「': return '」'
	case '『': return '』'
	case '【': return '】'
	case '〈': return '〉'
	case '《': return '》'
	}
	return 0
}

@(private = "file")
bracket_open :: proc(s: ^Session, i: int, after_pair: bool) -> rune {
	e := s.typed.entries[i]
	if e.is_voicing || e.pending != 0 || u16(e.prev_reading) < s.settled_end ||
	   int(e.reading) != int(e.prev_reading) + 1 {
		return 0
	}
	if e.original >= '「' && bracket_close(e.original) != 0 {
		return e.original
	}
	if rune(e.latin) == e.original && bracket_close(e.original) != 0 {
		return e.original
	}
	if (i == 0 && !s.typed.prefix_trimmed && !s.typed.interior) || after_pair {
		switch e.original {
		case 'ょ', 'ゅ', '゛', '゜':
			if bracket_close(rune(e.latin)) != 0 do return rune(e.latin)
		}
	}
	return 0
}

// Cheap entry test before conversion, allocation or a change to the request.
session_may_have_bracket_span :: proc(s: ^Session) -> bool {
	if s == nil || !s.kana_mode || s.model_off || s.comp.secure || s.comp.escaped ||
	   s.typed.overflowed || s.typed.count < 2 || s.comp.pending_insert > 0 ||
	   s.kana_state.pending_len > 0 || s.english.suppress_auto {
		return false
	}
	after_pair := false
	for i in 0 ..< s.typed.count - 1 {
		if bracket_open(s, i, after_pair) != 0 && is_ascii_alnum(s.typed.entries[i + 1].latin) {
			return true
		}
		after_pair = s.typed.entries[i].original == '」'
	}
	return false
}

@(private = "file")
Bracket_Edge :: struct {
	first, past: u16,
	mark: rune,
	closing: bool,
}

@(private = "file")
bracket_matches_close :: proc(e: Typed_Key, closer: rune) -> bool {
	return e.original == closer || (closer < 128 && e.latin == u8(closer))
}

@(private = "package")
Bracket_Path :: struct {
	edges: [MAX_PAIR_MARKS]Bracket_Edge,
	count: int,
	evidence: f32,
	reading_evidence: f32,
	has_typed: bool,
	cuts_word: bool,
	whole_runs: int,
	kept_spans: int,
}

@(private = "package")
build_bracket_reading :: proc(
	s: ^Session, path: ^Bracket_Path, allocator: runtime.Allocator,
	reuse_fused_body := false, has_fused_body: ^bool = nil, refresh_body := false,
) -> (Mixed_Sentence_Cand, Error) {
	keys := s.typed.entries[:s.typed.count]
	edges := path.edges[:path.count]
	parts: [2 * MAX_PAIR_MARKS + 1]partition.Part
	n := 0
	cursor: u16
	for edge in edges {
		if cursor < edge.first {
			if keys[cursor].is_voicing do return {}, .None
			parts[n] = {cursor, edge.first}
			n += 1
		}
		parts[n] = {edge.first, edge.past}
		n += 1
		cursor = edge.past
	}
	if cursor < u16(len(keys)) {
		if keys[cursor].is_voicing do return {}, .None
		parts[n] = {cursor, u16(len(keys))}
		n += 1
	}
	if !partition.complete(parts[:n], u16(len(keys))) do return {}, .None

	plan := Pair_Plan{
		tail_start = s.settled_end,
		keep_display = (!refresh_body || len(s.constraints) > 0) && s.comp.live && s.comp.has_result,
		reuse_fused_body = reuse_fused_body,
	}
	literals: [MAX_PAIR_MARKS][MAX_MIXED_SPAN_KEYS + utf8.UTF_MAX]u8
	for edge, i in edges {
		e := keys[edge.first]
		r0, r1 := u16(e.prev_reading), u16(keys[edge.past - 1].reading)
		if r0 < s.settled_end || r1 > s.comp.reading do return {}, .None
		m := Pair_Mark{key_idx = int(edge.first), rune_pos = r0, rune_end = r1}
		if edge.closing do m.role = .Close
		if edge.mark == 0 {
			if r1 <= r0 || edge.past - edge.first > MAX_MIXED_SPAN_KEYS do return {}, .None
			for key, j in keys[edge.first:edge.past] do literals[i][j] = key.latin
			m.literal = string(literals[i][:edge.past - edge.first])
			m.typed = true
		} else {
			enc, width := utf8.encode_rune(edge.mark)
			if e.is_voicing {
				if r0 == s.settled_end || r1 != r0 do return {}, .None
				if i > 0 && edges[i - 1].mark == 0 && edges[i - 1].past == edge.first {
					// Both parts consume keys, but they share the last reading rune.
					prev := &plan.marks[plan.mark_count - 1]
					w := len(prev.literal)
					copy(literals[i - 1][w:], enc[:width])
					prev.literal = string(literals[i - 1][:w + width])
					prev.typed = false
					continue
				}
				m.is_voicing = true
				m.voicing_r = e.voicing_r
				m.rune_pos = r0 - 1
			} else if r1 <= r0 {
				return {}, .None
			}
			copy(literals[i][:], enc[:width])
			m.literal = string(literals[i][:width])
		}
		plan.marks[plan.mark_count] = m
		plan.mark_count += 1
	}
	pair, err := build_paired_conversion(s, &plan, 0, allocator)
	if err != .None do return {}, err
	out := Mixed_Sentence_Cand{surface = pair.surface, segs = pair.segs, cheap_score = path.reading_evidence}
	for &seg in out.segs {
		if seg.start < s.settled_end do continue
		// The ordinary mixed search can display a decided span without setting is_typed_ascii.
		decided: ^Mixed_Span
		if !seg.is_typed_ascii {
			for &span in s.decided_mixed[:s.decided_mixed_count] {
				if span.start == seg.start && span.end == seg.end && string(span.surf_buf[:span.surf_len]) == seg.surface {
					decided = &span
					break
				}
			}
			if decided == nil do continue
		}
		if out.span_count == len(out.spans) || len(seg.surface) > len(out.spans[0].surf_buf) {
			free_single_mixed_cand(&out, allocator)
			return {}, .None
		}
		sp := &out.spans[out.span_count]
		if decided != nil {
			sp^ = decided^
		} else {
			sp.start, sp.end, sp.lid, sp.rid = seg.start, seg.end, seg.first_lid, seg.last_rid
			sp.surf_len = u8(copy(sp.surf_buf[:], seg.surface))
		}
		out.span_count += 1
	}
	if has_fused_body != nil do has_fused_body^ = pair.has_fused_body
	return out, .None
}

// Rank body edges before rendering the bounded set of complete surfaces.
@(private = "file")
bracket_body_evidence :: proc(word: string, capitals, digits: int) -> f32 {
	nll, letters := latin_word_nll(word)
	if digits == len(word) do return 0.6 + 0.14 * f32(digits)
	if capitals > 0 && letters == len(word) && capitals == letters {
		return 1.6 + 0.4 * f32(min(capitals, 3))
	}
	return (3.3 - nll) * 1.8 + 0.14 * f32(letters) +
	       0.6 * f32(capitals) - 0.35 * f32(digits)
}

@(private = "file")
Bracket_Beam :: [MAX_BRACKET_CANDS + 1]Bracket_Path

@(private = "file")
offer_bracket_path :: proc(paths: []Bracket_Path, head, tail: ^Bracket_Path, prefer_whole_runs := false, prefer_decided := false) {
	count := head.count + tail.count
	if count > MAX_PAIR_MARKS do return
	evidence := head.evidence + tail.evidence
	whole_runs := head.whole_runs + tail.whole_runs
	kept_spans := head.kept_spans + tail.kept_spans
	for &path, i in paths {
		if path.count != 0 {
			if prefer_decided && path.kept_spans != kept_spans {
				if path.kept_spans > kept_spans do continue
			} else if prefer_whole_runs && path.whole_runs != whole_runs {
				if path.whole_runs > whole_runs do continue
			} else if path.evidence >= evidence {
				continue
			}
		}
		for j := len(paths) - 1; j > i; j -= 1 do paths[j] = paths[j - 1]
		path = {count = count, evidence = evidence, has_typed = head.has_typed || tail.has_typed,
		        reading_evidence = head.reading_evidence + tail.reading_evidence,
		        cuts_word = head.cuts_word || tail.cuts_word, whole_runs = whole_runs, kept_spans = kept_spans}
		copy(path.edges[:head.count], head.edges[:head.count])
		copy(path.edges[head.count:count], tail.edges[:tail.count])
		return
	}
}

@(private = "file")
offer_bracket_frame :: proc(
	beam, initial: ^Bracket_Beam, frame: ^Bracket_Path, suffix: ^Bracket_Beam,
) {
	empty: Bracket_Path
	tails := suffix[:] if suffix != nil else nil
	destinations := [?]^Bracket_Beam{beam, initial}
	for i in -1 ..< len(tails) {
		tail := &empty if i < 0 else &tails[i]
		if i >= 0 && tail.count == 0 do continue
		typed := frame.has_typed || tail.has_typed
		for dest in destinations {
			if dest == nil do continue
			if i < BRACKET_WHOLE_SLOT {
				ranked := dest[1:BRACKET_WHOLE_SLOT] if typed else dest[:1]
				offer_bracket_path(ranked, frame, tail)
			}
			// Reserve the path with the most complete typed bodies, with evidence breaking ties.
			if typed && !frame.cuts_word && !tail.cuts_word {
				if i != BRACKET_DECIDED_SLOT {
					offer_bracket_path(dest[BRACKET_WHOLE_SLOT:MAX_BRACKET_CANDS], frame, tail, prefer_whole_runs = true)
				}
			}
			if frame.kept_spans + tail.kept_spans > 0 {
				offer_bracket_path(dest[BRACKET_DECIDED_SLOT:], frame, tail, prefer_decided = true)
			}
		}
	}
}

@(private = "package")
append_bracket_readings :: proc(s: ^Session, set: ^Mixed_Candidate_Set, allocator: runtime.Allocator) -> Error {
	if !session_may_have_bracket_span(s) do return .None

	keys := s.typed.entries[:s.typed.count]
	rd := active_reading(s)
	// Walk backwards so each possible closer can use any later eligible
	// opening. Skipping a key leaves it Japanese.
	suffixes, err := make([]Bracket_Beam, len(keys) + 1, allocator)
	if err != .None do return .Out_Of_Memory
	defer delete(suffixes, allocator)
	initial: Bracket_Beam
	later_direct_open := bracket_open(s, len(keys) - 1, false) != 0
	for i := len(keys) - 2; i >= 0; i -= 1 {
		beam := &suffixes[i]
		beam^ = suffixes[i + 1]
		opener := bracket_open(s, i, true)
		root_open := bracket_open(s, i, false)
		across_direct_open := later_direct_open && keys[i].original != opener
		later_direct_open = later_direct_open || (root_open != 0 && keys[i].original == root_open)
		if opener == 0 || !is_ascii_alnum(keys[i + 1].latin) do continue
		root := &initial if root_open != 0 else nil
		closer := bracket_close(opener)
		body: [MAX_MIXED_SPAN_KEYS]u8
		evidence: [MAX_MIXED_SPAN_KEYS + 1]f32
		kept: [MAX_MIXED_SPAN_KEYS + 1]bool
		typed_n, capitals, digits := 0, 0, 0
		body_start := keys[i + 1].prev_reading
		for key in keys[i + 1:] {
			if typed_n == len(body) || key.is_voicing || !is_mixed_word_char(key.latin) do break
			body[typed_n] = key.latin
			typed_n += 1
			if key.latin >= 'A' && key.latin <= 'Z' do capitals += 1
			if key.latin >= '0' && key.latin <= '9' do digits += 1
			word := string(body[:typed_n])
			evidence[typed_n] = bracket_body_evidence(word, capitals, digits)
			for &sp in s.decided_mixed[:s.decided_mixed_count] {
				if sp.start == u16(body_start) && sp.end == u16(key.reading) &&
				   string(sp.surf_buf[:sp.surf_len]) == word {
					kept[typed_n] = true
					break
				}
			}
			// Digit keys can also spell Japanese phrases outside the dictionary.
			// Require the larger lead for the whole class and keep the typed reading eligible.
			if typed_n >= MIN_MIXED_SPAN_KEYS && capitals == 0 && key.reading > body_start && u16(key.reading) <= s.comp.reading {
				kana_body := rd[s.rune_offs[body_start]:s.rune_offs[key.reading]]
				if is_complete_kana(kana_body) && (digits == typed_n || dict_has_word(s.eng, kana_body)) {
					evidence[typed_n] -= BRACKET_JAPANESE_BODY_COST
				}
			}
		}
		has_close := false
		for stop in i + 2 ..= len(keys) {
			closed := stop < len(keys)
			if closed && !bracket_matches_close(keys[stop], closer) do continue
			next := &suffixes[stop + 1] if closed else nil
			frame := Bracket_Path{count = 1}
			frame.edges[0] = {u16(i), u16(i + 1), opener, false}
			if closed {
				frame.edges[1] = {u16(stop), u16(stop + 1), closer, true}
				frame.count += 1
				frame.evidence = 1
				has_close = true
			} else {
				frame.reading_evidence = -BRACKET_OPEN_MARK_COST
				frame.evidence = -1 if has_close else frame.reading_evidence
			}
			// A later direct opener gives ordinary Japanese its own boundary.
			// An earlier ambiguous opener needs a closer or a typed span to compete across it.
			if closed || !across_direct_open do offer_bracket_frame(beam, root, &frame, next)
			whole_n := min(typed_n, stop - i - 1)
			for n in 1 ..= whole_n {
				past := i + 1 + n
				if past < stop && keys[past].is_voicing do continue
				typed := frame
				typed.edges[2] = frame.edges[1]
				typed.edges[1] = {u16(i + 1), u16(past), 0, false}
				typed.count += 1
				typed.has_typed = true
				typed.cuts_word = n < whole_n
				typed.whole_runs = int(past == stop && n >= MIN_MIXED_SPAN_KEYS)
				typed.kept_spans = int(kept[n] && (past == len(keys) || !keys[past].is_voicing))
				body_evidence := evidence[n] - BRACKET_TYPED_SPAN_COST
				if past < stop {
					body_evidence -= 1
					if is_trailing_kana_particle(keys[past].original) do body_evidence += 0.7
				} else if closed {
					body_evidence += 0.5
				}
				if n == 1 do body_evidence -= 1.5
				typed.reading_evidence += body_evidence
				typed.evidence += body_evidence
				offer_bracket_frame(beam, root, &typed, next)
			}
		}
	}

	// Leave Japanese text to the existing conversion when all marks are already literal.
	direct := true
	for edge in initial[0].edges[:initial[0].count] do direct = direct && edge.mark == keys[edge.first].original
	if direct do initial[0] = {}
	has_fused_body := false
	if err := offer_bracket_reading(s, set, &initial[0], allocator, has_fused_body = &has_fused_body); err != .None do return err
	if has_fused_body {
		if err := offer_bracket_reading(s, set, &initial[0], allocator, reuse_fused_body = true); err != .None do return err
	}
	order := [?]int{1, 2, 3, BRACKET_WHOLE_SLOT, BRACKET_DECIDED_SLOT}
	// When both Japanese surfaces fit, reserve the whole run before filling split slots.
	if set.bracket_count == 2 do order = {1, BRACKET_WHOLE_SLOT, 2, 3, BRACKET_DECIDED_SLOT}
	if initial[BRACKET_DECIDED_SLOT].count > 0 do order = {1, BRACKET_DECIDED_SLOT, BRACKET_WHOLE_SLOT, 2, 3}
	for slot in order {
		if set.bracket_count == len(set.brackets) do break
		// Reconvert the tail so a pause inside a Japanese word does not freeze its prefix.
		if err := offer_bracket_reading(s, set, &initial[slot], allocator, refresh_body = slot == BRACKET_DECIDED_SLOT); err != .None do return err
	}
	return .None
}

@(private = "file")
offer_bracket_reading :: proc(
	s: ^Session, set: ^Mixed_Candidate_Set, path: ^Bracket_Path, allocator: runtime.Allocator,
	reuse_fused_body := false, has_fused_body: ^bool = nil, refresh_body := false,
) -> Error {
	if path.count == 0 do return .None
	cand, err := build_bracket_reading(s, path, allocator, reuse_fused_body, has_fused_body, refresh_body)
	if err != .None || len(cand.surface) == 0 do return err
	dup := cand.surface == set.jp_surface
	for &other in set.brackets[:set.bracket_count] do dup = dup || cand.surface == other.surface
	if dup {
		free_single_mixed_cand(&cand, allocator)
	} else {
		set.brackets[set.bracket_count] = cand
		set.bracket_count += 1
	}
	return .None
}

// Require the existing Self-LM margin over the original winner. Weak key
// evidence reduces that lead, and strong key evidence cannot create one.
bracket_winner :: proc(
	base: model.Score, scores: []model.Score, cands: []Mixed_Sentence_Cand,
	decided: []Mixed_Span = nil, previous: model.Score = {},
) -> int {
	if len(cands) == 0 do return -1

	keeps_span :: proc(cand: ^Mixed_Sentence_Cand, old: ^Mixed_Span) -> bool {
		for &sp in cand.spans[:cand.span_count] {
			if sp.start == old.start && sp.end == old.end &&
			   string(sp.surf_buf[:sp.surf_len]) == string(old.surf_buf[:old.surf_len]) {
				return true
			}
		}
		return false
	}

	// Use raw model scores for retention, before key evidence can favor an extension.
	keep_leads: [MAX_DECIDED_MIXED]f32
	prev_lead, _ := english_self_lm_diff(base, previous)
	for &old, j in decided {
		keep_leads[j] = max(0, prev_lead)
		for score, i in scores {
			if d, ok := english_self_lm_diff(base, score); ok && d > keep_leads[j] && keeps_span(&cands[i], &old) {
				keep_leads[j] = d
			}
		}
	}

	best := -1
	gap := MIXED_KEEP_DECIDED_MARGIN
	candidates:
	for score, i in scores {
		d, ok := english_self_lm_diff(base, score)
		if !ok || d <= MIXED_KEEP_DECIDED_MARGIN do continue
		for &old, j in decided {
			if d <= keep_leads[j] + MIXED_KEEP_DECIDED_MARGIN && !keeps_span(&cands[i], &old) do continue candidates
		}
		d += min(0, cands[i].cheap_score)
		if d > gap do best, gap = i, d
	}
	return best
}

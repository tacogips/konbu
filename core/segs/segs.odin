package segs

import "raven:spec"

// Maximum reading length and segment count (design 5.2, 5.4).
MAX_READING  :: u16(64)
MAX_SEGMENTS :: u32(64)

// Live-conversion settling and cap thresholds (design 7.2, 7.3).
SETTLE_TAIL_MIN   :: u16(4)
SETTLE_TAIL_FORCE :: u16(8)
CAP_SOFT          :: u16(40)
CAP_KEEP_TAIL     :: u16(24)
CAP_HARD          :: u16(48)

// Long-reading chunking constants (Round 3).
// - UNPUNCTUATED_LOOKAHEAD = 8: keep at least 8 runes of right lookahead inside a
//   MAX_READING Viterbi window when choosing a bunsetsu cut on unpunctuated text.
// - MAX_LONG_RUNES = 1_048_576: upper bound on input rune slice length for u32 safety.
UNPUNCTUATED_LOOKAHEAD :: u32(8)
MAX_LONG_RUNES         :: u32(1048576)

// Result of searching for a punctuation chunk boundary inside (pos, pos + max_len].
Chunk_Cut :: struct {
	cut:   u32,
	found: bool,
}

// One segment spanning reading chars [start, end) and path nodes [node_start, node_end).
Segment :: struct {
	start:      u16,
	end:        u16,
	node_start: u16,
	node_end:   u16,
}

// Result of checking whether a segment's displayed surface can be kept across a keystroke.
Keep_Result :: struct {
	prev_idx: u32,
	keep:     bool,
}

// Result of resizing a segment boundary.
Resize_Result :: struct {
	start:   u16,
	new_end: u16,
	ok:      bool,
}

// Partition a lattice path of `k` nodes into segments according to `break_before[i]`.
// Returns the number of segments written to `out_segs[0..count)`.
@(raven_checked)
split_path :: proc(node_starts: []u16, node_ends: []u16, break_before: []bool, out_segs: []Segment) -> u32 {
	k := u32(len(node_starts))
	if k == 0 {
		return 0
	}
	if u32(len(node_ends)) != k || u32(len(break_before)) != k || u32(len(out_segs)) < k {
		return 0
	}
	count: u32 = 0
	seg_nstart: u32 = 0
	i: u32 = 1
	for i < k {
		spec.decreases(k - i)
		if break_before[i] {
			out_segs[count] = Segment{
				start      = node_starts[seg_nstart],
				end        = node_ends[i - 1],
				node_start = u16(seg_nstart),
				node_end   = u16(i),
			}
			count += 1
			seg_nstart = i
		}
		i += 1
	}
	out_segs[count] = Segment{
		start      = node_starts[seg_nstart],
		end        = node_ends[k - 1],
		node_start = u16(seg_nstart),
		node_end   = u16(k),
	}
	count += 1
	return count
}

// Determine whether non-final segment `seg_idx` in `new_segs[0..new_count)` matches the exact
// reading span of a previously displayed segment in `prev_segs[0..prev_count)` (design 7.2).
@(raven_checked)
keep_surface :: proc(new_segs: []Segment, new_count: u32, prev_segs: []Segment, prev_count: u32, seg_idx: u32) -> Keep_Result {
	if new_count <= 1 || seg_idx >= new_count - 1 {
		return Keep_Result{prev_idx = 0, keep = false}
	}
	if seg_idx >= u32(len(new_segs)) || prev_count > u32(len(prev_segs)) {
		return Keep_Result{prev_idx = 0, keep = false}
	}
	target := new_segs[seg_idx]
	j: u32 = 0
	for j < prev_count {
		spec.decreases(prev_count - j)
		if prev_segs[j].start == target.start && prev_segs[j].end == target.end {
			return Keep_Result{prev_idx = j, keep = true}
		}
		j += 1
	}
	return Keep_Result{prev_idx = 0, keep = false}
}

// Settling only activates once the composition reading passes `CAP_KEEP_TAIL` (24 kana)
// so short texts keep their entire beginning open to context and model revisions.
@(raven_checked)
can_settle_reading :: proc(reading_len: u16) -> bool {
	return reading_len > CAP_KEEP_TAIL
}

// Advance the settled prefix boundary on append (design 7.2).
// Never settles when `reading_len <= CAP_KEEP_TAIL` (24 kana).
// Above that limit, a segment settles when at least 4 kana follow it, it was unchanged in
// two consecutive displays, and either a model result covered it, the model is off, or at
// least 8 kana follow it and its bit in wait_for_model_mask is clear.
@(raven_checked)
settle :: proc(
	segs: []Segment,
	seg_count: u32,
	reading_len: u16,
	prev_settled: u16,
	unchanged_mask: u64,
	model_covered_mask: u64,
	wait_for_model_mask: u64,
	model_off: bool,
) -> u16 {
	if !can_settle_reading(reading_len) || seg_count > u32(len(segs)) || seg_count > MAX_SEGMENTS {
		return prev_settled
	}
	settled := prev_settled
	i: u32 = 0
	for i < seg_count {
		spec.decreases(seg_count - i)
		seg := segs[i]
		if seg.end <= settled {
			i += 1
			continue
		}
		if seg.start > settled || seg.end > reading_len {
			break
		}
		tail := reading_len - seg.end
		bit := u64(1) << i
		unchanged := (unchanged_mask & bit) != 0
		covered := (model_covered_mask & bit) != 0
		if tail >= SETTLE_TAIL_MIN && unchanged &&
		   (covered || model_off || ((wait_for_model_mask & bit) == 0 && tail >= SETTLE_TAIL_FORCE)) {
			settled = seg.end
			i += 1
		} else {
			break
		}
	}
	return settled
}

// Choose how many leading kana to auto-commit when the composition passes the cap (design 7.3).
// Above 40 kana, commits settled segments beyond the last 24 kana.
// At 48 kana with no settled prefix, commits the first segment. Always returns 0 or a segment end.
@(raven_checked)
commit_boundary :: proc(segs: []Segment, seg_count: u32, reading_len: u16, settled: u16) -> u16 {
	if seg_count == 0 || seg_count > u32(len(segs)) || reading_len <= CAP_SOFT {
		return 0
	}
	cutoff := reading_len - CAP_KEEP_TAIL
	best: u16 = 0
	i: u32 = 0
	for i < seg_count {
		spec.decreases(seg_count - i)
		end := segs[i].end
		if end <= settled && end <= cutoff && end > best {
			best = end
		}
		i += 1
	}
	if best > 0 {
		return best
	}
	if reading_len >= CAP_HARD && segs[0].end <= reading_len {
		return segs[0].end
	}
	return 0
}

// Compute a resized end position for segment `seg_idx` shifted by `delta` characters.
@(raven_checked)
resize :: proc(segs: []Segment, seg_count: u32, seg_idx: u32, delta: i16, reading_len: u16) -> Resize_Result {
	if seg_count > u32(len(segs)) || seg_idx >= seg_count {
		return Resize_Result{start = 0, new_end = 0, ok = false}
	}
	seg := segs[seg_idx]
	target := i32(seg.end) + i32(delta)
	if target <= i32(seg.start) || target > i32(reading_len) {
		return Resize_Result{start = seg.start, new_end = seg.end, ok = false}
	}
	return Resize_Result{start = seg.start, new_end = u16(target), ok = true}
}

// True iff Unicode codepoint `r` is a protected ASCII character (digits, Latin letters,
// or printable ASCII symbols 0x21..=0x7E) that must not be split mid-run when another cut exists.
@(raven_checked)
is_protected_codepoint :: proc(r: u32) -> bool {
	return r >= 0x21 && r <= 0x7E
}

// True for sentence-ending punctuation used as Priority-1 chunk boundaries
// ('。', '｡', '！', '？', '!', '?', '\n', '\r').
@(raven_checked)
is_sentence_end_codepoint :: proc(r: u32) -> bool {
	return r == 0x3002 || r == 0xFF61 || r == 0xFF01 || r == 0xFF1F ||
		r == 0x21 || r == 0x3F || r == 0x0A || r == 0x0D
}

// True for closing quotes/brackets kept attached to preceding sentence-ending punctuation
// ('」', '』', '）', '】', '〉', '》', '〕', '｝', '”', '’').
@(raven_checked)
is_closing_quote_codepoint :: proc(r: u32) -> bool {
	return r == 0x300D || r == 0x300F || r == 0xFF09 || r == 0x3011 ||
		r == 0x3009 || r == 0x300B || r == 0x3015 || r == 0xFF5D ||
		r == 0x201D || r == 0x2019
}

// True for clause-level punctuation and spaces used as Priority-2 chunk boundaries
// ('、', '､', '，', '；', '：', '　', ' ', ',', ';').
@(raven_checked)
is_clause_punct_codepoint :: proc(r: u32) -> bool {
	return r == 0x3001 || r == 0xFF64 || r == 0xFF0C || r == 0xFF1B ||
		r == 0xFF1A || r == 0x3000 || r == 0x20 || r == 0x2C || r == 0x3B
}

// True iff splitting `runes` at `cut` (0 < cut < len(runes)) does not split a contiguous
// protected ASCII run (digits, Latin letters, or printable ASCII symbols).
@(raven_checked)
is_safe_chunk_cut :: proc(runes: []u32, cut: u32) -> bool {
	n := u32(len(runes))
	if cut == 0 || cut >= n {
		return false
	}
	return !(is_protected_codepoint(runes[cut - 1]) && is_protected_codepoint(runes[cut]))
}

// Pure Priority-1 / Priority-2 chunk boundary selector for `runes[pos:]` when
// `len(runes) - pos > max_len`. Prefers the latest safe sentence-ending punctuation
// (with immediate closing quotes/brackets while <= pos + max_len), then the latest
// safe clause punctuation inside (pos, pos + max_len].
@(raven_checked)
find_punctuation_cut :: proc(runes: []u32, pos: u32, max_len: u32) -> Chunk_Cut {
	n := u32(len(runes))
	if max_len == 0 || pos >= n || n - pos <= max_len {
		return Chunk_Cut{cut = 0, found = false}
	}
	max_end := pos + max_len

	// Priority 1: sentence-ending punctuation with trailing closing quotes/brackets.
	rem1 := max_len
	for rem1 > 0 {
		spec.decreases(rem1)
		i := pos + rem1 - 1
		if is_sentence_end_codepoint(runes[i]) {
			c := i + 1
			for c < max_end && is_closing_quote_codepoint(runes[c]) {
				spec.decreases(max_end - c)
				c += 1
			}
			if is_safe_chunk_cut(runes, c) {
				return Chunk_Cut{cut = c, found = true}
			}
		}
		rem1 -= 1
	}

	// Priority 2: clause punctuation / whitespace.
	rem2 := max_len
	for rem2 > 0 {
		spec.decreases(rem2)
		i := pos + rem2 - 1
		if is_clause_punct_codepoint(runes[i]) {
			c := i + 1
			if is_safe_chunk_cut(runes, c) {
				return Chunk_Cut{cut = c, found = true}
			}
		}
		rem2 -= 1
	}

	return Chunk_Cut{cut = 0, found = false}
}

// Pure Priority-3 chunk boundary selector for unpunctuated spans where `len(runes) - pos > max_len`.
// Selects the latest safe bunsetsu segment boundary leaving at least `lookahead` runes inside
// the window, falling back to any safe segment boundary < max_len, any safe cut <= max_len,
// and finally `pos + max_len` (only when a single contiguous protected run spans the whole window).
// Always satisfies `pos < cut <= min(len(runes), pos + max_len)` when `pos < len(runes) && max_len > 0`.
@(raven_checked)
choose_segment_cut :: proc(runes: []u32, pos: u32, max_len: u32, seg_ends: []u16, lookahead: u32) -> u32 {
	n := u32(len(runes))
	if max_len == 0 || pos >= n {
		return pos
	}
	if n - pos <= max_len {
		return n
	}
	max_end := pos + max_len
	safe_limit: u32 = 1
	if max_len > lookahead {
		safe_limit = max_len - lookahead
	}
	n_segs := u32(len(seg_ends))

	// Pass 1: latest safe bunsetsu boundary with intact right lookahead.
	best1: u32 = 0
	j1: u32 = 0
	for j1 < n_segs {
		spec.decreases(n_segs - j1)
		ei := u32(seg_ends[j1])
		if ei > best1 && ei <= safe_limit && is_safe_chunk_cut(runes, pos + ei) {
			best1 = ei
		}
		j1 += 1
	}
	if best1 > 0 {
		return pos + best1
	}

	// Pass 2: latest safe bunsetsu boundary strictly before the window edge.
	best2: u32 = 0
	j2: u32 = 0
	for j2 < n_segs {
		spec.decreases(n_segs - j2)
		ei := u32(seg_ends[j2])
		if ei > best2 && ei < max_len && is_safe_chunk_cut(runes, pos + ei) {
			best2 = ei
		}
		j2 += 1
	}
	if best2 > 0 {
		return pos + best2
	}

	// Pass 3: latest safe non-protected boundary inside (pos, max_end].
	rem := max_len
	for rem > 0 {
		spec.decreases(rem)
		c := pos + rem
		if is_safe_chunk_cut(runes, c) {
			return c
		}
		rem -= 1
	}

	// Pass 4: entire window is one contiguous protected run; cutting at max_end
	// still preserves every protected rune verbatim when chunks are concatenated.
	return max_end
}

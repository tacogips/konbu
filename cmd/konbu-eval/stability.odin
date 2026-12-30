package konbu_eval

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "konbu:engine"

// Display_Span represents one displayed or committed segment in absolute reading-rune coordinates.
@(private)
Display_Span :: struct {
	abs_start: u32,
	abs_end:   u32,
	surface:   string,
}

// Display_Sample references a contiguous slice of non-final segments captured at one key step.
@(private)
Display_Sample :: struct {
	seg_start: int,
	seg_count: int,
	key_index: int,
}

// Stability_Counts holds character-level display-change counts across a row or corpus.
@(private)
Stability_Counts :: struct {
	chars_shown:      i64,
	chars_changed:    i64,
	boundary_changes: i64,
}

// Sample_Diff_Trace records one sample where character-level and legacy segment-level
// counts differ, for audit and comparison reporting.
@(private)
Sample_Diff_Trace :: struct {
	key_index:      int,
	abs_start:      u32,
	abs_end:        u32,
	shown_segs:     string,
	final_segs:     string,
	shown_surface:  string,
	final_surface:  string,
	chars_shown:    i64,
	new_changed:    i64,
	legacy_changed: i64,
	boundary_only:  bool,
}

// Stability_Tracker is the single shared display-change tracker used by both
// dictionary typing evaluation (`eval:typing`) and model typing evaluation (`eval:context`).
// It owns pre-key segments, committed final segments, and sampled non-final displays,
// and compares displayed characters over spans aligned at common reading boundaries (P7, LE13).
@(private)
Stability_Tracker :: struct {
	allocator:       runtime.Allocator,
	committed_runes: u32,
	pre_segs:        [dynamic]Display_Span,
	final_segs:      [dynamic]Display_Span,
	sample_segs:     [dynamic]Display_Span,
	samples:         [dynamic]Display_Sample,
}

@(private)
stability_tracker_init :: proc(tr: ^Stability_Tracker, allocator := context.allocator) {
	tr^ = Stability_Tracker{
		allocator   = allocator,
		pre_segs    = make([dynamic]Display_Span, 0, 16, allocator),
		final_segs  = make([dynamic]Display_Span, 0, 32, allocator),
		sample_segs = make([dynamic]Display_Span, 0, 128, allocator),
		samples     = make([dynamic]Display_Sample, 0, 64, allocator),
	}
}

@(private)
stability_tracker_reset :: proc(tr: ^Stability_Tracker) {
	if tr == nil {
		return
	}
	for s in tr.pre_segs {
		delete(s.surface, tr.allocator)
	}
	clear(&tr.pre_segs)
	for s in tr.final_segs {
		delete(s.surface, tr.allocator)
	}
	clear(&tr.final_segs)
	for s in tr.sample_segs {
		delete(s.surface, tr.allocator)
	}
	clear(&tr.sample_segs)
	clear(&tr.samples)
	tr.committed_runes = 0
}

@(private)
stability_tracker_destroy :: proc(tr: ^Stability_Tracker) {
	if tr == nil {
		return
	}
	stability_tracker_reset(tr)
	delete(tr.pre_segs)
	delete(tr.final_segs)
	delete(tr.sample_segs)
	delete(tr.samples)
}

// stability_tracker_capture_pre saves the composition's current display segments
// (in composition-relative reading-rune offsets) right before a key event runs.
@(private)
stability_tracker_capture_pre :: proc(tr: ^Stability_Tracker, disp: []engine.Session_Segment) {
	for s in tr.pre_segs {
		delete(s.surface, tr.allocator)
	}
	clear(&tr.pre_segs)
	for sg in disp {
		sc, err := strings.clone(sg.surface, tr.allocator)
		if err != nil {
			continue
		}
		_, _ = append(&tr.pre_segs, Display_Span{
			abs_start = u32(sg.start),
			abs_end   = u32(sg.end),
			surface   = sc,
		})
	}
}

// stability_tracker_capture_pre_spans is the raw-span equivalent of capture_pre for unit tests.
@(private)
stability_tracker_capture_pre_spans :: proc(tr: ^Stability_Tracker, spans: []Display_Span) {
	for s in tr.pre_segs {
		delete(s.surface, tr.allocator)
	}
	clear(&tr.pre_segs)
	for sg in spans {
		sc, err := strings.clone(sg.surface, tr.allocator)
		if err != nil {
			continue
		}
		_, _ = append(&tr.pre_segs, Display_Span{
			abs_start = sg.abs_start,
			abs_end   = sg.abs_end,
			surface   = sc,
		})
	}
}

// stability_tracker_record_commit appends committed final segments covering `ins_read`.
// When a prefix of `pre_segs` exactly matches `(ins_surf, ins_read)`, those finer
// segment boundaries are preserved in `final_segs`; otherwise one committed span is recorded.
@(private)
stability_tracker_record_commit :: proc(tr: ^Stability_Tracker, ins_surf: string, ins_read: string) {
	if len(ins_read) == 0 {
		return
	}
	ins_runes := u32(utf8.rune_count_in_string(ins_read))
	covered: u32 = 0
	surf_pos := 0
	exact_pre := true
	cut := 0
	for ps, idx in tr.pre_segs {
		if ps.abs_end <= ins_runes {
			if ps.abs_start != covered ||
			   surf_pos + len(ps.surface) > len(ins_surf) ||
			   ins_surf[surf_pos:surf_pos + len(ps.surface)] != ps.surface {
				exact_pre = false
				break
			}
			surf_pos += len(ps.surface)
			covered = ps.abs_end
			cut = idx + 1
		} else {
			break
		}
	}
	if exact_pre && covered == ins_runes && surf_pos == len(ins_surf) && cut > 0 {
		for j in 0 ..< cut {
			sc, err := strings.clone(tr.pre_segs[j].surface, tr.allocator)
			if err != nil {
				continue
			}
			_, _ = append(&tr.final_segs, Display_Span{
				abs_start = tr.committed_runes + tr.pre_segs[j].abs_start,
				abs_end   = tr.committed_runes + tr.pre_segs[j].abs_end,
				surface   = sc,
			})
		}
	} else {
		sc, err := strings.clone(ins_surf, tr.allocator)
		if err == nil {
			_, _ = append(&tr.final_segs, Display_Span{
				abs_start = tr.committed_runes,
				abs_end   = tr.committed_runes + ins_runes,
				surface   = sc,
			})
		}
	}
	tr.committed_runes += ins_runes
}

// stability_tracker_sample captures all non-final displayed segments (`disp[:len(disp)-1]`)
// when no romaji consonant is pending (`pending == ""`) and at least 2 segments exist.
@(private)
stability_tracker_sample :: proc(
	tr: ^Stability_Tracker,
	disp: []engine.Session_Segment,
	pending: string,
	key_index: int = 0,
) {
	if pending != "" || len(disp) < 2 {
		return
	}
	start_idx := len(tr.sample_segs)
	n_non_final := len(disp) - 1
	added := 0
	for si in 0 ..< n_non_final {
		sc, err := strings.clone(disp[si].surface, tr.allocator)
		if err != nil {
			continue
		}
		_, _ = append(&tr.sample_segs, Display_Span{
			abs_start = tr.committed_runes + u32(disp[si].start),
			abs_end   = tr.committed_runes + u32(disp[si].end),
			surface   = sc,
		})
		added += 1
	}
	if added > 0 {
		_, _ = append(&tr.samples, Display_Sample{
			seg_start = start_idx,
			seg_count = added,
			key_index = key_index,
		})
	}
}

// stability_tracker_sample_spans is the raw-span equivalent of sample for unit tests.
// `spans` are in composition-relative reading-rune offsets; the last span is treated
// as the still-growing final segment and excluded from sampling.
@(private)
stability_tracker_sample_spans :: proc(
	tr: ^Stability_Tracker,
	spans: []Display_Span,
	pending: string,
	key_index: int = 0,
) {
	if pending != "" || len(spans) < 2 {
		return
	}
	start_idx := len(tr.sample_segs)
	n_non_final := len(spans) - 1
	added := 0
	for si in 0 ..< n_non_final {
		sc, err := strings.clone(spans[si].surface, tr.allocator)
		if err != nil {
			continue
		}
		_, _ = append(&tr.sample_segs, Display_Span{
			abs_start = tr.committed_runes + spans[si].abs_start,
			abs_end   = tr.committed_runes + spans[si].abs_end,
			surface   = sc,
		})
		added += 1
	}
	if added > 0 {
		_, _ = append(&tr.samples, Display_Sample{
			seg_start = start_idx,
			seg_count = added,
			key_index = key_index,
		})
	}
}

// lcs_rune_len returns the length of the longest common subsequence of `a` and `b`.
@(private = "file")
lcs_rune_len :: proc(a: []rune, b: []rune, allocator: runtime.Allocator) -> int {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	cols := len(b) + 1
	stack_prev: [257]int
	stack_curr: [257]int
	prev: []int
	curr: []int
	heap_buf: []int
	if cols <= len(stack_prev) {
		prev = stack_prev[:cols]
		curr = stack_curr[:cols]
	} else {
		var_buf, err := make([]int, cols * 2, allocator)
		if err != nil {
			// Fallback to exact common prefix + suffix if heap allocation fails.
			p := 0
			for p < len(a) && p < len(b) && a[p] == b[p] {
				p += 1
			}
			s := 0
			for s < len(a) - p && s < len(b) - p && a[len(a) - 1 - s] == b[len(b) - 1 - s] {
				s += 1
			}
			return p + s
		}
		heap_buf = var_buf
		prev = heap_buf[:cols]
		curr = heap_buf[cols:]
	}
	defer if heap_buf != nil {
		delete(heap_buf, allocator)
	}

	for ra in a {
		curr[0] = 0
		for rb, j in b {
			if ra == rb {
				curr[j + 1] = prev[j] + 1
			} else {
				up := prev[j + 1]
				left := curr[j]
				curr[j + 1] = up if up >= left else left
			}
		}
		prev, curr = curr, prev
	}
	return prev[len(b)]
}

@(private = "file")
decode_runes_into :: proc(s: string, stack_buf: []rune, allocator: runtime.Allocator) -> (runes: []rune, owned: bool) {
	n := utf8.rune_count_in_string(s)
	if n == 0 {
		return nil, false
	}
	dst: []rune
	if n <= len(stack_buf) {
		dst = stack_buf[:n]
	} else {
		buf, err := make([]rune, n, allocator)
		if err != nil {
			return nil, false
		}
		dst = buf
		owned = true
	}
	idx := 0
	pos := 0
	for pos < len(s) && idx < n {
		r, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 {
			break
		}
		dst[idx] = r
		idx += 1
		pos += w
	}
	return dst[:idx], owned
}

// count_changed_displayed_runes counts how many displayed runes of `shown` changed relative
// to `final_s`. When `aligned` is true, both strings represent the exact same reading span;
// when `aligned` is false, `final_s` covers `shown`'s reading span plus trailing reading,
// so `shown` is compared against the leading `min(len(shown), len(final_s))` runes of `final_s`.
@(private = "file")
count_changed_displayed_runes :: proc(
	shown: string,
	final_s: string,
	aligned: bool,
	allocator: runtime.Allocator,
) -> i64 {
	if aligned && shown == final_s {
		return 0
	}
	if !aligned && strings.has_prefix(final_s, shown) {
		return 0
	}
	stack_s: [256]rune
	stack_f: [256]rune
	rs, own_s := decode_runes_into(shown, stack_s[:], allocator)
	defer if own_s do delete(rs, allocator)
	rf, own_f := decode_runes_into(final_s, stack_f[:], allocator)
	defer if own_f do delete(rf, allocator)

	if len(rs) == 0 {
		return 0
	}
	target := rf
	if !aligned && len(target) > len(rs) {
		target = target[:len(rs)]
	}
	lcs := lcs_rune_len(rs, target, allocator)
	changed := len(rs) - lcs
	if aligned && changed == 0 && shown != final_s {
		// `shown` was a strict subsequence of `final_s` over the exact same reading span
		// (e.g. okurigana inserted inside the span): at least 1 character changed.
		changed = 1
	}
	return i64(changed)
}

@(private = "file")
concat_spans_surface :: proc(spans: []Display_Span, sb: ^strings.Builder) -> string {
	strings.builder_reset(sb)
	for sp in spans {
		strings.write_string(sb, sp.surface)
	}
	return strings.to_string(sb^)
}

// compare_sample_to_final compares one sampled non-final display against `final_segs`
// over consecutive spans aligned at common reading boundaries (LE13).
@(private = "file")
compare_sample_to_final :: proc(
	sample: []Display_Span,
	final_segs: []Display_Span,
	allocator: runtime.Allocator,
	sb_shown: ^strings.Builder,
	sb_final: ^strings.Builder,
) -> (shown: i64, changed: i64, boundary_changes: i64) {
	if len(sample) == 0 {
		return 0, 0, 0
	}
	for sp in sample {
		shown += i64(utf8.rune_count_in_string(sp.surface))
	}
	if shown == 0 {
		return 0, 0, 0
	}
	if len(final_segs) == 0 {
		return shown, shown, 0
	}

	a0 := sample[0].abs_start
	fi := 0
	for fi < len(final_segs) && final_segs[fi].abs_end <= a0 {
		fi += 1
	}
	if fi >= len(final_segs) || final_segs[fi].abs_start != a0 {
		// Unaligned start (does not occur in normal sessions where committed_runes is a boundary).
		return shown, shown, 0
	}

	si := 0
	for si < len(sample) {
		if fi >= len(final_segs) {
			for k in si ..< len(sample) {
				changed += i64(utf8.rune_count_in_string(sample[k].surface))
			}
			break
		}

		s_idx := si
		f_idx := fi
		s_end := sample[s_idx].abs_end
		f_end := final_segs[f_idx].abs_end
		aligned := false

		for {
			if s_end == f_end {
				aligned = true
				break
			}
			if s_end < f_end {
				if s_idx + 1 < len(sample) {
					s_idx += 1
					s_end = sample[s_idx].abs_end
				} else {
					// Sample ended inside final_segs[f_idx] (non-final merged with following segment).
					break
				}
			} else {
				if f_idx + 1 < len(final_segs) {
					f_idx += 1
					f_end = final_segs[f_idx].abs_end
				} else {
					break
				}
			}
		}

		shown_str := concat_spans_surface(sample[si:s_idx + 1], sb_shown)
		final_str := concat_spans_surface(final_segs[fi:f_idx + 1], sb_final)

		c := count_changed_displayed_runes(shown_str, final_str, aligned, allocator)
		changed += c
		if c == 0 {
			seg_differed := !aligned || (s_idx - si) != (f_idx - fi)
			if !seg_differed {
				for k in 0 ..= (s_idx - si) {
					if sample[si + k].abs_end != final_segs[fi + k].abs_end {
						seg_differed = true
						break
					}
				}
			}
			if seg_differed {
				boundary_changes += 1
			}
		}

		if !aligned {
			break
		}
		si = s_idx + 1
		fi = f_idx + 1
	}
	return shown, changed, boundary_changes
}

// legacy_sample_changed computes the pre-LE13 segment-boundary matching count on one sample,
// kept private for audit comparisons between old and new metrics.
@(private)
legacy_sample_changed :: proc(sample: []Display_Span, final_segs: []Display_Span) -> i64 {
	changed: i64 = 0
	for sn in sample {
		chars := i64(utf8.rune_count_in_string(sn.surface))
		i := 0
		for i < len(final_segs) && final_segs[i].abs_start < sn.abs_start {
			i += 1
		}
		matched := false
		if i < len(final_segs) && final_segs[i].abs_start == sn.abs_start {
			pos := 0
			cur_end := sn.abs_start
			ok_m := true
			for i < len(final_segs) && cur_end < sn.abs_end {
				fs := final_segs[i]
				if fs.abs_start != cur_end || fs.abs_end > sn.abs_end ||
				   pos + len(fs.surface) > len(sn.surface) ||
				   sn.surface[pos:pos + len(fs.surface)] != fs.surface {
					ok_m = false
					break
				}
				pos += len(fs.surface)
				cur_end = fs.abs_end
				i += 1
			}
			matched = ok_m && cur_end == sn.abs_end && pos == len(sn.surface)
		}
		if !matched {
			changed += chars
		}
	}
	return changed
}

// stability_tracker_finish evaluates all captured samples against `tr.final_segs`
// and returns total displayed characters, changed characters, and boundary-only changes.
@(private)
stability_tracker_finish :: proc(tr: ^Stability_Tracker) -> Stability_Counts {
	counts := Stability_Counts{}
	sb_shown: strings.Builder
	sb_final: strings.Builder
	strings.builder_init(&sb_shown, tr.allocator)
	strings.builder_init(&sb_final, tr.allocator)
	defer {
		strings.builder_destroy(&sb_shown)
		strings.builder_destroy(&sb_final)
	}

	for sm in tr.samples {
		seg_slice := tr.sample_segs[sm.seg_start:sm.seg_start + sm.seg_count]
		sh, ch, bc := compare_sample_to_final(seg_slice, tr.final_segs[:], tr.allocator, &sb_shown, &sb_final)
		counts.chars_shown += sh
		counts.chars_changed += ch
		counts.boundary_changes += bc
	}
	return counts
}

// stability_tracker_diff_traces evaluates both the new character-based metric and the
// legacy segment-based metric on `tr`, appending a trace entry for every sample where they differ.
// Caller must free returned `Sample_Diff_Trace` surface strings with `free_sample_diff_traces`.
@(private)
stability_tracker_diff_traces :: proc(
	tr: ^Stability_Tracker,
	traces: ^[dynamic]Sample_Diff_Trace,
	allocator := context.allocator,
) -> (new_counts: Stability_Counts, legacy_changed: i64) {
	sb_shown: strings.Builder
	sb_final: strings.Builder
	strings.builder_init(&sb_shown, allocator)
	strings.builder_init(&sb_final, allocator)
	defer {
		strings.builder_destroy(&sb_shown)
		strings.builder_destroy(&sb_final)
	}

	for sm in tr.samples {
		seg_slice := tr.sample_segs[sm.seg_start:sm.seg_start + sm.seg_count]
		sh, ch, bc := compare_sample_to_final(seg_slice, tr.final_segs[:], allocator, &sb_shown, &sb_final)
		leg := legacy_sample_changed(seg_slice, tr.final_segs[:])
		new_counts.chars_shown += sh
		new_counts.chars_changed += ch
		new_counts.boundary_changes += bc
		legacy_changed += leg

		if ch != leg && traces != nil && len(seg_slice) > 0 {
			a0 := seg_slice[0].abs_start
			ap := seg_slice[len(seg_slice) - 1].abs_end
			shown_all := concat_spans_surface(seg_slice, &sb_shown)
			sb_sseg: strings.Builder
			sb_fseg: strings.Builder
			strings.builder_init(&sb_sseg, allocator)
			strings.builder_init(&sb_fseg, allocator)
			for sp, k in seg_slice {
				if k > 0 do strings.write_byte(&sb_sseg, '|')
				strings.write_string(&sb_sseg, sp.surface)
			}
			strings.builder_reset(&sb_final)
			first_f := true
			for fs in tr.final_segs {
				if fs.abs_end <= a0 {
					continue
				}
				if fs.abs_start >= ap {
					break
				}
				if !first_f do strings.write_byte(&sb_fseg, '|')
				first_f = false
				strings.write_string(&sb_fseg, fs.surface)
				strings.write_string(&sb_final, fs.surface)
			}
			final_all := strings.to_string(sb_final)
			sc_shown, _ := strings.clone(shown_all, allocator)
			sc_final, _ := strings.clone(final_all, allocator)
			_, _ = append(traces, Sample_Diff_Trace{
				key_index      = sm.key_index,
				abs_start      = a0,
				abs_end        = ap,
				shown_segs     = strings.to_string(sb_sseg),
				final_segs     = strings.to_string(sb_fseg),
				shown_surface  = sc_shown,
				final_surface  = sc_final,
				chars_shown    = sh,
				new_changed    = ch,
				legacy_changed = leg,
				boundary_only  = (ch == 0 && bc > 0),
			})
		}
	}
	return new_counts, legacy_changed
}

@(private)
free_sample_diff_traces :: proc(traces: ^[dynamic]Sample_Diff_Trace, allocator := context.allocator) {
	for tr in traces^ {
		delete(tr.shown_segs, allocator)
		delete(tr.final_segs, allocator)
		delete(tr.shown_surface, allocator)
		delete(tr.final_surface, allocator)
	}
	delete(traces^)
}

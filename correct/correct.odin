package correct

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/rank"
import "konbu:dictfile"
import "konbu:model"

MAX_BATCHES_PER_PART   :: 32
MAX_ALTS_PER_BATCH     :: model.MAX_CANDIDATES - 1 // 15 replacements + original at index 0
MAX_FINDINGS           :: 32
DEFAULT_MAX_TOKENS     :: 256
BATCH_DEADLINE_MS      :: 500
TOTAL_DEADLINE_MS      :: 15000

DEFAULT_LM_WEIGHT       :: rank.DEFAULT_LM_WEIGHT // 10
DEFAULT_DICT_WEIGHT     :: i32(0)                 // tuned on tune half: contextual LM gain; dict cost enforced via alt_cost_limit & auto_dict_limit
DEFAULT_ALT_COST_LIMIT  :: i32(3000)
DEFAULT_SUGGEST_GAIN    :: i64(15000)             // 3.00 nats * 500 * lm_weight(10) (tuned on tune half)
DEFAULT_AUTO_GAIN       :: i64(30000)             // 6.00 nats * 500 * lm_weight(10) (tuned on tune half)
DEFAULT_AUTO_DICT_LIMIT :: i32(1000)
DEFAULT_NAME_MARGIN     :: rank.DEFAULT_NAME_MARGIN // 15,000 (3.00 nats)

Error :: enum u8 {
	None,
	No_Model,
	Bad_Dict,
	Invalid_Utf8,
	Text_Too_Long,
	Invalid_Range,
	Bad_Thresholds,
	Out_Of_Memory,
	Internal,
}

Gain_Level :: enum u8 {
	Low,
	Medium,
	High,
}

// Tunable thresholds for range correction (design 10.2).
// Gain values are in `core/rank.mix` units: 1.0 nat = 500 * lm_weight (5,000 for lm_weight = 10).
Thresholds :: struct {
	lm_weight:           i32,
	dict_weight:         i32,
	alt_cost_limit:      i32,
	suggest_gain:        i64,
	auto_gain:           i64,
	auto_dict_limit:     i32,
	name_margin:         i64,
	check_pure_hiragana: bool,
}

DEFAULT_THRESHOLDS :: Thresholds{
	lm_weight           = DEFAULT_LM_WEIGHT,
	dict_weight         = DEFAULT_DICT_WEIGHT,
	alt_cost_limit      = DEFAULT_ALT_COST_LIMIT,
	suggest_gain        = DEFAULT_SUGGEST_GAIN,
	auto_gain           = DEFAULT_AUTO_GAIN,
	auto_dict_limit     = DEFAULT_AUTO_DICT_LIMIT,
	name_margin         = DEFAULT_NAME_MARGIN,
	check_pure_hiragana = false,
}

default_thresholds :: proc() -> Thresholds {
	return DEFAULT_THRESHOLDS
}

validate_thresholds :: proc(t: Thresholds) -> bool {
	if t.lm_weight <= 0 || t.lm_weight > rank.MAX_WEIGHT {
		return false
	}
	if t.dict_weight < 0 || t.dict_weight > rank.MAX_WEIGHT {
		return false
	}
	if t.alt_cost_limit < 0 || t.auto_dict_limit < 0 {
		return false
	}
	if t.suggest_gain < 0 || t.auto_gain < t.suggest_gain {
		return false
	}
	if t.name_margin < 0 || t.name_margin > rank.MAX_MARGIN {
		return false
	}
	return true
}

gain_nats :: proc(gain_val: i64, lm_weight: i32 = rank.DEFAULT_LM_WEIGHT) -> f64 {
	if lm_weight <= 0 {
		return 0
	}
	return f64(gain_val) / (500.0 * f64(lm_weight))
}

// Map gain into the three display levels of design 11.1.
gain_level :: proc(gain_val: i64, thresholds: Thresholds = DEFAULT_THRESHOLDS) -> Gain_Level {
	if gain_val >= thresholds.auto_gain {
		return .High
	}
	mid := thresholds.suggest_gain + (thresholds.auto_gain - thresholds.suggest_gain) / 2
	if gain_val >= mid {
		return .Medium
	}
	return .Low
}

Finding_Alt :: struct {
	surface:         string,
	gain:            i64,
	dict_cost_delta: i32,
	eligible:        bool,
}

Finding :: struct {
	part_idx:        u16,
	byte_start:      u32,
	byte_end:        u32,
	utf16_start:     u32,
	utf16_len:       u32,
	original:        string,
	reading:         string,
	proposal:        string,
	gain:            i64,
	dict_cost_delta: i32,
	eligible:        bool,
	alternatives:    []Finding_Alt,
}

Check_Stats :: struct {
	parts_total:          u16,
	parts_checked:        u16, // fully evaluated parts (all batches succeeded or 0 batches needed)
	parts_partial:        u16, // parts with >=1 succeeded batch and >=1 failed/missed/cut batch
	parts_failed:         u16, // parts with 0 succeeded batches and >=1 failed batch or analysis error
	parts_skipped_tokens: u16,
	parts_no_recovery:    u16,
	skipped_chars:        u32,
	batches_built:        u32,
	batches_done:         u32,
	batches_failed:       u32,
	alts_dropped_cap:     u32,
	no_model:             bool,
	cut:                  bool,
}

// True when any part or batch did not complete evaluation (LT13).
check_is_incomplete :: proc(stats: Check_Stats) -> bool {
	if stats.no_model {
		return true
	}
	return stats.cut ||
		stats.batches_failed > 0 ||
		stats.parts_partial > 0 ||
		stats.parts_failed > 0 ||
		stats.parts_skipped_tokens > 0 ||
		stats.parts_checked < stats.parts_total
}

Result :: struct {
	findings: []Finding,
	stats:    Check_Stats,
}

Batch :: struct {
	part_idx:      u16,
	batch_idx:     u16,
	in_part_idx:   u8,
	last_of_part:  bool,
	left:          string, // borrowed from active Sentence_Analysis
	right:         string, // borrowed from active Sentence_Analysis
	reading:       string, // borrowed from active Sentence_Analysis
	context_range: model.Context_Range,
	candidates:    [model.MAX_CANDIDATES]string, // owned by Checker until next batch / destroy
	cand_count:    u8,
	alt_indices:   [MAX_ALTS_PER_BATCH]u32,
}

Checker :: struct {
	allocator:                   runtime.Allocator,
	dict:                        dictfile.View,
	selected:                    string, // borrowed from caller for lifetime of Checker
	left_ctx:                    string, // borrowed from caller for lifetime of Checker
	right_ctx:                   string, // borrowed from caller for lifetime of Checker
	context_range:               model.Context_Range,
	thresholds:                  Thresholds,
	max_tokens:                  int,
	has_model:                   bool,
	fits_proc:                   proc(h: model.Handle, r: model.Request) -> bool,
	fits_handle:                 model.Handle,
	defer_token_limit_to_worker: bool,
	done:                        bool,

	parts:                 [dynamic]Part_Span,
	next_part_idx:         int,

	has_active_part:       bool,
	active_part:           Sentence_Analysis,
	active_capped_alt:     int,
	active_batch_num:      int, // total batches for active_part (<= MAX_BATCHES_PER_PART)
	active_batch_cur:      int, // next batch index within active_part to materialize
	active_batches_done:   int,
	active_batches_failed: int,

	in_flight:             bool,
	cur_batch:             Batch,

	raw_findings:          [dynamic]Finding,
	scored_sink:           ^Scored_Check,
	stats:                 Check_Stats,
	work:                  Work_Counters,
	last_error:            Error,
}

free_finding :: proc(f: ^Finding, allocator := context.allocator) {
	if f == nil {
		return
	}
	if f.original != "" do delete(f.original, allocator)
	if f.reading != "" do delete(f.reading, allocator)
	if f.proposal != "" do delete(f.proposal, allocator)
	for &alt in f.alternatives {
		if alt.surface != "" do delete(alt.surface, allocator)
	}
	if f.alternatives != nil do delete(f.alternatives, allocator)
	f^ = Finding{}
}

free_findings :: proc(list: []Finding, allocator := context.allocator) {
	for &f in list {
		free_finding(&f, allocator)
	}
	if list != nil do delete(list, allocator)
}

free_result :: proc(r: ^Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	free_findings(r.findings, allocator)
	r^ = Result{}
}

@(private = "file")
free_batch_strings :: proc(b: ^Batch, allocator: runtime.Allocator) {
	for i in 0 ..< int(b.cand_count) {
		if b.candidates[i] != "" {
			delete(b.candidates[i], allocator)
			b.candidates[i] = ""
		}
	}
	b.cand_count = 0
}

checker_destroy :: proc(c: ^Checker) {
	if c == nil {
		return
	}
	alloc := c.allocator
	free_batch_strings(&c.cur_batch, alloc)
	if c.has_active_part {
		sentence_analysis_destroy(&c.active_part)
		c.has_active_part = false
	}
	delete(c.parts)
	for &f in c.raw_findings {
		free_finding(&f, alloc)
	}
	delete(c.raw_findings)
	c^ = Checker{}
}

// Initialize a one-sentence-at-a-time, one-batch-at-a-time checker (design 10.1, 10.2).
// Caller keeps `selected`, `left_ctx`, `right_ctx`, `dict_view`, and `fits_handle` alive until `checker_destroy`.
// When `fits_proc != nil && fits_handle != nil`, sentence token-budget checks use the open model's exact tokenizer.
// When `defer_token_limit_to_worker` is true and no `fits_proc` is attached, skips the rune-count heuristic so
// the async worker's exact `adapter.fits` check (`.Too_Long` -> `apply_batch_over_budget`) decides token fit.
// When `has_model` is false, sets `stats.no_model = true`, produces 0 batches and returns `.No_Model`.
checker_init :: proc(
	c: ^Checker,
	dict_view: dictfile.View,
	selected: string,
	left_ctx: string = "",
	right_ctx: string = "",
	has_model: bool = true,
	max_tokens: int = DEFAULT_MAX_TOKENS,
	thresholds: Thresholds = DEFAULT_THRESHOLDS,
	allocator := context.allocator,
	fits_proc: proc(h: model.Handle, r: model.Request) -> bool = nil,
	fits_handle: model.Handle = nil,
	defer_token_limit_to_worker: bool = false,
	context_range: model.Context_Range = {},
) -> Error {
	c^ = Checker{
		allocator                   = allocator,
		dict                        = dict_view,
		selected                    = selected,
		left_ctx                    = left_ctx,
		right_ctx                   = right_ctx,
		context_range               = model.resolve_context_range(context_range),
		thresholds                  = thresholds,
		max_tokens                  = max_tokens if max_tokens > 0 else DEFAULT_MAX_TOKENS,
		has_model                   = has_model,
		fits_proc                   = fits_proc,
		fits_handle                 = fits_handle,
		defer_token_limit_to_worker = defer_token_limit_to_worker,
	}

	if !has_model {
		c.stats.no_model = true
		c.done = true
		return .No_Model
	}
	if !validate_thresholds(thresholds) {
		c.done = true
		return .Bad_Thresholds
	}
	if !dict_view_usable(dict_view) {
		c.done = true
		return .Bad_Dict
	}

	parts, _, serr := split_sentences(selected, allocator, &c.work)
	if serr != .None {
		c.done = true
		return serr
	}
	c.parts = parts
	c.stats.parts_total = u16(min(len(parts), int(max(u16))))
	if len(parts) == 0 {
		c.done = true
	}
	return .None
}

// Fallback rune-count budget check used only when no model tokenizer (`fits_proc`) is attached.
// Avoids any non-BMP penalty so supplementary characters like emoji are not falsely rejected
// before reaching a model tokenizer (LT14 / LM1).
@(private = "file")
sentence_exceeds_token_limit_fallback :: proc(a: ^Sentence_Analysis, max_tokens: int) -> bool {
	if max_tokens <= 0 {
		return false
	}
	max_cand_runes := a.sentence_runes
	for alt in a.alts {
		sg := a.segs[alt.seg_idx]
		orig_r := utf8.rune_count_in_string(sg.surface)
		alt_r := utf8.rune_count_in_string(alt.surface)
		cand_r := a.sentence_runes - orig_r + alt_r
		if cand_r > max_cand_runes {
			max_cand_runes = cand_r
		}
	}
	return a.reading_runes + max_cand_runes + 7 > max_tokens
}

// Decide whether sentence `a` and all retained replacements (`a.alts[:capped]`) fit within the
// open model's exact token budget (LT14 / LM1).
@(private = "file")
sentence_fits_model :: proc(c: ^Checker, a: ^Sentence_Analysis, capped: int) -> (bool, Error) {
	if c.fits_proc != nil && c.fits_handle != nil {
		orig_cands := [1]string{a.sentence}
		req0 := model.Request{
			left          = a.left_ctx,
			right         = a.right_ctx,
			reading       = a.reading,
			candidates    = orig_cands[:],
			context_range = c.context_range,
		}
		if !c.fits_proc(c.fits_handle, req0) {
			return false, .None
		}
		if capped <= 0 {
			return true, .None
		}
		buf: [model.MAX_CANDIDATES]string
		buf_len := 0
		flush_chunk :: proc(
			c: ^Checker,
			a: ^Sentence_Analysis,
			buf: ^[model.MAX_CANDIDATES]string,
			buf_len: ^int,
		) -> bool {
			if buf_len^ == 0 {
				return true
			}
			req := model.Request{
				left          = a.left_ctx,
				right         = a.right_ctx,
				reading       = a.reading,
				candidates    = buf[:buf_len^],
				context_range = c.context_range,
			}
			ok := c.fits_proc(c.fits_handle, req)
			for i in 0 ..< buf_len^ {
				delete(buf[i], c.allocator)
				buf[i] = ""
			}
			buf_len^ = 0
			return ok
		}
		defer {
			for i in 0 ..< buf_len {
				if buf[i] != "" {
					delete(buf[i], c.allocator)
					buf[i] = ""
				}
			}
		}
		for k in 0 ..< capped {
			alt := a.alts[k]
			sg := a.segs[alt.seg_idx]
			cand_s, cerr := build_replaced_sentence(a.sentence, sg, alt.surface, c.allocator)
			if cerr != .None {
				return false, .Out_Of_Memory
			}
			buf[buf_len] = cand_s
			buf_len += 1
			if buf_len == model.MAX_CANDIDATES {
				if !flush_chunk(c, a, &buf, &buf_len) {
					return false, .None
				}
			}
		}
		if !flush_chunk(c, a, &buf, &buf_len) {
			return false, .None
		}
		return true, .None
	}
	if c.defer_token_limit_to_worker {
		return true, .None
	}
	return !sentence_exceeds_token_limit_fallback(a, c.max_tokens), .None
}

// Collect scored alternatives for the active sentence into `c.raw_findings`.
@(private = "file")
harvest_active_part_findings :: proc(c: ^Checker) -> Error {
	if !c.has_active_part {
		return .None
	}
	a := &c.active_part
	t := c.thresholds
	alloc := c.allocator

	seg_scored := make([dynamic]Alternative, 0, MAX_ALTS_PER_SEG, alloc)
	defer delete(seg_scored)

	for si in 0 ..< len(a.segs) {
		sg := &a.segs[si]
		clear(&seg_scored)
		for alt in a.alts {
			if alt.seg_idx == u32(si) && alt.scored {
				if _, aerr := append(&seg_scored, alt); aerr != nil {
					return .Out_Of_Memory
				}
			}
		}
		if len(seg_scored) == 0 {
			continue
		}
		slice.sort_by(seg_scored[:], proc(x, y: Alternative) -> bool {
			if x.gain != y.gain {
				return x.gain > y.gain
			}
			if x.local_dict_cost != y.local_dict_cost {
				return x.local_dict_cost < y.local_dict_cost
			}
			return x.surface < y.surface
		})

		best := seg_scored[0]
		margin := t.name_margin if sg.is_proper_noun else i64(0)
		eff_gain := best.gain - margin
		if eff_gain < t.suggest_gain {
			continue
		}

		f := Finding{
			part_idx        = a.part_idx,
			byte_start      = sg.sel_byte_start,
			byte_end        = sg.sel_byte_end,
			utf16_start     = sg.utf16_start,
			utf16_len       = sg.utf16_len,
			gain            = best.gain,
			dict_cost_delta = best.dict_cost_delta,
			eligible        = (eff_gain >= t.auto_gain) && (best.dict_cost_delta <= t.auto_dict_limit),
		}
		ok := false
		defer if !ok {
			free_finding(&f, alloc)
		}

		orig_s, oerr := strings.clone(sg.surface, alloc)
		if oerr != .None do return .Out_Of_Memory
		f.original = orig_s

		rd_s, rerr := strings.clone(sg.reading, alloc)
		if rerr != .None do return .Out_Of_Memory
		f.reading = rd_s

		prop_s, perr := strings.clone(best.surface, alloc)
		if perr != .None do return .Out_Of_Memory
		f.proposal = prop_s

		alts_out, aerr := make([]Finding_Alt, len(seg_scored), alloc)
		if aerr != .None do return .Out_Of_Memory
		f.alternatives = alts_out
		for k in 0 ..< len(seg_scored) {
			sa := seg_scored[k]
			as, aserr := strings.clone(sa.surface, alloc)
			if aserr != .None do return .Out_Of_Memory
			sa_eff := sa.gain - margin
			f.alternatives[k] = Finding_Alt{
				surface         = as,
				gain            = sa.gain,
				dict_cost_delta = sa.dict_cost_delta,
				eligible        = (sa_eff >= t.auto_gain) && (sa.dict_cost_delta <= t.auto_dict_limit),
			}
		}

		if _, ferr := append(&c.raw_findings, f); ferr != nil {
			return .Out_Of_Memory
		}
		ok = true
	}
	return .None
}

@(private = "file")
finish_active_part :: proc(c: ^Checker) {
	if !c.has_active_part {
		return
	}
	if herr := harvest_active_part_findings(c); herr != .None {
		c.last_error = herr
	}
	if c.scored_sink != nil {
		if serr := record_active_part_scored(c, c.scored_sink); serr != .None {
			c.last_error = serr
		}
	}
	// LT13: Count a part as checked ONLY when every batch of that part succeeded.
	if c.active_batches_failed == 0 {
		c.stats.parts_checked += 1
	} else if c.active_batches_done > 0 {
		c.stats.parts_partial += 1
	} else {
		c.stats.parts_failed += 1
	}
	sentence_analysis_destroy(&c.active_part)
	c.has_active_part = false
	c.active_capped_alt = 0
	c.active_batch_num = 0
	c.active_batch_cur = 0
	c.active_batches_done = 0
	c.active_batches_failed = 0
}

@(private = "file")
prepare_next_part :: proc(c: ^Checker) -> bool {
	for c.next_part_idx < len(c.parts) {
		pidx := c.next_part_idx
		c.next_part_idx += 1
		part := c.parts[pidx]

		a, aerr := analyse_sentence(
			c.dict,
			c.selected,
			part,
			u16(pidx),
			c.left_ctx,
			c.right_ctx,
			c.thresholds,
			c.allocator,
			&c.work,
			c.context_range,
		)
		if aerr != .None {
			c.last_error = aerr
			c.stats.parts_failed += 1
			c.stats.skipped_chars += u32(utf8.rune_count_in_string(c.selected[part.byte_start:part.byte_end]))
			continue
		}

		max_alts := MAX_BATCHES_PER_PART * MAX_ALTS_PER_BATCH
		total_alts := len(a.alts)
		capped := min(total_alts, max_alts)

		fits_ok, fits_err := sentence_fits_model(c, &a, capped)
		if fits_err != .None {
			c.last_error = fits_err
			c.stats.parts_failed += 1
			c.stats.skipped_chars += u32(a.sentence_runes)
			sentence_analysis_destroy(&a)
			continue
		}
		if !fits_ok {
			c.stats.parts_skipped_tokens += 1
			c.stats.skipped_chars += u32(a.sentence_runes)
			sentence_analysis_destroy(&a)
			continue
		}

		c.stats.skipped_chars += a.protected_runes
		if !a.has_convertible {
			c.stats.parts_no_recovery += 1
			c.stats.parts_checked += 1
			sentence_analysis_destroy(&a)
			continue
		}

		if total_alts == 0 {
			c.stats.parts_checked += 1
			sentence_analysis_destroy(&a)
			continue
		}

		if total_alts > max_alts {
			c.stats.alts_dropped_cap += u32(total_alts - max_alts)
		}

		c.active_part = a
		c.has_active_part = true
		c.active_capped_alt = capped
		c.active_batch_num = (capped + MAX_ALTS_PER_BATCH - 1) / MAX_ALTS_PER_BATCH
		c.active_batch_cur = 0
		c.active_batches_done = 0
		c.active_batches_failed = 0
		return true
	}
	return false
}

@(private = "file")
build_replaced_sentence :: proc(
	sentence: string,
	seg: Recovered_Segment,
	replacement: string,
	allocator: runtime.Allocator,
) -> (string, runtime.Allocator_Error) {
	prefix := sentence[:seg.byte_start]
	suffix := sentence[seg.byte_end:]
	total := len(prefix) + len(replacement) + len(suffix)
	buf, err := make([]u8, total, allocator)
	if err != .None {
		return "", err
	}
	pos := 0
	copy(buf[pos:], transmute([]u8)prefix)
	pos += len(prefix)
	copy(buf[pos:], transmute([]u8)replacement)
	pos += len(replacement)
	copy(buf[pos:], transmute([]u8)suffix)
	return string(buf), .None
}

// Build and return the next batch to score, lazily analysing one sentence at a time.
// Returns `(batch, true)` while work remains, or `(nil, false)` when finished or cut.
// Only one batch may be in flight at a time; call `apply_batch_result` before the next `next_batch`.
next_batch :: proc(c: ^Checker) -> (^Batch, bool) {
	if c == nil || c.done || c.stats.cut || c.stats.no_model {
		return nil, false
	}
	if c.in_flight {
		return &c.cur_batch, true
	}

	for {
		if !c.has_active_part {
			if !prepare_next_part(c) {
				c.done = true
				return nil, false
			}
		}
		if c.active_batch_cur >= c.active_batch_num {
			finish_active_part(c)
			continue
		}
		break
	}

	free_batch_strings(&c.cur_batch, c.allocator)
	a := &c.active_part
	b_in_part := c.active_batch_cur
	alt_start := b_in_part * MAX_ALTS_PER_BATCH
	alt_end := min(alt_start + MAX_ALTS_PER_BATCH, c.active_capped_alt)
	count := alt_end - alt_start

	orig_copy, oerr := strings.clone(a.sentence, c.allocator)
	if oerr != .None {
		c.last_error = .Out_Of_Memory
		c.done = true
		return nil, false
	}

	b := Batch{
		part_idx      = a.part_idx,
		batch_idx     = u16(c.stats.batches_built),
		in_part_idx   = u8(b_in_part),
		last_of_part  = (b_in_part + 1 == c.active_batch_num),
		left          = a.left_ctx,
		right         = a.right_ctx,
		reading       = a.reading,
		context_range = c.context_range,
		cand_count    = 1,
	}
	b.candidates[0] = orig_copy

	for k in 0 ..< count {
		alt_idx := alt_start + k
		alt := a.alts[alt_idx]
		sg := a.segs[alt.seg_idx]
		cand_str, cerr := build_replaced_sentence(a.sentence, sg, alt.surface, c.allocator)
		if cerr != .None {
			free_batch_strings(&b, c.allocator)
			c.last_error = .Out_Of_Memory
			c.done = true
			return nil, false
		}
		b.candidates[1 + k] = cand_str
		b.alt_indices[k] = u32(alt_idx)
		b.cand_count += 1
	}

	c.cur_batch = b
	c.in_flight = true
	c.stats.batches_built += 1
	return &c.cur_batch, true
}

// Construct a borrowed `model.Request` for `b` with the given deadline.
batch_request :: proc(b: ^Batch, deadline: time.Tick) -> model.Request {
	return model.Request{
		left          = b.left,
		right         = b.right,
		reading       = b.reading,
		candidates    = b.candidates[:b.cand_count],
		deadline      = deadline,
		context_range = b.context_range,
	}
}

// Deliver the adapter result for the currently in-flight batch.
// Failed, cancelled, deadline, or non-finite responses skip this batch and increment `batches_failed`.
apply_batch_result :: proc(
	c: ^Checker,
	status: model.Status,
	scores: []model.Score,
) -> (part_finished: bool, all_finished: bool) {
	if c == nil || !c.in_flight {
		return false, c == nil || c.done
	}

	b := &c.cur_batch
	cand_count := int(b.cand_count)
	ok := (status == .Done) && len(scores) >= cand_count && cand_count >= 2

	lp500: [model.MAX_CANDIDATES]i32
	if ok {
		for i in 0 ..< cand_count {
			q, qok := model.quantize(scores[i].log_prob)
			if !qok {
				ok = false
				break
			}
			lp500[i] = q
		}
	}

	if ok && c.has_active_part {
		a := &c.active_part
		t := c.thresholds
		orig_lp := lp500[0]
		n_alts := cand_count - 1
		for k in 0 ..< n_alts {
			alt_idx := int(b.alt_indices[k])
			if alt_idx < 0 || alt_idx >= len(a.alts) {
				continue
			}
			alt := &a.alts[alt_idx]
			sg := a.segs[alt.seg_idx]
			orig_mix := rank.mix(orig_lp, sg.local_dict_cost, t.lm_weight, t.dict_weight)
			alt_mix := rank.mix(lp500[1 + k], alt.local_dict_cost, t.lm_weight, t.dict_weight)
			alt.orig_lp500 = orig_lp
			alt.alt_lp500 = lp500[1 + k]
			alt.gain = rank.gain(alt_mix, orig_mix)
			alt.lp500_delta = lp500[1 + k] - orig_lp
			alt.scored = true
		}
		c.stats.batches_done += 1
		c.active_batches_done += 1
	} else {
		c.stats.batches_failed += 1
		c.active_batches_failed += 1
	}

	c.in_flight = false
	free_batch_strings(&c.cur_batch, c.allocator)
	c.active_batch_cur += 1

	if c.active_batch_cur >= c.active_batch_num {
		finish_active_part(c)
		part_finished = true
		if c.next_part_idx >= len(c.parts) {
			c.done = true
			all_finished = true
		}
	}
	return part_finished, all_finished
}

// Record that the open model rejected the active sentence as exceeding its token budget
// (e.g. worker.Result_Status.Too_Long). Counts the entire sentence as unchecked/skipped
// without recording any batch failure and advances to the next sentence (LM1).
apply_batch_over_budget :: proc(c: ^Checker) -> (part_finished: bool, all_finished: bool) {
	if c == nil || !c.in_flight {
		return false, c == nil || c.done
	}
	c.in_flight = false
	free_batch_strings(&c.cur_batch, c.allocator)
	if c.has_active_part {
		a := &c.active_part
		if u32(a.sentence_runes) > a.protected_runes {
			c.stats.skipped_chars += u32(a.sentence_runes) - a.protected_runes
		}
		c.stats.parts_skipped_tokens += 1
		sentence_analysis_destroy(&c.active_part)
		c.has_active_part = false
		c.active_capped_alt = 0
		c.active_batch_num = 0
		c.active_batch_cur = 0
		c.active_batches_done = 0
		c.active_batches_failed = 0
	}
	part_finished = true
	if c.next_part_idx >= len(c.parts) {
		c.done = true
		all_finished = true
	}
	return part_finished, all_finished
}

// Stop checking early (total deadline, model off/reload, Escape) and preserve partial results.
cut :: proc(c: ^Checker) {
	if c == nil || c.done {
		return
	}
	c.stats.cut = true
	if c.in_flight {
		c.in_flight = false
		free_batch_strings(&c.cur_batch, c.allocator)
	}
	if c.has_active_part {
		if herr := harvest_active_part_findings(c); herr != .None {
			c.last_error = herr
		}
		if c.scored_sink != nil {
			if serr := record_active_part_scored(c, c.scored_sink); serr != .None {
				c.last_error = serr
			}
		}
		if c.active_batches_done > 0 {
			c.stats.parts_partial += 1
		}
		sentence_analysis_destroy(&c.active_part)
		c.has_active_part = false
		c.active_capped_alt = 0
		c.active_batch_num = 0
		c.active_batch_cur = 0
		c.active_batches_done = 0
		c.active_batches_failed = 0
	}
	c.done = true
}

// Return at most `MAX_FINDINGS` (32) findings: highest gain first, then sorted in text order (design 10.2).
// Caller owns the returned slice and frees it via `free_findings`.
findings :: proc(c: ^Checker, allocator := context.allocator) -> ([]Finding, Error) {
	if c == nil || c.stats.no_model || len(c.raw_findings) == 0 {
		return nil, .None
	}
	return select_top_findings(c.raw_findings[:], allocator)
}

// Synchronous driver over `checker_init` / `next_batch` / `adapter.score` / `apply_batch_result` / `findings`.
// Uses `adapter.fits` for exact sentence token-budget preflight when provided.
// When `handle == nil || adapter.score == nil`, reports `.No_Model` and offers no findings.
run_sync :: proc(
	dict_view: dictfile.View,
	adapter: model.Adapter,
	handle: model.Handle,
	selected: string,
	left_ctx: string = "",
	right_ctx: string = "",
	thresholds: Thresholds = DEFAULT_THRESHOLDS,
	enforce_deadlines: bool = true,
	allocator := context.allocator,
	context_range: model.Context_Range = {},
) -> (Result, Error) {
	has_model := (handle != nil && adapter.score != nil)
	max_toks := DEFAULT_MAX_TOKENS
	if has_model && adapter.info != nil {
		info := adapter.info(handle)
		if info.max_tokens > 0 {
			max_toks = info.max_tokens
		}
	}

	chk: Checker
	ierr := checker_init(
		&chk,
		dict_view,
		selected,
		left_ctx,
		right_ctx,
		has_model,
		max_toks,
		thresholds,
		allocator,
		adapter.fits if has_model else nil,
		handle if has_model else nil,
		false,
		context_range,
	)
	defer checker_destroy(&chk)
	if ierr != .None {
		return Result{stats = chk.stats}, ierr
	}

	start_tick := time.tick_now()
	total_deadline := time.tick_add(start_tick, TOTAL_DEADLINE_MS * time.Millisecond)

	scores: [model.MAX_CANDIDATES]model.Score
	for {
		if enforce_deadlines && time.tick_diff(time.tick_now(), total_deadline) <= 0 {
			cut(&chk)
			break
		}
		batch, ok := next_batch(&chk)
		if !ok {
			break
		}
		deadline := time.Tick{}
		if enforce_deadlines {
			now := time.tick_now()
			b_dead := time.tick_add(now, BATCH_DEADLINE_MS * time.Millisecond)
			deadline = b_dead if time.tick_diff(b_dead, total_deadline) >= 0 else total_deadline
		}
		req := batch_request(batch, deadline)
		st := adapter.score(handle, req, nil, scores[:batch.cand_count])
		if enforce_deadlines && st == .Done && deadline._nsec != 0 && time.tick_diff(time.tick_now(), deadline) <= 0 {
			st = .Deadline
		}
		apply_batch_result(&chk, st, scores[:batch.cand_count])
	}

	found, ferr := findings(&chk, allocator)
	if ferr != .None {
		return Result{stats = chk.stats}, ferr
	}
	return Result{
		findings = found,
		stats    = chk.stats,
	}, chk.last_error
}

package correct

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"
import "konbu:core/rank"
import "konbu:dictfile"
import "konbu:model"

Scored_Alt :: struct {
	surface:         string,
	local_dict_cost: i32,
	dict_cost_delta: i32,
	orig_lp500:      i32,
	alt_lp500:       i32,
}

Scored_Seg :: struct {
	part_idx:        u16,
	byte_start:      u32,
	byte_end:        u32,
	utf16_start:     u32,
	utf16_len:       u32,
	original:        string,
	reading:         string,
	local_dict_cost: i32,
	is_proper_noun:  bool,
	alts:            []Scored_Alt,
}

// Scored_Check retains per-segment quantized log-probabilities from one preparation + scoring pass
// so callers (e.g. tune sweeps, LE14) can replay post-scoring thresholds without re-running the model.
Scored_Check :: struct {
	allocator: runtime.Allocator,
	stats:     Check_Stats,
	segs:      [dynamic]Scored_Seg,
}

free_scored_check :: proc(sc: ^Scored_Check) {
	if sc == nil {
		return
	}
	alloc := sc.allocator
	for &sg in sc.segs {
		if sg.original != "" do delete(sg.original, alloc)
		if sg.reading != "" do delete(sg.reading, alloc)
		for &a in sg.alts {
			if a.surface != "" do delete(a.surface, alloc)
		}
		if sg.alts != nil do delete(sg.alts, alloc)
	}
	delete(sc.segs)
	sc^ = Scored_Check{}
}

// Record raw quantized scores for every scored segment in `c.active_part` into `sink` (LE14).
@(private)
record_active_part_scored :: proc(c: ^Checker, sink: ^Scored_Check) -> Error {
	if !c.has_active_part || sink == nil {
		return .None
	}
	a := &c.active_part
	alloc := sink.allocator

	seg_alts := make([dynamic]Alternative, 0, MAX_ALTS_PER_SEG, alloc)
	defer delete(seg_alts)

	for si in 0 ..< len(a.segs) {
		sg := &a.segs[si]
		clear(&seg_alts)
		for alt in a.alts {
			if alt.seg_idx == u32(si) && alt.scored {
				if _, aerr := append(&seg_alts, alt); aerr != nil {
					return .Out_Of_Memory
				}
			}
		}
		if len(seg_alts) == 0 {
			continue
		}
		out_sg := Scored_Seg{
			part_idx        = a.part_idx,
			byte_start      = sg.sel_byte_start,
			byte_end        = sg.sel_byte_end,
			utf16_start     = sg.utf16_start,
			utf16_len       = sg.utf16_len,
			local_dict_cost = sg.local_dict_cost,
			is_proper_noun  = sg.is_proper_noun,
		}
		ok := false
		defer if !ok {
			if out_sg.original != "" do delete(out_sg.original, alloc)
			if out_sg.reading != "" do delete(out_sg.reading, alloc)
			for &sa in out_sg.alts {
				if sa.surface != "" do delete(sa.surface, alloc)
			}
			if out_sg.alts != nil do delete(out_sg.alts, alloc)
		}

		orig_s, oerr := strings.clone(sg.surface, alloc)
		if oerr != .None do return .Out_Of_Memory
		out_sg.original = orig_s

		rd_s, rerr := strings.clone(sg.reading, alloc)
		if rerr != .None do return .Out_Of_Memory
		out_sg.reading = rd_s

		alts_arr, aerr := make([]Scored_Alt, len(seg_alts), alloc)
		if aerr != .None do return .Out_Of_Memory
		out_sg.alts = alts_arr
		for k in 0 ..< len(seg_alts) {
			sa := seg_alts[k]
			as, aserr := strings.clone(sa.surface, alloc)
			if aserr != .None do return .Out_Of_Memory
			out_sg.alts[k] = Scored_Alt{
				surface         = as,
				local_dict_cost = sa.local_dict_cost,
				dict_cost_delta = sa.dict_cost_delta,
				orig_lp500      = sa.orig_lp500,
				alt_lp500       = sa.alt_lp500,
			}
		}
		if _, serr := append(&sink.segs, out_sg); serr != nil {
			return .Out_Of_Memory
		}
		ok = true
	}
	return .None
}

// Select up to `MAX_FINDINGS` (32) findings from `raw`: highest gain first, then sorted in text order.
@(private)
select_top_findings :: proc(raw: []Finding, allocator := context.allocator) -> ([]Finding, Error) {
	if len(raw) == 0 {
		return nil, .None
	}

	indices, ierr := make([]int, len(raw), allocator)
	if ierr != .None {
		return nil, .Out_Of_Memory
	}
	defer delete(indices, allocator)
	for i in 0 ..< len(indices) {
		indices[i] = i
	}

	// Sort indices by descending gain, then ascending text offset.
	for i in 1 ..< len(indices) {
		key := indices[i]
		j := i - 1
		for j >= 0 {
			a := raw[indices[j]]
			b := raw[key]
			better := (b.gain > a.gain) || (b.gain == a.gain && b.byte_start < a.byte_start)
			if !better {
				break
			}
			indices[j + 1] = indices[j]
			j -= 1
		}
		indices[j + 1] = key
	}

	take := min(len(indices), MAX_FINDINGS)
	top := indices[:take]

	// Sort the selected top-32 findings into ascending text order (non-overlapping).
	for i in 1 ..< len(top) {
		key := top[i]
		j := i - 1
		for j >= 0 && raw[top[j]].byte_start > raw[key].byte_start {
			top[j + 1] = top[j]
			j -= 1
		}
		top[j + 1] = key
	}

	out, oerr := make([]Finding, take, allocator)
	if oerr != .None {
		return nil, .Out_Of_Memory
	}
	published := false
	defer if !published {
		free_findings(out, allocator)
	}

	for i in 0 ..< take {
		src := raw[top[i]]
		dst := Finding{
			part_idx        = src.part_idx,
			byte_start      = src.byte_start,
			byte_end        = src.byte_end,
			utf16_start     = src.utf16_start,
			utf16_len       = src.utf16_len,
			gain            = src.gain,
			dict_cost_delta = src.dict_cost_delta,
			eligible        = src.eligible,
		}
		orig_c, e1 := strings.clone(src.original, allocator)
		if e1 != .None do return nil, .Out_Of_Memory
		dst.original = orig_c

		rd_c, e2 := strings.clone(src.reading, allocator)
		if e2 != .None {
			free_finding(&dst, allocator)
			return nil, .Out_Of_Memory
		}
		dst.reading = rd_c

		prop_c, e3 := strings.clone(src.proposal, allocator)
		if e3 != .None {
			free_finding(&dst, allocator)
			return nil, .Out_Of_Memory
		}
		dst.proposal = prop_c

		alts_c, e4 := make([]Finding_Alt, len(src.alternatives), allocator)
		if e4 != .None {
			free_finding(&dst, allocator)
			return nil, .Out_Of_Memory
		}
		dst.alternatives = alts_c
		for k in 0 ..< len(src.alternatives) {
			ac, e5 := strings.clone(src.alternatives[k].surface, allocator)
			if e5 != .None {
				free_finding(&dst, allocator)
				return nil, .Out_Of_Memory
			}
			dst.alternatives[k] = Finding_Alt{
				surface         = ac,
				gain            = src.alternatives[k].gain,
				dict_cost_delta = src.alternatives[k].dict_cost_delta,
				eligible        = src.alternatives[k].eligible,
			}
		}
		out[i] = dst
	}

	published = true
	return out, .None
}

// Replay raw quantized model scores in `sc` through post-scoring thresholds `t` (LE14).
// Produces the exact same findings as `run_sync` for any `t` sharing the preparation settings
// (`alt_cost_limit`, `check_pure_hiragana`).
rescore_findings :: proc(
	sc: ^Scored_Check,
	t: Thresholds,
	allocator := context.allocator,
) -> ([]Finding, Error) {
	if sc == nil || sc.stats.no_model || len(sc.segs) == 0 {
		return nil, .None
	}
	if !validate_thresholds(t) {
		return nil, .Bad_Thresholds
	}

	raw := make([dynamic]Finding, 0, len(sc.segs), allocator)
	defer {
		for &f in raw {
			free_finding(&f, allocator)
		}
		delete(raw)
	}

	Ranked_Alt :: struct {
		surface:         string,
		local_dict_cost: i32,
		dict_cost_delta: i32,
		gain:            i64,
	}
	ranked := make([dynamic]Ranked_Alt, 0, MAX_ALTS_PER_SEG, allocator)
	defer delete(ranked)

	for &sg in sc.segs {
		clear(&ranked)
		for a in sg.alts {
			orig_mix := rank.mix(a.orig_lp500, sg.local_dict_cost, t.lm_weight, t.dict_weight)
			alt_mix := rank.mix(a.alt_lp500, a.local_dict_cost, t.lm_weight, t.dict_weight)
			g := rank.gain(alt_mix, orig_mix)
			if _, aerr := append(&ranked, Ranked_Alt{
				surface         = a.surface,
				local_dict_cost = a.local_dict_cost,
				dict_cost_delta = a.dict_cost_delta,
				gain            = g,
			}); aerr != nil {
				return nil, .Out_Of_Memory
			}
		}
		if len(ranked) == 0 {
			continue
		}
		slice.sort_by(ranked[:], proc(x, y: Ranked_Alt) -> bool {
			if x.gain != y.gain {
				return x.gain > y.gain
			}
			if x.local_dict_cost != y.local_dict_cost {
				return x.local_dict_cost < y.local_dict_cost
			}
			return x.surface < y.surface
		})

		best := ranked[0]
		margin := t.name_margin if sg.is_proper_noun else i64(0)
		eff_gain := best.gain - margin
		if eff_gain < t.suggest_gain {
			continue
		}

		f := Finding{
			part_idx        = sg.part_idx,
			byte_start      = sg.byte_start,
			byte_end        = sg.byte_end,
			utf16_start     = sg.utf16_start,
			utf16_len       = sg.utf16_len,
			gain            = best.gain,
			dict_cost_delta = best.dict_cost_delta,
			eligible        = (eff_gain >= t.auto_gain) && (best.dict_cost_delta <= t.auto_dict_limit),
		}
		ok := false
		defer if !ok {
			free_finding(&f, allocator)
		}

		orig_s, e1 := strings.clone(sg.original, allocator)
		if e1 != .None do return nil, .Out_Of_Memory
		f.original = orig_s

		rd_s, e2 := strings.clone(sg.reading, allocator)
		if e2 != .None do return nil, .Out_Of_Memory
		f.reading = rd_s

		prop_s, e3 := strings.clone(best.surface, allocator)
		if e3 != .None do return nil, .Out_Of_Memory
		f.proposal = prop_s

		alts_out, e4 := make([]Finding_Alt, len(ranked), allocator)
		if e4 != .None do return nil, .Out_Of_Memory
		f.alternatives = alts_out
		for k in 0 ..< len(ranked) {
			ra := ranked[k]
			as, e5 := strings.clone(ra.surface, allocator)
			if e5 != .None do return nil, .Out_Of_Memory
			ra_eff := ra.gain - margin
			f.alternatives[k] = Finding_Alt{
				surface         = as,
				gain            = ra.gain,
				dict_cost_delta = ra.dict_cost_delta,
				eligible        = (ra_eff >= t.auto_gain) && (ra.dict_cost_delta <= t.auto_dict_limit),
			}
		}

		if _, ferr := append(&raw, f); ferr != nil {
			return nil, .Out_Of_Memory
		}
		ok = true
	}

	return select_top_findings(raw[:], allocator)
}

// Run preparation + scoring once and retain raw quantized log-probabilities in a `Scored_Check`
// so multiple post-scoring threshold sets can be replayed via `rescore_findings` (LE14).
run_sync_scored :: proc(
	dict_view: dictfile.View,
	adapter: model.Adapter,
	handle: model.Handle,
	selected: string,
	left_ctx: string = "",
	right_ctx: string = "",
	prep_thresholds: Thresholds = DEFAULT_THRESHOLDS,
	enforce_deadlines: bool = true,
	allocator := context.allocator,
	context_range: model.Context_Range = {},
) -> (Scored_Check, Error) {
	sc := Scored_Check{allocator = allocator}
	published := false
	defer if !published {
		free_scored_check(&sc)
	}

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
		prep_thresholds,
		allocator,
		adapter.fits if has_model else nil,
		handle if has_model else nil,
		false,
		context_range,
	)
	defer checker_destroy(&chk)
	if ierr != .None {
		sc.stats = chk.stats
		published = true
		return sc, ierr
	}
	chk.scored_sink = &sc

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
		apply_batch_result(&chk, st, scores[:batch.cand_count])
	}

	sc.stats = chk.stats
	published = true
	return sc, chk.last_error
}

@(private = "file")
append_incomplete_details :: proc(b: ^strings.Builder, stats: Check_Stats) {
	if stats.parts_partial > 0 {
		strings.write_string(b, ", ")
		write_int(b, int(stats.parts_partial))
		strings.write_string(b, " partial")
	}
	if stats.batches_failed > 0 {
		strings.write_string(b, ", ")
		write_int(b, int(stats.batches_failed))
		strings.write_string(b, " batch" if stats.batches_failed == 1 else " batches")
		strings.write_string(b, " failed")
	}
	if stats.parts_skipped_tokens > 0 {
		strings.write_string(b, ", ")
		write_int(b, int(stats.parts_skipped_tokens))
		strings.write_string(b, " part" if stats.parts_skipped_tokens == 1 else " parts")
		strings.write_string(b, " over token limit")
	}
}

// Human-readable status summary for CLI/UI reporting (design 10.2, 14, LT13).
status_message :: proc(stats: Check_Stats, finding_count: int, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	if stats.no_model {
		return strings.clone("No model available; check is not possible.", allocator)
	}
	b: strings.Builder
	if _, err := strings.builder_init(&b, allocator); err != nil {
		return "", err
	}
	defer strings.builder_destroy(&b)

	if stats.cut {
		strings.write_string(&b, "Check incomplete — stopped early (")
		write_int(&b, int(stats.parts_checked))
		strings.write_string(&b, " of ")
		write_int(&b, int(stats.parts_total))
		strings.write_string(&b, " parts checked")
		append_incomplete_details(&b, stats)
		strings.write_byte(&b, ')')
	} else if check_is_incomplete(stats) {
		strings.write_string(&b, "Check incomplete: ")
		if finding_count == 0 {
			strings.write_string(&b, "no findings from checked batches (")
		} else {
			write_int(&b, finding_count)
			strings.write_string(&b, " finding")
			if finding_count != 1 {
				strings.write_byte(&b, 's')
			}
			strings.write_string(&b, " (")
		}
		write_int(&b, int(stats.parts_checked))
		strings.write_string(&b, " of ")
		write_int(&b, int(stats.parts_total))
		strings.write_string(&b, " parts checked")
		append_incomplete_details(&b, stats)
		strings.write_byte(&b, ')')
	} else if finding_count == 0 {
		strings.write_string(&b, "No findings (")
		write_int(&b, int(stats.skipped_chars))
		strings.write_string(&b, " skipped characters)")
	} else {
		write_int(&b, finding_count)
		strings.write_string(&b, " finding")
		if finding_count != 1 {
			strings.write_byte(&b, 's')
		}
		strings.write_string(&b, " (")
		write_int(&b, int(stats.parts_checked))
		strings.write_string(&b, " of ")
		write_int(&b, int(stats.parts_total))
		strings.write_string(&b, " parts checked)")
	}
	return strings.clone(strings.to_string(b), allocator)
}

@(private = "file")
write_int :: proc(b: ^strings.Builder, v: int) {
	if v == 0 {
		strings.write_byte(b, '0')
		return
	}
	n := v
	if n < 0 {
		strings.write_byte(b, '-')
		n = -n
	}
	buf: [24]u8
	i := 0
	for n > 0 && i < len(buf) {
		buf[i] = u8('0' + (n % 10))
		n /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		strings.write_byte(b, buf[j])
	}
}

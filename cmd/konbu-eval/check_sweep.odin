package konbu_eval

import "core:fmt"
import "konbu:correct"
import "konbu:dictfile"
import "konbu:model"

Sweep_Point :: struct {
	dict_w:      i32,
	pure_hira:   bool,
	suggest:     i64,
	auto_g:      i64,
	auto_dict:   i32,
	name_margin: i64,
}

DEFAULT_SWEEP_POINTS := [16]Sweep_Point{
	{7, true, 10000, 25000, 1000, 0},
	{7, false, 10000, 25000, 1000, 0},
	{7, false, 15000, 25000, 1000, 0},
	{7, false, 17500, 30000, 1000, 15000},
	{3, false, 10000, 25000, 1000, 15000},
	{3, false, 12500, 25000, 1000, 15000},
	{3, false, 15000, 25000, 1000, 15000},
	{3, false, 15000, 30000, 1000, 15000},
	{2, false, 10000, 25000, 1000, 15000},
	{2, false, 12500, 25000, 1000, 15000},
	{2, false, 15000, 25000, 1000, 15000},
	{0, false, 10000, 25000, 1000, 15000},
	{0, false, 12500, 25000, 1000, 15000},
	{0, false, 15000, 25000, 1000, 15000},
	{0, false, 15000, 30000, 1000, 15000},
	{0, false, 17500, 30000, 1000, 15000},
}

Sweep_Cell :: struct {
	point:         Sweep_Point,
	correct_stats: Correct_Eval_Stats,
	planted_stats: Planted_Eval_Stats,
	complete:      bool,
}

@(private = "file")
Prep_Key :: struct {
	alt_cost_limit:      i32,
	check_pure_hiragana: bool,
}

@(private = "file")
Cached_Correct_Row :: struct {
	row_idx: int,
	err:     correct.Error,
	scored:  correct.Scored_Check,
}

@(private = "file")
Cached_Planted_Row :: struct {
	row_idx: int,
	err:     correct.Error,
	scored:  correct.Scored_Check,
}

@(private = "file")
thresholds_of_point :: proc(pt: Sweep_Point) -> correct.Thresholds {
	t := correct.default_thresholds()
	t.dict_weight = pt.dict_w
	t.check_pure_hiragana = pt.pure_hira
	t.suggest_gain = pt.suggest
	t.auto_gain = pt.auto_g
	t.auto_dict_limit = pt.auto_dict
	t.name_margin = pt.name_margin
	return t
}

@(private)
tally_correct_findings :: proc(
	st: ^Correct_Eval_Stats,
	row: Correct_Row,
	stats: correct.Check_Stats,
	flist: []correct.Finding,
	thr: correct.Thresholds,
	verbose: bool,
) {
	st.rows += 1
	st.chars += row.chars
	st.parts_total += u32(stats.parts_total)
	st.parts_checked += u32(stats.parts_checked)
	st.parts_partial += u32(stats.parts_partial)
	st.parts_failed += u32(stats.parts_failed)
	st.parts_skipped_tokens += u32(stats.parts_skipped_tokens)
	st.batches_built += stats.batches_built
	st.batches_done += stats.batches_done
	st.batches_failed += stats.batches_failed
	st.alts_dropped_cap += stats.alts_dropped_cap
	if stats.cut {
		st.rows_cut += 1
	}
	if correct.check_is_incomplete(stats) {
		st.rows_incomplete += 1
	}

	fa := len(flist)
	ac := 0
	for f in flist {
		if f.eligible {
			ac += 1
		}
		if verbose {
			fmt.printf(
				"  [FA %s %s] %s -> %s (reading=%s gain=%.2f nats dict=%+d auto=%v) in %s\n",
				"test" if row.is_test else "tune",
				row.id,
				f.original,
				f.proposal,
				f.reading,
				correct.gain_nats(f.gain, thr.lm_weight),
				f.dict_cost_delta,
				f.eligible,
				row.text,
			)
		}
	}

	st.false_alarms += fa
	st.auto_corrections += ac
	if row.is_test {
		st.test_rows += 1
		st.test_chars += row.chars
		st.test_false_alarms += fa
		st.test_auto_corrections += ac
	} else {
		st.tune_rows += 1
		st.tune_chars += row.chars
		st.tune_false_alarms += fa
		st.tune_auto_corrections += ac
	}
}

@(private)
tally_planted_findings :: proc(
	st: ^Planted_Eval_Stats,
	row: Planted_Row,
	stats: correct.Check_Stats,
	flist: []correct.Finding,
	verbose: bool,
) {
	st.rows += 1
	st.parts_total += u32(stats.parts_total)
	st.parts_checked += u32(stats.parts_checked)
	st.parts_partial += u32(stats.parts_partial)
	st.parts_failed += u32(stats.parts_failed)
	st.parts_skipped_tokens += u32(stats.parts_skipped_tokens)
	st.batches_built += stats.batches_built
	st.batches_done += stats.batches_done
	st.batches_failed += stats.batches_failed
	st.alts_dropped_cap += stats.alts_dropped_cap
	if stats.cut {
		st.rows_cut += 1
	}
	if correct.check_is_incomplete(stats) {
		st.rows_incomplete += 1
	}

	row_hits := 0
	for pe in row.errors {
		st.errors += 1
		if row.is_test {
			st.test_errors += 1
		} else {
			st.tune_errors += 1
		}

		hit_prop := false
		hit_auto := false
		hit_alt := false
		for f in flist {
			if replacement_matches_planted(row.text, f.byte_start, f.byte_end, f.proposal, pe) {
				hit_prop = true
				if f.eligible {
					hit_auto = true
				}
			}
			for alt in f.alternatives {
				if replacement_matches_planted(row.text, f.byte_start, f.byte_end, alt.surface, pe) {
					hit_alt = true
				}
			}
		}
		if hit_prop {
			row_hits += 1
			st.suggested_hits += 1
			if row.is_test {
				st.test_suggested += 1
			} else {
				st.tune_suggested += 1
			}
		} else if verbose {
			fmt.printf(
				"  [MISS %s %s] %s -> %s in %s\n",
				"test" if row.is_test else "tune",
				row.id,
				pe.original,
				pe.expected,
				row.text,
			)
		}
		if hit_auto {
			st.auto_hits += 1
			if row.is_test {
				st.test_auto += 1
			} else {
				st.tune_auto += 1
			}
		}
		if hit_alt {
			st.alt_hits += 1
		}
	}

	for f in flist {
		overlaps_any := false
		for pe in row.errors {
			if f.byte_start < pe.byte_end && pe.byte_start < f.byte_end {
				overlaps_any = true
				break
			}
		}
		if !overlaps_any {
			st.extra_false_alarms += 1
		}
	}

	if row.is_test {
		st.test_rows += 1
	} else {
		st.tune_rows += 1
	}
	if len(row.errors) >= 2 {
		st.multi_rows += 1
		if row_hits > 0 {
			st.multi_rows_any_hit += 1
		}
		if row_hits == len(row.errors) {
			st.multi_rows_all_hit += 1
		}
	}
}

// Grouped tune-half sweep (LE14): groups sweep points by candidate-generation / model-input
// settings (`alt_cost_limit`, `check_pure_hiragana`), prepares and scores each tune row once
// per group, and replays raw quantized scores through each point's post-scoring thresholds.
// Never evaluates test rows, and invalidates all dependent points if any row in their group
// has incomplete scoring.
@(private)
run_sweep_eval :: proc(
	v: dictfile.View,
	adp: model.Adapter,
	handle: model.Handle,
	c_rows: []Correct_Row,
	p_rows: []Planted_Row,
	points: []Sweep_Point,
	allocator := context.allocator,
) -> (cells: []Sweep_Cell, row_preps: int, all_complete: bool) {
	out_cells, cerr := make([]Sweep_Cell, len(points), allocator)
	if cerr != .None {
		return nil, 0, false
	}
	cells = out_cells
	all_complete = true

	// Discover distinct Prep_Keys in deterministic order of first appearance.
	keys := make([dynamic]Prep_Key, 0, 4, allocator)
	defer delete(keys)
	pt_group, gerr := make([]int, len(points), allocator)
	if gerr != .None {
		delete(out_cells, allocator)
		return nil, 0, false
	}
	defer delete(pt_group, allocator)

	for pt, idx in points {
		t := thresholds_of_point(pt)
		k := Prep_Key{
			alt_cost_limit      = t.alt_cost_limit,
			check_pure_hiragana = t.check_pure_hiragana,
		}
		found := -1
		for existing, gi in keys {
			if existing == k {
				found = gi
				break
			}
		}
		if found < 0 {
			found = len(keys)
			append(&keys, k)
		}
		pt_group[idx] = found
	}

	c_expected := init_expected_correct_stats(c_rows)
	p_expected := init_expected_planted_stats(p_rows)

	for key, gi in keys {
		prep_thr := correct.default_thresholds()
		prep_thr.alt_cost_limit = key.alt_cost_limit
		prep_thr.check_pure_hiragana = key.check_pure_hiragana

		cached_c := make([dynamic]Cached_Correct_Row, 0, c_expected.expected_tune_rows, allocator)
		defer {
			for &item in cached_c {
				correct.free_scored_check(&item.scored)
			}
			delete(cached_c)
		}
		for row, ri in c_rows {
			if row.is_test {
				continue
			}
			sc, err := correct.run_sync_scored(v, adp, handle, row.text, "", "", prep_thr, false, allocator)
			row_preps += 1
			append(&cached_c, Cached_Correct_Row{row_idx = ri, err = err, scored = sc})
		}

		cached_p := make([dynamic]Cached_Planted_Row, 0, p_expected.expected_tune_rows, allocator)
		defer {
			for &item in cached_p {
				correct.free_scored_check(&item.scored)
			}
			delete(cached_p)
		}
		for row, ri in p_rows {
			if row.is_test {
				continue
			}
			sc, err := correct.run_sync_scored(v, adp, handle, row.text, "", "", prep_thr, false, allocator)
			row_preps += 1
			append(&cached_p, Cached_Planted_Row{row_idx = ri, err = err, scored = sc})
		}

		// Replay cached quantized scores across every sweep point in this group.
		for pt, idx in points {
			if pt_group[idx] != gi {
				continue
			}
			t := thresholds_of_point(pt)
			cs := c_expected
			for &item in cached_c {
				if item.err != .None {
					cs.row_errors += 1
					continue
				}
				flist, rerr := correct.rescore_findings(&item.scored, t, allocator)
				defer correct.free_findings(flist, allocator)
				if rerr != .None {
					cs.row_errors += 1
					continue
				}
				tally_correct_findings(&cs, c_rows[item.row_idx], item.scored.stats, flist, t, false)
			}

			ps := p_expected
			for &item in cached_p {
				if item.err != .None {
					ps.row_errors += 1
					continue
				}
				flist, rerr := correct.rescore_findings(&item.scored, t, allocator)
				defer correct.free_findings(flist, allocator)
				if rerr != .None {
					ps.row_errors += 1
					continue
				}
				tally_planted_findings(&ps, p_rows[item.row_idx], item.scored.stats, flist, false)
			}

			comp := correct_set_complete(cs, true) && planted_set_complete(ps, true)
			if !comp {
				all_complete = false
			}
			cells[idx] = Sweep_Cell{
				point         = pt,
				correct_stats = cs,
				planted_stats = ps,
				complete      = comp,
			}
		}
	}

	return cells, row_preps, all_complete
}

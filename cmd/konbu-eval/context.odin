package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/kana"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

Context_Row :: struct {
	pair_id:  string,
	is_right: bool,
	is_test:  bool,
	left:     string,
	reading:  string,
	right:    string,
	expected: string,
}

Mozc_Model_Stats :: struct {
	total:                   int,
	dict_top1_hits:          int,
	dict_top16_hits:         int,
	model_top1_hits:         int,
	tune_total:              int,
	tune_dict_hits:          int,
	tune_model_hits:         int,
	test_total:              int,
	test_dict_hits:          int,
	test_model_hits:         int,
	broken_dict_correct:     int,
	fixed_dict_wrong:        int,
	round1_requests:         int,
	round1_done:             int,
	round1_deadline:         int,
	round1_failed:           int,
	round2_wanted:           int,
	round2_ran:              int,
	round2_done:             int,
	round2_changed:          int,
	round2_dropped_time:     int,
	round2_deadline:         int,
	round2_failed:           int,
	round2_no_cands:         int,
	round2_path_ok_failures: int,
	beam_ran:                int,
	beam_verified:           int,
	beam_changed:            int,
	reading_mismatches:      int,
	protected_changed:       int,
	path_ok_failures:        int,
	feasible_failures:       int,
	optimal_cert_failures:   int,
}

Context_Model_Stats :: struct {
	total:                   int,
	pairs:                   int,
	left_total:              int,
	right_total:             int,
	dict_top1_hits:          int,
	dict_top16_hits:         int,
	model_top1_hits:         int,
	tune_total:              int,
	tune_dict_hits:          int,
	tune_model_hits:         int,
	tune_right_total:        int,
	tune_right_dict:         int,
	tune_right_model:        int,
	test_total:              int,
	test_dict_hits:          int,
	test_model_hits:         int,
	test_left_total:         int,
	test_left_dict:          int,
	test_left_model:         int,
	test_right_total:        int,
	test_right_dict:         int,
	test_right_model:        int,
	broken_dict_correct:     int,
	fixed_dict_wrong:        int,
	round1_requests:         int,
	round1_done:             int,
	round1_deadline:         int,
	round1_failed:           int,
	round2_wanted:           int,
	round2_ran:              int,
	round2_done:             int,
	round2_changed:          int,
	round2_dropped_time:     int,
	round2_deadline:         int,
	round2_failed:           int,
	round2_no_cands:         int,
	round2_path_ok_failures: int,
	beam_ran:                int,
	beam_verified:           int,
	beam_changed:            int,
	reading_mismatches:      int,
	protected_changed:       int,
	path_ok_failures:        int,
	feasible_failures:       int,
	optimal_cert_failures:   int,
}

// Per-request and whole-ranking timing/outcome collector (LE11).
// Separates individual dispatched `adapter.score` requests from whole two-round ranking operations
// and keeps pre-dispatch budget exhaustion distinct from dispatched deadlines and failures.
Model_Timing_Collector :: struct {
	records:             [dynamic]engine.Model_Request_Record,
	request_ns:          [dynamic]i64,
	round1_ns:           [dynamic]i64,
	round2_ns:           [dynamic]i64,
	ranking_op_ns:       [dynamic]i64,
	round1_done:         int,
	round1_deadline:     int,
	round1_failed:       int,
	round1_cancelled:    int,
	round2_done:         int,
	round2_deadline:     int,
	round2_failed:       int,
	round2_cancelled:    int,
	round2_dropped_time: int,
}

@(private)
model_timing_collector_init :: proc(c: ^Model_Timing_Collector, cap_hint: int = 512) {
	c^ = Model_Timing_Collector{
		records       = make([dynamic]engine.Model_Request_Record, 0, cap_hint),
		request_ns    = make([dynamic]i64, 0, cap_hint),
		round1_ns     = make([dynamic]i64, 0, cap_hint),
		round2_ns     = make([dynamic]i64, 0, cap_hint / 4 + 16),
		ranking_op_ns = make([dynamic]i64, 0, cap_hint),
	}
}

@(private)
model_timing_collector_destroy :: proc(c: ^Model_Timing_Collector) {
	delete(c.records)
	delete(c.request_ns)
	delete(c.round1_ns)
	delete(c.round2_ns)
	delete(c.ranking_op_ns)
	c^ = Model_Timing_Collector{}
}

@(private)
record_two_round_timing :: proc(c: ^Model_Timing_Collector, tr: engine.Two_Round_Result) {
	if c == nil {
		return
	}
	for ri in 0 ..< int(tr.request_count) {
		rec := tr.requests[ri]
		_, _ = append(&c.records, rec)
		_, _ = append(&c.request_ns, rec.duration_ns)
		if rec.round == 1 {
			_, _ = append(&c.round1_ns, rec.duration_ns)
			switch rec.status {
			case .Done:             c.round1_done += 1
			case .Deadline:         c.round1_deadline += 1
			case .Cancelled:        c.round1_cancelled += 1
			case .Failed, .Invalid: c.round1_failed += 1
			}
		} else if rec.round == 2 {
			_, _ = append(&c.round2_ns, rec.duration_ns)
			switch rec.status {
			case .Done:             c.round2_done += 1
			case .Deadline:         c.round2_deadline += 1
			case .Cancelled:        c.round2_cancelled += 1
			case .Failed, .Invalid: c.round2_failed += 1
			}
		}
	}
	if tr.round2_dropped_time {
		c.round2_dropped_time += 1
	}
	if tr.request_count > 0 {
		_, _ = append(&c.ranking_op_ns, tr.total_latency_ns)
	}
}

Live_Classic_Stats :: struct {
	total:                    int,
	scored_both:              int,
	matched:                  int,
	mismatches:               int,
	incomplete:               int,
	key_failures:             int,
	space_failures:           int,
	live_requests:            int,
	live_scored_ok:           int,
	live_scoring_failures:    int,
	classic_requests:         int,
	classic_scored_ok:        int,
	classic_scoring_failures: int,
	final_gen_unscored:       int,
	path_ok_failures:         int,
}

@(private)
live_classic_gate_passed :: proc(st: Live_Classic_Stats) -> bool {
	return st.total > 0 &&
		st.scored_both == st.total &&
		st.matched == st.total &&
		st.mismatches == 0 &&
		st.incomplete == 0 &&
		st.key_failures == 0 &&
		st.space_failures == 0 &&
		st.live_scoring_failures == 0 &&
		st.classic_scoring_failures == 0 &&
		st.final_gen_unscored == 0 &&
		st.path_ok_failures == 0
}

Model_Typing_Stability_Stats :: struct {
	sentences:                int,
	total_keys:               int,
	model_requests:           int,
	model_revisions:          int,
	model_dict_flickers:      int,
	model_bounces:            int,
	model_unsettled_revisits: int,
	settled_changes:          int,
	non_final_chars_shown:    i64,
	non_final_chars_changed:  i64,
	boundary_only_changes:    i64,
	non_final_changed_pct:    f64,
	reading_mismatches:       int,
	path_ok_failures:         int,
}

@(private)
load_and_validate_context_tsv :: proc(
	path: string,
	canonical: bool = true,
	diag: ^Tsv_Load_Diagnostic = nil,
) -> ([dynamic]Context_Row, []u8, bool) {
	set_tsv_diag(diag, .None, path, 0)
	rows := make([dynamic]Context_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
		set_tsv_diag(diag, .Read_Failed, path, 0)
		delete(rows)
		return nil, nil, false
	}

	Pair_Check :: struct {
		count:    int,
		is_right: bool,
		left:     string,
		reading:  string,
		right:    string,
		expected: string,
	}
	pairs := make(map[string]Pair_Check)
	defer delete(pairs)

	text := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&text) {
		lineno += 1
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			continue
		}
		cols: [6]string
		col_idx := 0
		rest := line
		for col_idx < 5 {
			tab := strings.index_byte(rest, '\t')
			if tab < 0 {
				fmt.eprintf("%s:%d: expected 6 tab-separated columns\n", path, lineno)
				set_tsv_diag(diag, .Malformed_Row, path, lineno)
				delete(rows)
				delete(data)
				return nil, nil, false
			}
			cols[col_idx] = rest[:tab]
			rest = rest[tab + 1:]
			col_idx += 1
		}
		if strings.index_byte(rest, '\t') >= 0 {
			fmt.eprintf("%s:%d: too many columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		cols[5] = rest

		pair_id := cols[0]
		side := cols[1]
		left := cols[2]
		reading := cols[3]
		right := cols[4]
		expected := cols[5]

		if len(pair_id) == 0 || (side != "left" && side != "right") || utf8.rune_count_in_string(reading) < 2 || len(expected) == 0 {
			fmt.eprintf("%s:%d: invalid row fields\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		is_right := side == "right"
		// Deterministic pair-level tune/test split via core/dict.key_hash (design 16).
		h := dict.key_hash(transmute([]u8)pair_id)
		is_test := (h & 1) != 0

		if pc, exists := pairs[pair_id]; exists {
			if pc.count != 1 || pc.is_right != is_right || pc.reading != reading || pc.expected == expected {
				fmt.eprintf("%s:%d: pair %s failed pairing invariant\n", path, lineno, pair_id)
				set_tsv_diag(diag, .Malformed_Row, path, lineno)
				delete(rows)
				delete(data)
				return nil, nil, false
			}
			if is_right {
				if pc.left != left || pc.right == right || len(pc.right) == 0 || len(right) == 0 {
					fmt.eprintf("%s:%d: right-context pair %s must have identical left and distinct non-empty right\n", path, lineno, pair_id)
					set_tsv_diag(diag, .Malformed_Row, path, lineno)
					delete(rows)
					delete(data)
					return nil, nil, false
				}
			} else {
				if pc.right != right || pc.left == left || len(pc.left) == 0 || len(left) == 0 {
					fmt.eprintf("%s:%d: left-context pair %s must have identical right and distinct non-empty left\n", path, lineno, pair_id)
					set_tsv_diag(diag, .Malformed_Row, path, lineno)
					delete(rows)
					delete(data)
					return nil, nil, false
				}
			}
			pc.count += 1
			pairs[pair_id] = pc
		} else {
			pairs[pair_id] = Pair_Check{
				count    = 1,
				is_right = is_right,
				left     = left,
				reading  = reading,
				right    = right,
				expected = expected,
			}
		}

		_, _ = append(&rows, Context_Row{
			pair_id  = pair_id,
			is_right = is_right,
			is_test  = is_test,
			left     = left,
			reading  = reading,
			right    = right,
			expected = expected,
		})
	}

	if len(rows) == 0 {
		fmt.eprintf("%s:%d: empty evaluation dataset (0 rows)\n", path, lineno)
		set_tsv_diag(diag, .Empty_Set, path, lineno, CANONICAL_CONTEXT_ROWS if canonical else 0, 0)
		delete(rows)
		delete(data)
		return nil, nil, false
	}

	right_cases := 0
	tune_pairs := 0
	test_pairs := 0
	for pid, pc in pairs {
		if pc.count != 2 {
			fmt.eprintf("%s:%d: pair %s has %d rows (must be 2)\n", path, lineno, pid, pc.count)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		if pc.is_right {
			right_cases += 2
		}
		if (dict.key_hash(transmute([]u8)pid) & 1) != 0 {
			test_pairs += 1
		} else {
			tune_pairs += 1
		}
	}

	if canonical {
		if len(rows) != CANONICAL_CONTEXT_ROWS {
			fmt.eprintf("%s:%d: expected %d rows, got %d\n", path, lineno, CANONICAL_CONTEXT_ROWS, len(rows))
			set_tsv_diag(diag, .Row_Count_Mismatch, path, lineno, CANONICAL_CONTEXT_ROWS, len(rows))
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		if len(rows) < 200 || right_cases < 40 || tune_pairs == 0 || test_pairs == 0 {
			fmt.eprintf(
				"%s:%d: validation failed: cases=%d (need >=200), right_cases=%d (need >=40), tune_pairs=%d, test_pairs=%d\n",
				path, lineno, len(rows), right_cases, tune_pairs, test_pairs,
			)
			set_tsv_diag(diag, .Row_Count_Mismatch, path, lineno, CANONICAL_CONTEXT_ROWS, len(rows))
			delete(rows)
			delete(data)
			return nil, nil, false
		}
	}

	return rows, data, true
}

@(private)
format_context_range_label :: proc(cr: model.Context_Range, buf: []u8) -> string {
	r := model.resolve_context_range(cr)
	if r.kind == .Line {
		return "line"
	}
	return fmt.bprintf(buf, "%d", r.chars)
}

@(private)
evaluate_mozc_with_model :: proc(
	rows: []Eval_Row,
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Rank_Params,
	deadline_ms: u16,
	only_tune: bool,
	timing: ^Model_Timing_Collector,
	live: bool = false,
	context_range: model.Context_Range = {},
) -> Mozc_Model_Stats {
	st := Mozc_Model_Stats{}
	for row in rows {
		if only_tune && row.is_test {
			continue
		}
		st.total += 1
		if row.is_test {
			st.test_total += 1
		} else {
			st.tune_total += 1
		}

		engine.reset(eng)
		res, cerr := engine.convert(eng, row.reading, nil, 0, engine.MAX_CANDIDATES, true)
		if cerr != .None {
			st.path_ok_failures += 1
			st.feasible_failures += 1
			st.optimal_cert_failures += 1
			continue
		}
		defer engine.free_convert_result(&res)

		st.path_ok_failures += int(res.path_ok_failures)
		if !res.feasible_ok {
			st.feasible_failures += 1
		}
		if !res.optimal_certified || engine.verify_top1_certificate(eng, res) != .Certified {
			st.optimal_cert_failures += 1
		}
		if len(res.candidates) == 0 {
			st.reading_mismatches += 1
			continue
		}

		dict_surface := res.candidates[0].surface
		dict_hit := engine.eval_surfaces_width_equal(dict_surface, row.expected)
		if dict_hit {
			st.dict_top1_hits += 1
			if row.is_test {
				st.test_dict_hits += 1
			} else {
				st.tune_dict_hits += 1
			}
		}
		for c in res.candidates {
			if engine.eval_surfaces_width_equal(c.surface, row.expected) {
				st.dict_top16_hits += 1
				break
			}
		}

		tr, rerr := engine.rank_two_round(eng, adp, handle, "", "", row.reading, res.candidates, nil, params, deadline_ms, context.allocator, live, context_range)
		if rerr != .None {
			st.round1_failed += 1
			continue
		}
		defer engine.free_two_round_result(&tr)

		record_two_round_timing(timing, tr)
		st.round2_path_ok_failures += int(tr.round2_path_ok_failures)
		st.path_ok_failures += int(tr.round2_path_ok_failures)
		for ri in 0 ..< int(tr.request_count) {
			rec := tr.requests[ri]
			if rec.round == 1 {
				st.round1_requests += 1
				switch rec.status {
				case .Done:                         st.round1_done += 1
				case .Deadline:                     st.round1_deadline += 1
				case .Cancelled, .Failed, .Invalid: st.round1_failed += 1
				}
			} else if rec.round == 2 {
				switch rec.status {
				case .Done:                         st.round2_done += 1
				case .Deadline:                     st.round2_deadline += 1
				case .Cancelled, .Failed, .Invalid: st.round2_failed += 1
				}
			}
		}
		if tr.round2_wanted do st.round2_wanted += 1
		if tr.round2_ran do st.round2_ran += 1
		if tr.round2_changed do st.round2_changed += 1
		if tr.round2_dropped_time do st.round2_dropped_time += 1
		if tr.round2_no_cands do st.round2_no_cands += 1
		if tr.beam_ran do st.beam_ran += 1
		st.beam_verified += int(tr.beam_verified)
		if tr.beam_changed do st.beam_changed += 1

		chosen := res.candidates[0]
		if tr.has_chosen {
			chosen = tr.chosen
		}
		if !engine.segments_match_reading(row.reading, chosen.segs) {
			st.reading_mismatches += 1
		}
		if !engine.verify_protected_spans(row.reading, chosen.surface) {
			st.protected_changed += 1
		}

		model_hit := engine.eval_surfaces_width_equal(chosen.surface, row.expected)
		if model_hit {
			st.model_top1_hits += 1
			if row.is_test {
				st.test_model_hits += 1
			} else {
				st.tune_model_hits += 1
			}
		}
		if dict_hit && !model_hit {
			st.broken_dict_correct += 1
		} else if !dict_hit && model_hit {
			st.fixed_dict_wrong += 1
		}
	}
	return st
}

@(private)
evaluate_context_with_model :: proc(
	rows: []Context_Row,
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Rank_Params,
	deadline_ms: u16,
	only_tune: bool,
	timing: ^Model_Timing_Collector,
	live: bool = false,
	context_range: model.Context_Range = {},
) -> Context_Model_Stats {
	st := Context_Model_Stats{}
	for row in rows {
		if only_tune && row.is_test {
			continue
		}
		st.total += 1
		if row.is_right {
			st.right_total += 1
		} else {
			st.left_total += 1
		}
		if row.is_test {
			st.test_total += 1
			if row.is_right {
				st.test_right_total += 1
			} else {
				st.test_left_total += 1
			}
		} else {
			st.tune_total += 1
			if row.is_right {
				st.tune_right_total += 1
			}
		}

		engine.reset(eng)
		res, cerr := engine.convert(eng, row.reading, nil, 0, engine.MAX_CANDIDATES, true)
		if cerr != .None {
			st.path_ok_failures += 1
			st.feasible_failures += 1
			st.optimal_cert_failures += 1
			continue
		}
		defer engine.free_convert_result(&res)

		st.path_ok_failures += int(res.path_ok_failures)
		if !res.feasible_ok {
			st.feasible_failures += 1
		}
		if !res.optimal_certified || engine.verify_top1_certificate(eng, res) != .Certified {
			st.optimal_cert_failures += 1
		}
		if len(res.candidates) == 0 {
			st.reading_mismatches += 1
			continue
		}

		dict_hit := engine.eval_surfaces_width_equal(res.candidates[0].surface, row.expected)
		if dict_hit {
			st.dict_top1_hits += 1
			if row.is_test {
				st.test_dict_hits += 1
				if row.is_right {
					st.test_right_dict += 1
				} else {
					st.test_left_dict += 1
				}
			} else {
				st.tune_dict_hits += 1
				if row.is_right {
					st.tune_right_dict += 1
				}
			}
		}
		for c in res.candidates {
			if engine.eval_surfaces_width_equal(c.surface, row.expected) {
				st.dict_top16_hits += 1
				break
			}
		}

		tr, rerr := engine.rank_two_round(eng, adp, handle, row.left, row.right, row.reading, res.candidates, nil, params, deadline_ms, context.allocator, live, context_range)
		if rerr != .None {
			st.round1_failed += 1
			continue
		}
		defer engine.free_two_round_result(&tr)

		record_two_round_timing(timing, tr)
		st.round2_path_ok_failures += int(tr.round2_path_ok_failures)
		st.path_ok_failures += int(tr.round2_path_ok_failures)
		for ri in 0 ..< int(tr.request_count) {
			rec := tr.requests[ri]
			if rec.round == 1 {
				st.round1_requests += 1
				switch rec.status {
				case .Done:                         st.round1_done += 1
				case .Deadline:                     st.round1_deadline += 1
				case .Cancelled, .Failed, .Invalid: st.round1_failed += 1
				}
			} else if rec.round == 2 {
				switch rec.status {
				case .Done:                         st.round2_done += 1
				case .Deadline:                     st.round2_deadline += 1
				case .Cancelled, .Failed, .Invalid: st.round2_failed += 1
				}
			}
		}
		if tr.round2_wanted do st.round2_wanted += 1
		if tr.round2_ran do st.round2_ran += 1
		if tr.round2_changed do st.round2_changed += 1
		if tr.round2_dropped_time do st.round2_dropped_time += 1
		if tr.round2_no_cands do st.round2_no_cands += 1
		if tr.beam_ran do st.beam_ran += 1
		st.beam_verified += int(tr.beam_verified)
		if tr.beam_changed do st.beam_changed += 1

		chosen := res.candidates[0]
		if tr.has_chosen {
			chosen = tr.chosen
		}
		if !engine.segments_match_reading(row.reading, chosen.segs) {
			st.reading_mismatches += 1
		}
		if !engine.verify_protected_spans(row.reading, chosen.surface) {
			st.protected_changed += 1
		}

		model_hit := engine.eval_surfaces_width_equal(chosen.surface, row.expected)
		if model_hit {
			st.model_top1_hits += 1
			if row.is_test {
				st.test_model_hits += 1
				if row.is_right {
					st.test_right_model += 1
				} else {
					st.test_left_model += 1
				}
			} else {
				st.tune_model_hits += 1
				if row.is_right {
					st.tune_right_model += 1
				}
			}
		}
		if dict_hit && !model_hit {
			st.broken_dict_correct += 1
		} else if !dict_hit && model_hit {
			st.fixed_dict_wrong += 1
		}
	}
	st.pairs = st.total / 2
	return st
}

// Verify AC #4 / design 16 / LE3: when the model result is awaited, live and classic mode of the
// engine session produce the exact same first result on every row of eval/context.tsv.
// A row is counted in `scored_both` and `matched` ONLY if both sides completed with no key/Space/
// scoring failure and had the final generation successfully scored and accepted by the model.
@(private)
verify_live_vs_classic :: proc(
	rows: []Context_Row,
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Rank_Params,
	context_range: model.Context_Range = {},
) -> Live_Classic_Stats {
	st := Live_Classic_Stats{total = len(rows)}

	sess_live, err1 := engine.session_init(eng, live = true, model_off = false)
	if err1 != .None {
		st.incomplete = len(rows)
		return st
	}
	defer engine.session_destroy(&sess_live)

	sess_classic, err2 := engine.session_init(eng, live = false, model_off = false)
	if err2 != .None {
		st.incomplete = len(rows)
		return st
	}
	defer engine.session_destroy(&sess_classic)

	live_buf: strings.Builder
	classic_buf: strings.Builder
	strings.builder_init(&live_buf)
	strings.builder_init(&classic_buf)
	defer {
		strings.builder_destroy(&live_buf)
		strings.builder_destroy(&classic_buf)
	}

	for row in rows {
		// 1. Live mode: type each kana of reading, awaiting model whenever requested.
		engine.session_reset(&sess_live)
		strings.builder_reset(&live_buf)
		live_ok := true
		live_final_scored := false
		live_row_score_fails := 0
		pos := 0
		for pos < len(row.reading) {
			r, w := utf8.decode_rune_in_string(row.reading[pos:])
			if w <= 0 {
				st.key_failures += 1
				live_ok = false
				break
			}
			pos += w
			step, kerr := engine.session_key(&sess_live, engine.Key{kind = .Char, r = r})
			if kerr != .None {
				st.key_failures += 1
				live_ok = false
				break
			}
			st.path_ok_failures += int(step.path_ok_failures)
			live_final_scored = false
			if step.effect.request {
				st.live_requests += 1
				mstep, info, merr := engine.session_score_sync(&sess_live, adp, handle, row.left, row.right, params, 0, context_range = context_range)
				st.path_ok_failures += int(mstep.path_ok_failures)
				scored_ok := (merr == .None) &&
					(info.status == .Done) &&
					info.used_model &&
					(!info.round2_ran || info.round2_status == .Done) &&
					mstep.effect.accepted &&
					(sess_live.comp.refined == step.gen) &&
					sess_live.comp.has_result
				if scored_ok {
					st.live_scored_ok += 1
					live_final_scored = true
				} else {
					st.live_scoring_failures += 1
					live_row_score_fails += 1
					live_final_scored = false
				}
				if merr != .None {
					live_ok = false
					break
				}
				strings.builder_reset(&live_buf)
				strings.write_string(&live_buf, mstep.marked)
			} else {
				strings.builder_reset(&live_buf)
				strings.write_string(&live_buf, step.marked)
			}
		}

		// 2. Classic mode: type each kana of reading, awaiting model whenever requested, then press Space.
		engine.session_reset(&sess_classic)
		strings.builder_reset(&classic_buf)
		classic_ok := true
		classic_final_scored := false
		classic_row_score_fails := 0
		pos = 0
		for pos < len(row.reading) {
			r, w := utf8.decode_rune_in_string(row.reading[pos:])
			if w <= 0 {
				st.key_failures += 1
				classic_ok = false
				break
			}
			pos += w
			step, kerr := engine.session_key(&sess_classic, engine.Key{kind = .Char, r = r})
			if kerr != .None {
				st.key_failures += 1
				classic_ok = false
				break
			}
			st.path_ok_failures += int(step.path_ok_failures)
			classic_final_scored = false
			if step.effect.request {
				st.classic_requests += 1
				mstep, info, merr := engine.session_score_sync(&sess_classic, adp, handle, row.left, row.right, params, 0, context_range = context_range)
				st.path_ok_failures += int(mstep.path_ok_failures)
				scored_ok := (merr == .None) &&
					(info.status == .Done) &&
					info.used_model &&
					(!info.round2_ran || info.round2_status == .Done) &&
					mstep.effect.accepted &&
					(sess_classic.comp.refined == step.gen) &&
					sess_classic.comp.has_result
				if scored_ok {
					st.classic_scored_ok += 1
					classic_final_scored = true
				} else {
					st.classic_scoring_failures += 1
					classic_row_score_fails += 1
					classic_final_scored = false
				}
				if merr != .None {
					classic_ok = false
					break
				}
			}
		}
		if classic_ok {
			sp, sperr := engine.session_key(&sess_classic, engine.Key{kind = .Space})
			if sperr != .None {
				st.space_failures += 1
				classic_ok = false
			} else {
				st.path_ok_failures += int(sp.path_ok_failures)
				strings.write_string(&classic_buf, sp.marked)
			}
		}

		if !live_final_scored || !classic_final_scored {
			st.final_gen_unscored += 1
		}

		if !live_ok || !classic_ok || !live_final_scored || !classic_final_scored ||
		   live_row_score_fails > 0 || classic_row_score_fails > 0 {
			st.incomplete += 1
			continue
		}

		st.scored_both += 1
		live_str := strings.to_string(live_buf)
		classic_str := strings.to_string(classic_buf)
		if live_str == classic_str && len(live_str) > 0 {
			st.matched += 1
		} else {
			st.mismatches += 1
			fmt.eprintf(
				"live/classic mismatch pair=%s reading=%q: live=%q classic=%q\n",
				row.pair_id, row.reading, live_str, classic_str,
			)
		}
	}
	return st
}

@(private = "file")
Span_Key :: struct {
	start: u32,
	end:   u32,
}

@(private = "file")
Span_History :: struct {
	surfaces:       [dynamic]string, // chronological distinct displayed surfaces (consecutive duplicates collapsed)
	model_chosen:   bool,            // true once model explicitly revised this span away from dict
	model_surface:  string,          // last surface set by model for this span (owned inside `surfaces`)
	dict_before:    string,          // dict surface immediately before model chose `model_surface`
	settled:        bool,
	settled_surf:   string,
}

@(private = "file")
destroy_span_histories :: proc(hist: ^map[Span_Key]Span_History) {
	for _, &h in hist^ {
		for s in h.surfaces {
			delete(s)
		}
		delete(h.surfaces)
	}
	delete(hist^)
}

// Verify AC #5: type whole Japanese sentences through `engine.Session` with the real model
// and verify that a surface the model chose does not switch back and forth while typing continues.
@(private = "file")
verify_model_typing_stability :: proc(
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Rank_Params,
	verbose: bool = false,
	context_range: model.Context_Range = {},
) -> Model_Typing_Stability_Stats {
	// Whole natural Japanese sentences written for konbu covering homophones and multi-clause typing.
	sentences := [?]string{
		"hashiwowatattetaigannoekihemukatta.",
		"hashiwojouzunitsukattemamewotsukanda.",
		"kawagahanranshiteshuuhennodourogakansuishita.",
		"kamiwomijikakukittesapparishita.",
		"kamiwohanbunniottefuutouniireta.",
		"amegahageshikufuttekitanodekasawosashita.",
		"kikaigakoshoushitekoujounoraingatomatta.",
		"kikaigaarebazehiichidooaishitai.",
		"jishingahasseishitetatemonogaookikuyureta.",
		"jishinwomotteoozeinomaedehappyoushita.",
		"teineinitegamiwokakukotogasukidesu.",
		"houchoudeyasaiwokitteyuushokuwotsukuru.",
		"ryokousakidekinenshashinwotoruyoteidesu.",
		"naikanoishigakanjawomirubyouinheiku.",
		"taionkeidenetsuwohakatteyasumukotonishita.",
		"shuumatsunitakaiyamahenoborukeikakuwotateru.",
		"kankinotamenimadowoaketekuukiwokaeru.",
		"kashitahonwotoshokannikaeshitekaeru.",
		"kyouhaiitenkidesunewatashimokouenheikimasu.",
		"nagaibunshouwonagarenomamanyuuryokushiteirutotochuukarakakuteisaremasu.",
	}

	st := Model_Typing_Stability_Stats{sentences = len(sentences)}
	sess, serr := engine.session_init(eng, live = true, model_off = false)
	if serr != .None {
		st.path_ok_failures += 1
		return st
	}
	defer engine.session_destroy(&sess)

	observe_segs :: proc(
		sess: ^engine.Session,
		committed_runes: u32,
		from_model: bool,
		hist: ^map[Span_Key]Span_History,
		prev_spans: ^map[Span_Key]bool,
		st: ^Model_Typing_Stability_Stats,
		sent_idx: int,
		verbose: bool,
	) {
		disp := engine.session_display_segs(sess)
		cur_spans := make(map[Span_Key]bool, len(disp))
		defer {
			clear(prev_spans)
			for k, v in cur_spans {
				prev_spans[k] = v
			}
			delete(cur_spans)
		}
		if len(disp) < 2 {
			return
		}
		// Inspect all non-final segments (segments before the still-growing tail segment).
		for si in 0 ..< len(disp) - 1 {
			sg := disp[si]
			key := Span_Key{
				start = committed_runes + u32(sg.start),
				end   = committed_runes + u32(sg.end),
			}
			cur_spans[key] = true
			in_prev_disp := prev_spans[key]
			entry, exists := hist[key]
			if !exists {
				entry = Span_History{surfaces = make([dynamic]string, 0, 4)}
			}
			prev_surf := entry.surfaces[len(entry.surfaces) - 1] if len(entry.surfaces) > 0 else ""

			if entry.settled && sg.surface != entry.settled_surf {
				st.settled_changes += 1
				fmt.eprintf(
					"stability FAIL (settled changed) sent=%d span=[%d,%d): %q -> %q\n",
					sent_idx, key.start, key.end, entry.settled_surf, sg.surface,
				)
			}

			if sg.surface != prev_surf {
				// Check for dict flicker right after model chose a surface on an unchanged boundary
				// (design 7.2: `keep_surface` holds a kept span's displayed surface; only the last
				// segment and changed boundaries take the dictionary's text).
				if !from_model && in_prev_disp && entry.model_chosen && prev_surf == entry.model_surface && sg.surface == entry.dict_before {
					st.model_dict_flickers += 1
					fmt.eprintf(
						"stability FAIL (dict flicker) sent=%d span=[%d,%d): model=%q reverted to dict=%q\n",
						sent_idx, key.start, key.end, entry.model_surface, sg.surface,
					)
				}
				// Check for revisits and back-and-forth bouncing (A -> B -> A -> B) once the model has chosen a surface.
				if entry.model_chosen {
					revisited := false
					for old in entry.surfaces {
						if old == sg.surface {
							revisited = true
							break
						}
					}
					if revisited {
						st.model_unsettled_revisits += 1
						if len(entry.surfaces) >= 3 {
							st.model_bounces += 1
							fmt.eprintf(
								"stability FAIL (bounce) sent=%d span=[%d,%d) from_model=%v: revisited %q after %q (history=%v)\n",
								sent_idx, key.start, key.end, from_model, sg.surface, prev_surf, entry.surfaces[:],
							)
						} else if verbose {
							fmt.printf(
								"  [unsettled revisit] sent=%d span=[%d,%d) from_model=%v: %q -> %q (history=%v)\n",
								sent_idx, key.start, key.end, from_model, prev_surf, sg.surface, entry.surfaces[:],
							)
						}
					}
				}
				cl, _ := strings.clone(sg.surface)
				_, _ = append(&entry.surfaces, cl)
				if from_model && prev_surf != "" {
					st.model_revisions += 1
					entry.model_chosen = true
					entry.dict_before = prev_surf
					entry.model_surface = cl
					if verbose {
						fmt.printf("  [rev] sent=%d span=[%d,%d) %q -> %q (hist=%v)\n",
							sent_idx, key.start, key.end, prev_surf, cl, entry.surfaces[:])
					}
				}
			}

			if sg.fixed && sg.end <= sess.settled_end && !entry.settled {
				entry.settled = true
				entry.settled_surf = entry.surfaces[len(entry.surfaces) - 1]
			}
			hist[key] = entry
		}
	}

	tracker: Stability_Tracker
	stability_tracker_init(&tracker)
	defer stability_tracker_destroy(&tracker)

	for keys, sent_idx in sentences {
		engine.session_reset(&sess)
		stability_tracker_reset(&tracker)
		doc: strings.Builder
		doc_read: strings.Builder
		strings.builder_init(&doc)
		strings.builder_init(&doc_read)
		defer {
			strings.builder_destroy(&doc)
			strings.builder_destroy(&doc_read)
		}

		hist := make(map[Span_Key]Span_History)
		defer destroy_span_histories(&hist)
		prev_spans := make(map[Span_Key]bool)
		defer delete(prev_spans)

		for bi in 0 ..< len(keys) {
			stability_tracker_capture_pre(&tracker, engine.session_display_segs(&sess))
			step, kerr := engine.session_key(&sess, engine.Key{kind = .Char, r = rune(keys[bi])})
			st.total_keys += 1
			if kerr != .None {
				st.path_ok_failures += 1
				continue
			}
			st.path_ok_failures += int(step.path_ok_failures)
			if step.inserted_reading != "" {
				strings.write_string(&doc, step.inserted)
				strings.write_string(&doc_read, step.inserted_reading)
				stability_tracker_record_commit(&tracker, step.inserted, step.inserted_reading)
			}
			if step.pending == "" || step.effect.convert {
				observe_segs(&sess, tracker.committed_runes, false, &hist, &prev_spans, &st, sent_idx, verbose)
			}
			if step.effect.request {
				st.model_requests += 1
				left_ctx := strings.to_string(doc)
				mstep, _, merr := engine.session_score_sync(&sess, adp, handle, left_ctx, "", params, 0, true, context_range = context_range)
				if merr != .None {
					st.path_ok_failures += 1
					continue
				}
				st.path_ok_failures += int(mstep.path_ok_failures)
				if mstep.pending == "" || mstep.effect.apply {
					observe_segs(&sess, tracker.committed_runes, true, &hist, &prev_spans, &st, sent_idx, verbose)
				}
			}
			// Sample non-final segments after model scoring, excluding pending-consonant repetitions.
			stability_tracker_sample(&tracker, engine.session_display_segs(&sess), step.pending, bi + 1)
		}

		stability_tracker_capture_pre(&tracker, engine.session_display_segs(&sess))
		fin, ferr := engine.session_key(&sess, engine.Key{kind = .Enter})
		if ferr != .None {
			st.path_ok_failures += 1
		} else {
			st.path_ok_failures += int(fin.path_ok_failures)
			if fin.inserted_reading != "" {
				strings.write_string(&doc, fin.inserted)
				strings.write_string(&doc_read, fin.inserted_reading)
				stability_tracker_record_commit(&tracker, fin.inserted, fin.inserted_reading)
			}
		}

		// Measure displayed characters changed later, outside the last segment (design 16, P7, LE13).
		counts: Stability_Counts
		if verbose {
			traces := make([dynamic]Sample_Diff_Trace)
			defer free_sample_diff_traces(&traces)
			leg: i64
			counts, leg = stability_tracker_diff_traces(&tracker, &traces)
			if len(traces) > 0 {
				fmt.printf("  [diff context sent=%d keys=%q final=%q] new=%d legacy=%d shown=%d (%d differing samples)\n",
					sent_idx, keys, strings.to_string(doc), counts.chars_changed, leg, counts.chars_shown, len(traces))
				for tr in traces {
					fmt.printf("    key=%d [%d,%d) shown=[%s] final=[%s] new=%d old=%d boundary_only=%v\n",
						tr.key_index, tr.abs_start, tr.abs_end, tr.shown_segs, tr.final_segs,
						tr.new_changed, tr.legacy_changed, tr.boundary_only)
				}
			}
		} else {
			counts = stability_tracker_finish(&tracker)
		}
		st.non_final_chars_shown += counts.chars_shown
		st.non_final_chars_changed += counts.chars_changed
		st.boundary_only_changes += counts.boundary_changes

		// Independent reading preservation check.
		ks := kana.State{}
		want_read: strings.Builder
		strings.builder_init(&want_read)
		defer strings.builder_destroy(&want_read)
		kbuf: [32]u8
		for bi in 0 ..< len(keys) {
			olen, _, _ := engine.kana_feed_byte(sess.kana_rules, sess.kana_pool, &ks, keys[bi], kbuf[:])
			if olen > 0 do strings.write_bytes(&want_read, kbuf[:olen])
		}
		flen, _, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &ks, kbuf[:])
		if flen > 0 do strings.write_bytes(&want_read, kbuf[:flen])
		if strings.to_string(doc_read) != strings.to_string(want_read) {
			st.reading_mismatches += 1
		}
	}

	if st.non_final_chars_shown > 0 {
		st.non_final_changed_pct = (f64(st.non_final_chars_changed) * 100.0) / f64(st.non_final_chars_shown)
	}
	return st
}

@(private)
percentiles_ms :: proc(latencies_ns: []i64) -> (p50_ms: f64, p95_ms: f64, p99_ms: f64, mean_ms: f64) {
	if len(latencies_ns) == 0 {
		return 0, 0, 0, 0
	}
	sorted := make([]i64, len(latencies_ns))
	defer delete(sorted)
	copy(sorted, latencies_ns)
	slice.sort(sorted)
	total: i64 = 0
	for v in sorted {
		total += v
	}
	n := len(sorted)
	p50_ms = f64(sorted[n / 2]) / 1e6
	p95_idx := min(n - 1, (n * 95) / 100)
	p99_idx := min(n - 1, (n * 99) / 100)
	p95_ms = f64(sorted[p95_idx]) / 1e6
	p99_ms = f64(sorted[p99_idx]) / 1e6
	mean_ms = (f64(total) / f64(n)) / 1e6
	return
}

Spacing_120ms_Stats :: struct {
	measured:            bool,
	requests:            int,
	within_deadline:     int,
	deadline_missed:     int,
	failed:              int,
	within_deadline_pct: f64,
	deadline_ms:         u16,
	p50_ms:              f64,
	p95_ms:              f64,
	p99_ms:              f64,
}

@(private = "file")
measure_120ms_spacing :: proc(
	eval_dir: string,
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	deadline_ms: u16,
	context_range: model.Context_Range,
	experimental: bool,
) -> Spacing_120ms_Stats {
	st := Spacing_120ms_Stats{deadline_ms = deadline_ms}
	typing_path, jerr := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	if jerr != .None {
		return st
	}
	defer delete(typing_path)

	want_rows := 0 if experimental else CANONICAL_TYPING_ROWS
	rows, raw_buf, ok := load_typing_tsv(typing_path, want_rows)
	if !ok || len(rows) == 0 {
		return st
	}
	defer delete(rows)
	defer delete(raw_buf)

	SPACING_TARGET_REQS :: 30
	lat_ns := make([dynamic]i64, 0, SPACING_TARGET_REQS)
	defer delete(lat_ns)

	sess, serr := engine.session_init(eng, true)
	if serr != .None {
		return st
	}
	defer engine.session_destroy(&sess)

	// Collect up to 30 realistic live-typing model requests spaced at 120 ms.
	for row in rows {
		if st.requests >= SPACING_TARGET_REQS {
			break
		}
		engine.session_reset(&sess)
		for bi in 0 ..< len(row.keys) {
			if st.requests >= SPACING_TARGET_REQS {
				break
			}
			ch := row.keys[bi]
			key := engine.Key{kind = .Char, r = rune(ch)}
			res, kerr := engine.session_key(&sess, key)
			if kerr != .None {
				continue
			}
			if !res.effect.request || len(res.reading) < 6 {
				continue
			}

			// Build candidate list from engine for this live prefix and score under adapter deadline.
			cands_res, cerr := engine.convert(eng, res.reading, nil, 0, engine.MAX_CANDIDATES, false)
			if cerr != .None || len(cands_res.candidates) == 0 {
				continue
			}
			defer engine.free_convert_result(&cands_res)

			cand_strs: [model.MAX_CANDIDATES]string
			n_cands := min(len(cands_res.candidates), int(model.MAX_CANDIDATES))
			for ci in 0 ..< n_cands {
				cand_strs[ci] = cands_res.candidates[ci].surface
			}

			t0 := time.tick_now()
			req := model.Request{
				reading       = res.reading,
				candidates    = cand_strs[:n_cands],
				context_range = context_range,
			}
			if deadline_ms > 0 {
				req.deadline = time.tick_add(t0, time.Duration(deadline_ms) * time.Millisecond)
			}
			scores: [model.MAX_CANDIDATES]model.Score
			cancel_flag: u32 = 0
			status := adp.score(handle, req, &cancel_flag, scores[:n_cands])
			dt := time.tick_since(t0)
			dt_ns := time.duration_nanoseconds(dt)

			st.requests += 1
			append(&lat_ns, dt_ns)
			if status == .Done && (deadline_ms == 0 || dt_ns <= i64(deadline_ms) * 1_000_000) {
				st.within_deadline += 1
			} else if status == .Deadline || (deadline_ms > 0 && dt_ns > i64(deadline_ms) * 1_000_000) {
				st.deadline_missed += 1
			} else {
				st.failed += 1
			}

			// Pace to 120 ms key spacing.
			if st.requests < SPACING_TARGET_REQS {
				target_dur := 120 * time.Millisecond
				if dt < target_dur {
					time.sleep(target_dur - dt)
				}
			}
		}
	}

	st.measured = st.requests > 0
	st.within_deadline_pct = pct(st.within_deadline, st.requests)
	st.p50_ms, st.p95_ms, st.p99_ms, _ = percentiles_ms(lat_ns[:])
	return st
}

@(private)
Context_Summary_Labels :: struct {
	mozc_tag:        string,
	req_timing_line: string,
	op_timing_line:  string,
	memory_line:     string,
}

@(private)
destroy_context_summary_labels :: proc(lbl: ^Context_Summary_Labels, allocator := context.allocator) {
	delete(lbl.mozc_tag, allocator)
	delete(lbl.req_timing_line, allocator)
	delete(lbl.op_timing_line, allocator)
	delete(lbl.memory_line, allocator)
	lbl^ = {}
}

@(private)
format_context_summary_labels :: proc(
	second_model: bool,
	gate_mozc_79, target_mozc_82, gate_mozc_85, target_mozc_87: bool,
	req_count, r1_count, r2_count: int,
	r1_dl, r1_fail, r2_dl, r2_fail, r2_dropped: int,
	req_p50_ms, req_p95_ms, req_p99_ms: f64,
	gate_req_p50, target_req_p50, target_req_p95: bool,
	op_count: int,
	op_p50_ms, op_p95_ms, op_p99_ms, op_mean_ms: f64,
	gate_ranking_op_p50: bool,
	metrics: Process_Metrics,
	fp: Footprint_Eval,
	allocator := context.allocator,
) -> Context_Summary_Labels {
	out: Context_Summary_Labels
	if second_model {
		out.mozc_tag = fmt.aprintf(
			"[gate >=85%%: %s; target >=87%%: %s]",
			"PASS" if gate_mozc_85 else "FAIL",
			"met" if target_mozc_87 else "missed",
			allocator = allocator,
		)
		out.req_timing_line = fmt.aprintf(
			"timing requests (%d reqs = %d r1 + %d r2; r1_dl=%d r1_fail=%d r2_dl=%d r2_fail=%d r2_dropped_time=%d): p50=%.3f ms p95=%.3f ms p99=%.3f ms (second model: reported)",
			req_count, r1_count, r2_count,
			r1_dl, r1_fail, r2_dl, r2_fail, r2_dropped,
			req_p50_ms, req_p95_ms, req_p99_ms,
			allocator = allocator,
		)
		out.op_timing_line = fmt.aprintf(
			"timing ranking_ops (%d ops): p50=%.3f ms p95=%.3f ms p99=%.3f ms mean=%.3f ms (second model: reported) load=%.2f/%.2f/%.2f",
			op_count, op_p50_ms, op_p95_ms, op_p99_ms, op_mean_ms,
			metrics.load_1m, metrics.load_5m, metrics.load_15m,
			allocator = allocator,
		)
		if fp.available {
			out.memory_line = fmt.aprintf(
				"memory: phys_footprint=%.2f MB (%d B; second model: reported) rss=%.2f MB (%d B)",
				fp.phys_footprint_mb, fp.phys_footprint_bytes, fp.rss_mb, fp.rss_bytes,
				allocator = allocator,
			)
		} else {
			out.memory_line = fmt.aprintf(
				"memory: phys_footprint=unavailable (second model: reported) rss=unavailable",
				allocator = allocator,
			)
		}
	} else {
		out.mozc_tag = fmt.aprintf(
			"[gate >=79%%: %s; target >=82%%: %s]",
			"PASS" if gate_mozc_79 else "FAIL",
			"met" if target_mozc_82 else "missed",
			allocator = allocator,
		)
		out.req_timing_line = fmt.aprintf(
			"timing requests (%d reqs = %d r1 + %d r2; r1_dl=%d r1_fail=%d r2_dl=%d r2_fail=%d r2_dropped_time=%d): p50=%.3f ms (gate<=20ms: %s; target<=8ms: %s) p95=%.3f ms (target<=25ms: %s) p99=%.3f ms",
			req_count, r1_count, r2_count,
			r1_dl, r1_fail, r2_dl, r2_fail, r2_dropped,
			req_p50_ms, "PASS" if gate_req_p50 else "FAIL", "met" if target_req_p50 else "missed",
			req_p95_ms, "met" if target_req_p95 else "missed", req_p99_ms,
			allocator = allocator,
		)
		out.op_timing_line = fmt.aprintf(
			"timing ranking_ops (%d ops): p50=%.3f ms (gate<=20ms: %s) p95=%.3f ms p99=%.3f ms mean=%.3f ms load=%.2f/%.2f/%.2f",
			op_count, op_p50_ms, "PASS" if gate_ranking_op_p50 else "FAIL",
			op_p95_ms, op_p99_ms, op_mean_ms,
			metrics.load_1m, metrics.load_5m, metrics.load_15m,
			allocator = allocator,
		)
		if fp.available {
			out.memory_line = fmt.aprintf(
				"memory: phys_footprint=%.2f MB (%d B; gate<=160 MB: %s; target<=110 MB: %s) rss=%.2f MB (%d B)",
				fp.phys_footprint_mb, fp.phys_footprint_bytes,
				footprint_gate_label(fp), footprint_target_label(fp),
				fp.rss_mb, fp.rss_bytes,
				allocator = allocator,
			)
		} else {
			out.memory_line = fmt.aprintf(
				"memory: phys_footprint=unavailable (gate<=160 MB: %s; target<=110 MB: %s) rss=unavailable",
				footprint_gate_label(fp), footprint_target_label(fp),
				allocator = allocator,
			)
		}
	}
	return out
}

run_context_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	model_dir := ".raven/models/genmai-90M"
	adapter_kind := "gpt2"
	eval_dir := "eval"
	out_path := ".raven/eval/context.json"
	params := engine.default_rank_params()
	dict_weight_explicit := false
	ctx_weight_explicit := false
	all_sets := false
	include_extra_sets := false
	second_model := false
	measure_120ms := false
	tune_sweep := false
	tune_only := false
	no_deadline := false
	verbose := false
	experimental := false
	context_range := model.default_context_range()

	i := 0
	for i < len(args) {
		switch args[i] {
		case "--dict":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			dict_path = args[i + 1]
			i += 2
		case "--model-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			model_dir = args[i + 1]
			i += 2
		case "--adapter":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			adapter_kind = args[i + 1]
			if adapter_kind != "gpt2" {
				fmt.eprintf("error: --adapter must be gpt2, got %q\n", adapter_kind)
				os.exit(2)
			}
			i += 2
		case "--eval-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			eval_dir = args[i + 1]
			i += 2
		case "--out":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			out_path = args[i + 1]
			i += 2
		case "--context-range":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			cr, cr_ok := model.parse_context_range(args[i + 1])
			if !cr_ok {
				fmt.eprintf("error: --context-range must be 1..200 or line, got %q\n", args[i + 1])
				os.exit(2)
			}
			context_range = cr
			i += 2
		case "--tune-only":
			tune_only = true
			i += 1
		case "--lm-weight":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok || v < i64(-engine.MAX_RANK_WEIGHT) || v > i64(engine.MAX_RANK_WEIGHT) {
				fmt.eprintf("error: --lm-weight must be in [%d, %d]\n", -engine.MAX_RANK_WEIGHT, engine.MAX_RANK_WEIGHT)
				os.exit(2)
			}
			params.lm_weight = i32(v)
			i += 2
		case "--dict-weight":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok || v < i64(-engine.MAX_RANK_WEIGHT) || v > i64(engine.MAX_RANK_WEIGHT) {
				fmt.eprintf("error: --dict-weight must be in [%d, %d]\n", -engine.MAX_RANK_WEIGHT, engine.MAX_RANK_WEIGHT)
				os.exit(2)
			}
			params.dict_weight = i32(v)
			dict_weight_explicit = true
			i += 2
		case "--context-dict-weight":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok || v < i64(-engine.MAX_RANK_WEIGHT) || v > i64(engine.MAX_RANK_WEIGHT) {
				fmt.eprintf("error: --context-dict-weight must be in [%d, %d]\n", -engine.MAX_RANK_WEIGHT, engine.MAX_RANK_WEIGHT)
				os.exit(2)
			}
			params.context_dict_weight = i32(v)
			params.use_context_weight = true
			ctx_weight_explicit = true
			i += 2
		case "--no-context-weight":
			params.use_context_weight = false
			i += 1
		case "--name-margin":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok || v < -engine.MAX_RANK_MARGIN || v > engine.MAX_RANK_MARGIN {
				fmt.eprintf("error: --name-margin must be in [%d, %d]\n", -engine.MAX_RANK_MARGIN, engine.MAX_RANK_MARGIN)
				os.exit(2)
			}
			params.name_margin = v
			i += 2
		case "--all-sets":
			all_sets = true
			i += 1
		case "--include-extra-sets":
			include_extra_sets = true
			i += 1
		case "--second-model":
			second_model = true
			i += 1
		case "--measure-120ms":
			measure_120ms = true
			i += 1
		case "--tune-sweep":
			tune_sweep = true
			i += 1
		case "--no-deadline":
			no_deadline = true
			i += 1
		case "--verbose":
			verbose = true
			i += 1
		case "--experimental":
			experimental = true
			i += 1
		case:
			print_usage()
			os.exit(2)
		}
	}
	if dict_weight_explicit && !ctx_weight_explicit {
		params.use_context_weight = false
	}

	// 1. Load and validate eval/context.tsv and eval/mozc.tsv before running or writing reports (LE12).
	ctx_path, jerr1 := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	if jerr1 != .None { os.exit(1) }
	defer delete(ctx_path)

	ctx_rows, ctx_buf, ctx_ok := load_and_validate_context_tsv(ctx_path, !experimental)
	if !ctx_ok {
		os.exit(1)
	}
	defer delete(ctx_rows)
	defer delete(ctx_buf)

	mozc_path, jerr2 := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	if jerr2 != .None { os.exit(1) }
	defer delete(mozc_path)

	want_mozc_rows := 0 if experimental else CANONICAL_MOZC_ROWS
	mozc_rows, mozc_buf, mozc_ok := load_tsv(mozc_path, want_mozc_rows)
	if !mozc_ok {
		os.exit(1)
	}
	defer delete(mozc_rows)
	defer delete(mozc_buf)

	// 2. Open dictionary and real default model adapter (Metal with CPU fallback per design 8.6).
	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("engine.init failed: %v\n", eerr)
		os.exit(1)
	}
	defer engine.destroy(&eng)

	adp := gpt2_metal.adapter()
	handle, merr := adp.open(model_dir, context.allocator)
	if merr != .None {
		fmt.eprintf("failed to open model %s (adapter=%s): %v\n", model_dir, adapter_kind, merr)
		os.exit(1)
	}
	defer adp.close(handle)

	minfo := adp.info(handle)
	deadline_ms := u16(0) if no_deadline else minfo.rank_deadline_ms
	cr_buf: [16]u8
	cr_label := format_context_range_label(context_range, cr_buf[:])

	// Warm up adapter once so cold pipeline compilation does not skew the first timed row.
	{
		warm_cands := [1]string{"今日"}
		warm_scores: [1]model.Score
		_ = adp.score(handle, model.Request{reading = "きょう", candidates = warm_cands[:], context_range = context_range}, nil, warm_scores[:])
	}

	// Optional tune-only evaluation (NEVER touches test half! Used for S08c context_range comparison).
	if tune_only {
		timing_t: Model_Timing_Collector
		model_timing_collector_init(&timing_t, len(mozc_rows) + len(ctx_rows))
		defer model_timing_collector_destroy(&timing_t)

		ms := evaluate_mozc_with_model(mozc_rows[:], &eng, adp, handle, params, deadline_ms, true, &timing_t, false, context_range)
		cs := evaluate_context_with_model(ctx_rows[:], &eng, adp, handle, params, deadline_ms, true, &timing_t, false, context_range)
		req_p50, req_p95, req_p99, req_mean := percentiles_ms(timing_t.request_ns[:])
		metrics_t := read_process_metrics()

		fmt.printf(
			"TUNE ONLY context_range=%s model=%s backend=%s deadline_ms=%d\n",
			cr_label, minfo.name, minfo.backend, deadline_ms,
		)
		fmt.printf(
			"  mozc_tune:    %d/%d (%.2f%%) [dict=%d/%d %.2f%%, broken=%d]\n",
			ms.tune_model_hits, ms.tune_total, pct(ms.tune_model_hits, ms.tune_total),
			ms.tune_dict_hits, ms.tune_total, pct(ms.tune_dict_hits, ms.tune_total),
			ms.broken_dict_correct,
		)
		fmt.printf(
			"  context_tune: %d/%d (%.2f%%) [dict=%d/%d %.2f%%, right=%d/%d %.2f%%, broken=%d]\n",
			cs.tune_model_hits, cs.tune_total, pct(cs.tune_model_hits, cs.tune_total),
			cs.tune_dict_hits, cs.tune_total, pct(cs.tune_dict_hits, cs.tune_total),
			cs.tune_right_model, cs.tune_right_total, pct(cs.tune_right_model, cs.tune_right_total),
			cs.broken_dict_correct,
		)
		fmt.printf(
			"  timing (%d reqs; r1_dl=%d r1_fail=%d r2_dl=%d r2_fail=%d): p50=%.3f ms p95=%.3f ms p99=%.3f ms mean=%.3f ms load=%.2f/%.2f/%.2f\n",
			len(timing_t.request_ns),
			timing_t.round1_deadline, timing_t.round1_failed,
			timing_t.round2_deadline, timing_t.round2_failed,
			req_p50, req_p95, req_p99, req_mean,
			metrics_t.load_1m, metrics_t.load_5m, metrics_t.load_15m,
		)
		return
	}

	// Optional tune-only parameter sweep (NEVER touches test half!).
	if tune_sweep {
		fmt.printf("model=%s backend=%s adapter=%s deadline_ms=%d (TUNE HALF ONLY)\n", minfo.name, minfo.backend, adapter_kind, deadline_ms)
		fmt.println("lm_w\tdict_w\tctx_w\tbeam_p\tmozc_tune_pct\tctx_tune_pct\tctx_tune_right_pct\tmozc_broken\tctx_broken")
		dict_weights := [?]i32{4, 6, 8}
		ctx_weights := [?]i32{0, 2, 4, 6}
		for dw in dict_weights {
			for cw in ctx_weights {
				if cw > dw do continue
				tp := engine.default_rank_params()
				tp.dict_weight = dw
				tp.context_dict_weight = cw
				tp.use_context_weight = (cw != dw)
				ms := evaluate_mozc_with_model(mozc_rows[:], &eng, adp, handle, tp, deadline_ms, true, nil)
				cs := evaluate_context_with_model(ctx_rows[:], &eng, adp, handle, tp, deadline_ms, true, nil)
				fmt.printf(
					"%d\t%d\t%d\t%d\t%.2f\t%.2f\t%.2f\t%d/%d\t%d/%d\n",
					tp.lm_weight, tp.dict_weight, tp.context_dict_weight, tp.beam_dict_penalty,
					pct(ms.tune_model_hits, ms.tune_total),
					pct(cs.tune_model_hits, cs.tune_total),
					pct(cs.tune_right_model, cs.tune_right_total),
					ms.broken_dict_correct, ms.tune_dict_hits,
					cs.broken_dict_correct, cs.tune_dict_hits,
				)
			}
		}
		return
	}

	// Optional all-5-set development accuracy report (mozc, context, names, mixed, short; full & live).
	if all_sets {
		extra_names := [3]string{"names", "mixed", "short"}
		extra_files := [3]string{"names.tsv", "mixed.tsv", "short.tsv"}
		extra_counts := [3]int{CANONICAL_NAMES_ROWS, CANONICAL_MIXED_ROWS, CANONICAL_SHORT_ROWS}
		extra_rows: [3][dynamic]Eval_Row
		extra_bufs: [3][]u8
		defer {
			for s in 0 ..< 3 {
				delete(extra_rows[s])
				delete(extra_bufs[s])
			}
		}
		for s in 0 ..< 3 {
			ep, ej := filepath.join({eval_dir, extra_files[s]}, context.allocator)
			if ej != .None { os.exit(1) }
			defer delete(ep)
			want := 0 if experimental else extra_counts[s]
			rows, buf, ok := load_tsv(ep, want)
			if !ok { os.exit(1) }
			extra_rows[s] = rows
			extra_bufs[s] = buf
		}

		modes := [2]bool{false, true}
		mode_labels := [2]string{"full", "live"}
		for live_mode, mi in modes {
			ms := evaluate_mozc_with_model(mozc_rows[:], &eng, adp, handle, params, deadline_ms, false, nil, live_mode)
			cs := evaluate_context_with_model(ctx_rows[:], &eng, adp, handle, params, deadline_ms, false, nil, live_mode)
			tune_hits := ms.tune_model_hits + cs.tune_model_hits
			tune_tot := ms.tune_total + cs.tune_total
			test_hits := ms.test_model_hits + cs.test_model_hits
			test_tot := ms.test_total + cs.test_total
			all_hits := ms.model_top1_hits + cs.model_top1_hits
			all_tot := ms.total + cs.total
			fmt.printf("all-sets [%s] model=%s dict_w=%d ctx_w=%d use_ctx=%v:\n",
				mode_labels[mi], minfo.name, params.dict_weight, params.context_dict_weight, params.use_context_weight)
			fmt.printf("  %-7s: all=%d/%d (%.2f%%) tune=%d/%d (%.2f%%) test=%d/%d (%.2f%%) beam_ran=%d beam_ver=%d beam_chg=%d\n",
				"mozc", ms.model_top1_hits, ms.total, pct(ms.model_top1_hits, ms.total),
				ms.tune_model_hits, ms.tune_total, pct(ms.tune_model_hits, ms.tune_total),
				ms.test_model_hits, ms.test_total, pct(ms.test_model_hits, ms.test_total),
				ms.beam_ran, ms.beam_verified, ms.beam_changed)
			fmt.printf("  %-7s: all=%d/%d (%.2f%%) tune=%d/%d (%.2f%%) test=%d/%d (%.2f%%) right_test=%.2f%%\n",
				"context", cs.model_top1_hits, cs.total, pct(cs.model_top1_hits, cs.total),
				cs.tune_model_hits, cs.tune_total, pct(cs.tune_model_hits, cs.tune_total),
				cs.test_model_hits, cs.test_total, pct(cs.test_model_hits, cs.test_total),
				pct(cs.test_right_model, cs.test_right_total))
			for s in 0 ..< 3 {
				es := evaluate_mozc_with_model(extra_rows[s][:], &eng, adp, handle, params, deadline_ms, false, nil, live_mode)
				tune_hits += es.tune_model_hits
				tune_tot += es.tune_total
				test_hits += es.test_model_hits
				test_tot += es.test_total
				all_hits += es.model_top1_hits
				all_tot += es.total
				fmt.printf("  %-7s: all=%d/%d (%.2f%%) tune=%d/%d (%.2f%%) test=%d/%d (%.2f%%) beam_ran=%d beam_ver=%d beam_chg=%d\n",
					extra_names[s], es.model_top1_hits, es.total, pct(es.model_top1_hits, es.total),
					es.tune_model_hits, es.tune_total, pct(es.tune_model_hits, es.tune_total),
					es.test_model_hits, es.test_total, pct(es.test_model_hits, es.test_total),
					es.beam_ran, es.beam_verified, es.beam_changed)
			}
			fmt.printf("  TOTAL  : all=%d/%d (%.2f%%) tune=%d/%d (%.2f%%) test=%d/%d (%.2f%%)\n",
				all_hits, all_tot, pct(all_hits, all_tot),
				tune_hits, tune_tot, pct(tune_hits, tune_tot),
				test_hits, test_tot, pct(test_hits, test_tot))
		}
		return
	}

	// 3. Full evaluation on mozc.tsv and context.tsv.
	timing: Model_Timing_Collector
	model_timing_collector_init(&timing, len(mozc_rows) + len(ctx_rows) + 128)
	defer model_timing_collector_destroy(&timing)

	mozc_st := evaluate_mozc_with_model(mozc_rows[:], &eng, adp, handle, params, deadline_ms, false, &timing, false, context_range)
	ctx_st := evaluate_context_with_model(ctx_rows[:], &eng, adp, handle, params, deadline_ms, false, &timing, false, context_range)

	// 3b. Optional extra sets (names, mixed, short) for full `mise run eval` reporting.
	extra_names := [3]string{"names", "mixed", "short"}
	extra_files := [3]string{"names.tsv", "mixed.tsv", "short.tsv"}
	extra_counts := [3]int{CANONICAL_NAMES_ROWS, CANONICAL_MIXED_ROWS, CANONICAL_SHORT_ROWS}
	extra_stats: [3]Mozc_Model_Stats
	if include_extra_sets {
		for s in 0 ..< 3 {
			ep, ej := filepath.join({eval_dir, extra_files[s]}, context.allocator)
			if ej != .None { os.exit(1) }
			defer delete(ep)
			want := 0 if experimental else extra_counts[s]
			rows, buf, ok := load_tsv(ep, want)
			if !ok { os.exit(1) }
			defer delete(rows)
			defer delete(buf)
			extra_stats[s] = evaluate_mozc_with_model(rows[:], &eng, adp, handle, params, deadline_ms, false, &timing, false, context_range)
		}
	}

	// 4. Live vs classic session equivalence on every row of eval/context.tsv (AC #4, LE3).
	lc_st := verify_live_vs_classic(ctx_rows[:], &eng, adp, handle, params, context_range)

	// 5. Whole-sentence typing stability with the real model (AC #5).
	stab_st := verify_model_typing_stability(&eng, adp, handle, params, verbose, context_range)

	// 5b. Optional 120 ms key-spacing deadline measurement (design 16).
	spacing_st := Spacing_120ms_Stats{}
	if measure_120ms {
		spacing_st = measure_120ms_spacing(eval_dir, &eng, adp, handle, deadline_ms, context_range, experimental)
	}

	// 6. Latency (per-request AND whole-ranking) & memory metrics (LE11).
	req_p50_ms, req_p95_ms, req_p99_ms, req_mean_ms := percentiles_ms(timing.request_ns[:])
	op_p50_ms, op_p95_ms, op_p99_ms, op_mean_ms := percentiles_ms(timing.ranking_op_ns[:])
	metrics := read_process_metrics()
	fp := evaluate_model_footprint(metrics)

	// 7. Compute percentages, gates and targets (design 16).
	mozc_dict_pct := pct(mozc_st.dict_top1_hits, mozc_st.total)
	mozc_model_pct := pct(mozc_st.model_top1_hits, mozc_st.total)
	mozc_broken_pct := pct(mozc_st.broken_dict_correct, mozc_st.dict_top1_hits)

	ctx_dict_all_pct := pct(ctx_st.dict_top1_hits, ctx_st.total)
	ctx_model_all_pct := pct(ctx_st.model_top1_hits, ctx_st.total)
	ctx_dict_tune_pct := pct(ctx_st.tune_dict_hits, ctx_st.tune_total)
	ctx_model_tune_pct := pct(ctx_st.tune_model_hits, ctx_st.tune_total)
	ctx_dict_test_pct := pct(ctx_st.test_dict_hits, ctx_st.test_total)
	ctx_model_test_pct := pct(ctx_st.test_model_hits, ctx_st.test_total)
	ctx_test_gain_pts := ctx_model_test_pct - ctx_dict_test_pct
	ctx_broken_pct := pct(ctx_st.broken_dict_correct, ctx_st.dict_top1_hits)

	total_reading_err := mozc_st.reading_mismatches + ctx_st.reading_mismatches + stab_st.reading_mismatches
	total_prot_err := mozc_st.protected_changed + ctx_st.protected_changed
	total_path_ok_err := mozc_st.path_ok_failures + ctx_st.path_ok_failures + stab_st.path_ok_failures + lc_st.path_ok_failures
	total_feas_err := mozc_st.feasible_failures + ctx_st.feasible_failures
	total_opt_cert_err := mozc_st.optimal_cert_failures + ctx_st.optimal_cert_failures
	if include_extra_sets {
		for s in 0 ..< 3 {
			total_reading_err += extra_stats[s].reading_mismatches
			total_prot_err += extra_stats[s].protected_changed
			total_path_ok_err += extra_stats[s].path_ok_failures
			total_feas_err += extra_stats[s].feasible_failures
			total_opt_cert_err += extra_stats[s].optimal_cert_failures
		}
	}

	gate_mozc_79 := mozc_model_pct >= 79.0
	target_mozc_82 := mozc_model_pct >= 82.0
	gate_mozc_85 := mozc_model_pct >= 85.0
	target_mozc_87 := mozc_model_pct >= 87.0
	target_mozc_broken_3 := mozc_broken_pct <= 3.0
	gate_ctx_test_60 := ctx_model_test_pct >= 60.0
	target_ctx_test_70 := ctx_model_test_pct >= 70.0
	gate_ctx_gain_15 := ctx_test_gain_pts >= 15.0
	target_ctx_gain_25 := ctx_test_gain_pts >= 25.0
	gate_zero_reading := total_reading_err == 0
	gate_zero_prot := total_prot_err == 0
	gate_zero_path_ok := total_path_ok_err == 0
	gate_zero_feas := total_feas_err == 0
	gate_zero_opt_cert := total_opt_cert_err == 0
	gate_live_classic := live_classic_gate_passed(lc_st)
	gate_no_osc := stab_st.model_dict_flickers == 0 &&
		stab_st.model_bounces == 0 &&
		stab_st.settled_changes == 0 &&
		stab_st.non_final_changed_pct <= 10.0 &&
		stab_st.model_revisions > 0
	gate_req_p50 := len(timing.request_ns) > 0 && req_p50_ms <= 20.0
	target_req_p50 := len(timing.request_ns) > 0 && req_p50_ms <= 8.0
	target_req_p95 := len(timing.request_ns) > 0 && req_p95_ms <= 25.0
	gate_ranking_op_p50 := len(timing.ranking_op_ns) > 0 && op_p50_ms <= 20.0
	gate_footprint := fp.gate_passed

	all_gates_pass: bool
	if second_model {
		// Design 16 second-model gates: Mozc >= 85%, context pairs, live/classic equivalence,
		// stability, and zero invariant failures; latency/footprint are reported without default-model caps.
		all_gates_pass = gate_mozc_85 && gate_ctx_test_60 && gate_ctx_gain_15 &&
			gate_zero_reading && gate_zero_prot && gate_zero_path_ok && gate_zero_feas &&
			gate_zero_opt_cert && gate_live_classic && gate_no_osc
	} else {
		all_gates_pass = gate_mozc_79 && gate_ctx_test_60 && gate_ctx_gain_15 &&
			gate_zero_reading && gate_zero_prot && gate_zero_path_ok && gate_zero_feas &&
			gate_zero_opt_cert && gate_live_classic && gate_no_osc &&
			gate_req_p50 && gate_ranking_op_p50 && gate_footprint
	}

	// 8. Write JSON report.
	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)

	dataset_mode := "experimental" if experimental else "canonical"
	model_role := "second" if second_model else "default"
	fmt.sbprintln(&jb, "{")
	fmt.sbprintf(&jb, "  \"dataset_mode\": \"%s\",\n", dataset_mode)
	fmt.sbprintf(&jb, "  \"model_role\": \"%s\",\n", model_role)
	fmt.sbprintf(&jb, "  \"model\": \"%s\",\n", minfo.name)
	fmt.sbprintf(&jb, "  \"backend\": \"%s\",\n", minfo.backend)
	fmt.sbprintf(&jb, "  \"context_range\": \"%s\",\n", cr_label)
	fmt.sbprintf(&jb, "  \"rank_deadline_ms\": %d,\n", deadline_ms)
	fmt.sbprintln(&jb, "  \"rank_params\": {")
	fmt.sbprintf(&jb, "    \"lm_weight\": %d,\n", params.lm_weight)
	fmt.sbprintf(&jb, "    \"dict_weight\": %d,\n", params.dict_weight)
	fmt.sbprintf(&jb, "    \"context_dict_weight\": %d,\n", params.context_dict_weight)
	fmt.sbprintf(&jb, "    \"use_context_weight\": %v,\n", params.use_context_weight)
	fmt.sbprintf(&jb, "    \"beam_dict_penalty\": %d,\n", params.beam_dict_penalty)
	fmt.sbprintf(&jb, "    \"name_margin\": %d\n", params.name_margin)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"mozc\": {")
	fmt.sbprintf(&jb, "    \"total\": %d,\n", mozc_st.total)
	fmt.sbprintf(&jb, "    \"dict_top1_hits\": %d,\n", mozc_st.dict_top1_hits)
	fmt.sbprintf(&jb, "    \"dict_top1_pct\": %.2f,\n", mozc_dict_pct)
	fmt.sbprintf(&jb, "    \"dict_top16_hits\": %d,\n", mozc_st.dict_top16_hits)
	fmt.sbprintf(&jb, "    \"model_top1_hits\": %d,\n", mozc_st.model_top1_hits)
	fmt.sbprintf(&jb, "    \"model_top1_pct\": %.2f,\n", mozc_model_pct)
	fmt.sbprintf(&jb, "    \"tune_total\": %d,\n", mozc_st.tune_total)
	fmt.sbprintf(&jb, "    \"tune_dict_pct\": %.2f,\n", pct(mozc_st.tune_dict_hits, mozc_st.tune_total))
	fmt.sbprintf(&jb, "    \"tune_model_pct\": %.2f,\n", pct(mozc_st.tune_model_hits, mozc_st.tune_total))
	fmt.sbprintf(&jb, "    \"test_total\": %d,\n", mozc_st.test_total)
	fmt.sbprintf(&jb, "    \"test_dict_pct\": %.2f,\n", pct(mozc_st.test_dict_hits, mozc_st.test_total))
	fmt.sbprintf(&jb, "    \"test_model_pct\": %.2f,\n", pct(mozc_st.test_model_hits, mozc_st.test_total))
	fmt.sbprintf(&jb, "    \"broken_dict_correct\": %d,\n", mozc_st.broken_dict_correct)
	fmt.sbprintf(&jb, "    \"broken_dict_pct\": %.2f,\n", mozc_broken_pct)
	fmt.sbprintf(&jb, "    \"fixed_dict_wrong\": %d,\n", mozc_st.fixed_dict_wrong)
	fmt.sbprintf(&jb, "    \"round1_requests\": %d,\n", mozc_st.round1_requests)
	fmt.sbprintf(&jb, "    \"round1_done\": %d,\n", mozc_st.round1_done)
	fmt.sbprintf(&jb, "    \"round1_deadline\": %d,\n", mozc_st.round1_deadline)
	fmt.sbprintf(&jb, "    \"round1_failed\": %d,\n", mozc_st.round1_failed)
	fmt.sbprintf(&jb, "    \"round2_wanted\": %d,\n", mozc_st.round2_wanted)
	fmt.sbprintf(&jb, "    \"round2_ran\": %d,\n", mozc_st.round2_ran)
	fmt.sbprintf(&jb, "    \"round2_done\": %d,\n", mozc_st.round2_done)
	fmt.sbprintf(&jb, "    \"round2_changed\": %d,\n", mozc_st.round2_changed)
	fmt.sbprintf(&jb, "    \"round2_dropped_time\": %d,\n", mozc_st.round2_dropped_time)
	fmt.sbprintf(&jb, "    \"round2_deadline\": %d,\n", mozc_st.round2_deadline)
	fmt.sbprintf(&jb, "    \"round2_failed\": %d,\n", mozc_st.round2_failed)
	fmt.sbprintf(&jb, "    \"round2_no_cands\": %d,\n", mozc_st.round2_no_cands)
	fmt.sbprintf(&jb, "    \"round2_path_ok_failures\": %d,\n", mozc_st.round2_path_ok_failures)
	fmt.sbprintf(&jb, "    \"optimal_cert_failures\": %d\n", mozc_st.optimal_cert_failures)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"context\": {")
	fmt.sbprintf(&jb, "    \"total\": %d,\n", ctx_st.total)
	fmt.sbprintf(&jb, "    \"pairs\": %d,\n", ctx_st.pairs)
	fmt.sbprintf(&jb, "    \"left_total\": %d,\n", ctx_st.left_total)
	fmt.sbprintf(&jb, "    \"right_total\": %d,\n", ctx_st.right_total)
	fmt.sbprintf(&jb, "    \"dict_top1_hits\": %d,\n", ctx_st.dict_top1_hits)
	fmt.sbprintf(&jb, "    \"dict_top1_pct\": %.2f,\n", ctx_dict_all_pct)
	fmt.sbprintf(&jb, "    \"dict_top16_hits\": %d,\n", ctx_st.dict_top16_hits)
	fmt.sbprintf(&jb, "    \"model_top1_hits\": %d,\n", ctx_st.model_top1_hits)
	fmt.sbprintf(&jb, "    \"model_top1_pct\": %.2f,\n", ctx_model_all_pct)
	fmt.sbprintf(&jb, "    \"tune_total\": %d,\n", ctx_st.tune_total)
	fmt.sbprintf(&jb, "    \"tune_dict_pct\": %.2f,\n", ctx_dict_tune_pct)
	fmt.sbprintf(&jb, "    \"tune_model_pct\": %.2f,\n", ctx_model_tune_pct)
	fmt.sbprintf(&jb, "    \"tune_right_total\": %d,\n", ctx_st.tune_right_total)
	fmt.sbprintf(&jb, "    \"tune_right_model_pct\": %.2f,\n", pct(ctx_st.tune_right_model, ctx_st.tune_right_total))
	fmt.sbprintf(&jb, "    \"test_total\": %d,\n", ctx_st.test_total)
	fmt.sbprintf(&jb, "    \"test_dict_hits\": %d,\n", ctx_st.test_dict_hits)
	fmt.sbprintf(&jb, "    \"test_dict_pct\": %.2f,\n", ctx_dict_test_pct)
	fmt.sbprintf(&jb, "    \"test_model_hits\": %d,\n", ctx_st.test_model_hits)
	fmt.sbprintf(&jb, "    \"test_model_pct\": %.2f,\n", ctx_model_test_pct)
	fmt.sbprintf(&jb, "    \"test_gain_points\": %.2f,\n", ctx_test_gain_pts)
	fmt.sbprintf(&jb, "    \"test_left_total\": %d,\n", ctx_st.test_left_total)
	fmt.sbprintf(&jb, "    \"test_left_dict_pct\": %.2f,\n", pct(ctx_st.test_left_dict, ctx_st.test_left_total))
	fmt.sbprintf(&jb, "    \"test_left_model_pct\": %.2f,\n", pct(ctx_st.test_left_model, ctx_st.test_left_total))
	fmt.sbprintf(&jb, "    \"test_right_total\": %d,\n", ctx_st.test_right_total)
	fmt.sbprintf(&jb, "    \"test_right_dict_pct\": %.2f,\n", pct(ctx_st.test_right_dict, ctx_st.test_right_total))
	fmt.sbprintf(&jb, "    \"test_right_model_pct\": %.2f,\n", pct(ctx_st.test_right_model, ctx_st.test_right_total))
	fmt.sbprintf(&jb, "    \"broken_dict_correct\": %d,\n", ctx_st.broken_dict_correct)
	fmt.sbprintf(&jb, "    \"broken_dict_pct\": %.2f,\n", ctx_broken_pct)
	fmt.sbprintf(&jb, "    \"fixed_dict_wrong\": %d,\n", ctx_st.fixed_dict_wrong)
	fmt.sbprintf(&jb, "    \"round1_requests\": %d,\n", ctx_st.round1_requests)
	fmt.sbprintf(&jb, "    \"round1_done\": %d,\n", ctx_st.round1_done)
	fmt.sbprintf(&jb, "    \"round1_deadline\": %d,\n", ctx_st.round1_deadline)
	fmt.sbprintf(&jb, "    \"round1_failed\": %d,\n", ctx_st.round1_failed)
	fmt.sbprintf(&jb, "    \"round2_wanted\": %d,\n", ctx_st.round2_wanted)
	fmt.sbprintf(&jb, "    \"round2_ran\": %d,\n", ctx_st.round2_ran)
	fmt.sbprintf(&jb, "    \"round2_done\": %d,\n", ctx_st.round2_done)
	fmt.sbprintf(&jb, "    \"round2_changed\": %d,\n", ctx_st.round2_changed)
	fmt.sbprintf(&jb, "    \"round2_dropped_time\": %d,\n", ctx_st.round2_dropped_time)
	fmt.sbprintf(&jb, "    \"round2_deadline\": %d,\n", ctx_st.round2_deadline)
	fmt.sbprintf(&jb, "    \"round2_failed\": %d,\n", ctx_st.round2_failed)
	fmt.sbprintf(&jb, "    \"round2_no_cands\": %d,\n", ctx_st.round2_no_cands)
	fmt.sbprintf(&jb, "    \"round2_path_ok_failures\": %d,\n", ctx_st.round2_path_ok_failures)
	fmt.sbprintf(&jb, "    \"optimal_cert_failures\": %d\n", ctx_st.optimal_cert_failures)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"live_vs_classic\": {")
	fmt.sbprintf(&jb, "    \"total\": %d,\n", lc_st.total)
	fmt.sbprintf(&jb, "    \"scored_both\": %d,\n", lc_st.scored_both)
	fmt.sbprintf(&jb, "    \"matched\": %d,\n", lc_st.matched)
	fmt.sbprintf(&jb, "    \"mismatches\": %d,\n", lc_st.mismatches)
	fmt.sbprintf(&jb, "    \"incomplete\": %d,\n", lc_st.incomplete)
	fmt.sbprintf(&jb, "    \"key_failures\": %d,\n", lc_st.key_failures)
	fmt.sbprintf(&jb, "    \"space_failures\": %d,\n", lc_st.space_failures)
	fmt.sbprintf(&jb, "    \"live_requests\": %d,\n", lc_st.live_requests)
	fmt.sbprintf(&jb, "    \"live_scored_ok\": %d,\n", lc_st.live_scored_ok)
	fmt.sbprintf(&jb, "    \"live_scoring_failures\": %d,\n", lc_st.live_scoring_failures)
	fmt.sbprintf(&jb, "    \"classic_requests\": %d,\n", lc_st.classic_requests)
	fmt.sbprintf(&jb, "    \"classic_scored_ok\": %d,\n", lc_st.classic_scored_ok)
	fmt.sbprintf(&jb, "    \"classic_scoring_failures\": %d,\n", lc_st.classic_scoring_failures)
	fmt.sbprintf(&jb, "    \"final_gen_unscored\": %d,\n", lc_st.final_gen_unscored)
	fmt.sbprintf(&jb, "    \"path_ok_failures\": %d\n", lc_st.path_ok_failures)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"typing_stability\": {")
	fmt.sbprintf(&jb, "    \"sentences\": %d,\n", stab_st.sentences)
	fmt.sbprintf(&jb, "    \"total_keys\": %d,\n", stab_st.total_keys)
	fmt.sbprintf(&jb, "    \"model_requests\": %d,\n", stab_st.model_requests)
	fmt.sbprintf(&jb, "    \"model_revisions\": %d,\n", stab_st.model_revisions)
	fmt.sbprintf(&jb, "    \"model_dict_flickers\": %d,\n", stab_st.model_dict_flickers)
	fmt.sbprintf(&jb, "    \"model_bounces\": %d,\n", stab_st.model_bounces)
	fmt.sbprintf(&jb, "    \"model_unsettled_revisits\": %d,\n", stab_st.model_unsettled_revisits)
	fmt.sbprintf(&jb, "    \"settled_changes\": %d,\n", stab_st.settled_changes)
	fmt.sbprintf(&jb, "    \"non_final_chars_shown\": %d,\n", stab_st.non_final_chars_shown)
	fmt.sbprintf(&jb, "    \"non_final_chars_changed\": %d,\n", stab_st.non_final_chars_changed)
	fmt.sbprintf(&jb, "    \"boundary_only_changes\": %d,\n", stab_st.boundary_only_changes)
	fmt.sbprintf(&jb, "    \"non_final_changed_pct\": %.2f,\n", stab_st.non_final_changed_pct)
	fmt.sbprintf(&jb, "    \"reading_mismatches\": %d,\n", stab_st.reading_mismatches)
	fmt.sbprintf(&jb, "    \"path_ok_failures\": %d\n", stab_st.path_ok_failures)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"timing\": {")
	fmt.sbprintf(&jb, "    \"requests_measured\": %d,\n", len(timing.request_ns))
	fmt.sbprintf(&jb, "    \"round1_requests\": %d,\n", len(timing.round1_ns))
	fmt.sbprintf(&jb, "    \"round2_requests\": %d,\n", len(timing.round2_ns))
	fmt.sbprintf(&jb, "    \"round1_done\": %d,\n", timing.round1_done)
	fmt.sbprintf(&jb, "    \"round1_deadline\": %d,\n", timing.round1_deadline)
	fmt.sbprintf(&jb, "    \"round1_failed\": %d,\n", timing.round1_failed)
	fmt.sbprintf(&jb, "    \"round1_cancelled\": %d,\n", timing.round1_cancelled)
	fmt.sbprintf(&jb, "    \"round2_done\": %d,\n", timing.round2_done)
	fmt.sbprintf(&jb, "    \"round2_deadline\": %d,\n", timing.round2_deadline)
	fmt.sbprintf(&jb, "    \"round2_failed\": %d,\n", timing.round2_failed)
	fmt.sbprintf(&jb, "    \"round2_cancelled\": %d,\n", timing.round2_cancelled)
	fmt.sbprintf(&jb, "    \"round2_dropped_time\": %d,\n", timing.round2_dropped_time)
	fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", req_p50_ms)
	fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", req_p95_ms)
	fmt.sbprintf(&jb, "    \"p99_ms\": %.4f,\n", req_p99_ms)
	fmt.sbprintf(&jb, "    \"mean_ms\": %.4f,\n", req_mean_ms)
	fmt.sbprintf(&jb, "    \"ranking_operations_measured\": %d,\n", len(timing.ranking_op_ns))
	fmt.sbprintf(&jb, "    \"ranking_op_p50_ms\": %.4f,\n", op_p50_ms)
	fmt.sbprintf(&jb, "    \"ranking_op_p95_ms\": %.4f,\n", op_p95_ms)
	fmt.sbprintf(&jb, "    \"ranking_op_p99_ms\": %.4f,\n", op_p99_ms)
	fmt.sbprintf(&jb, "    \"ranking_op_mean_ms\": %.4f,\n", op_mean_ms)
	fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", metrics.load_1m)
	fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", metrics.load_5m)
	fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f\n", metrics.load_15m)
	fmt.sbprintln(&jb, "  },")
	if include_extra_sets {
		fmt.sbprintln(&jb, "  \"extra_sets\": {")
		for s in 0 ..< 3 {
			es := extra_stats[s]
			comma := "," if s < 2 else ""
			fmt.sbprintf(&jb, "    \"%s\": {{\n", extra_names[s])
			fmt.sbprintf(&jb, "      \"total\": %d,\n", es.total)
			fmt.sbprintf(&jb, "      \"dict_top1_hits\": %d,\n", es.dict_top1_hits)
			fmt.sbprintf(&jb, "      \"dict_top1_pct\": %.2f,\n", pct(es.dict_top1_hits, es.total))
			fmt.sbprintf(&jb, "      \"model_top1_hits\": %d,\n", es.model_top1_hits)
			fmt.sbprintf(&jb, "      \"model_top1_pct\": %.2f,\n", pct(es.model_top1_hits, es.total))
			fmt.sbprintf(&jb, "      \"tune_total\": %d,\n", es.tune_total)
			fmt.sbprintf(&jb, "      \"tune_model_pct\": %.2f,\n", pct(es.tune_model_hits, es.tune_total))
			fmt.sbprintf(&jb, "      \"test_total\": %d,\n", es.test_total)
			fmt.sbprintf(&jb, "      \"test_model_pct\": %.2f,\n", pct(es.test_model_hits, es.test_total))
			fmt.sbprintf(&jb, "      \"reading_mismatches\": %d,\n", es.reading_mismatches)
			fmt.sbprintf(&jb, "      \"protected_changed\": %d,\n", es.protected_changed)
			fmt.sbprintf(&jb, "      \"path_ok_failures\": %d\n", es.path_ok_failures)
			fmt.sbprintf(&jb, "    }}%s\n", comma)
		}
		fmt.sbprintln(&jb, "  },")
	}
	if measure_120ms {
		fmt.sbprintln(&jb, "  \"spacing_120ms\": {")
		fmt.sbprintf(&jb, "    \"measured\": %v,\n", spacing_st.measured)
		fmt.sbprintf(&jb, "    \"deadline_ms\": %d,\n", spacing_st.deadline_ms)
		fmt.sbprintf(&jb, "    \"requests\": %d,\n", spacing_st.requests)
		fmt.sbprintf(&jb, "    \"within_deadline\": %d,\n", spacing_st.within_deadline)
		fmt.sbprintf(&jb, "    \"deadline_missed\": %d,\n", spacing_st.deadline_missed)
		fmt.sbprintf(&jb, "    \"failed\": %d,\n", spacing_st.failed)
		fmt.sbprintf(&jb, "    \"within_deadline_pct\": %.2f,\n", spacing_st.within_deadline_pct)
		fmt.sbprintf(&jb, "    \"target_95pct\": \"%s\",\n", "met" if (spacing_st.measured && spacing_st.within_deadline_pct >= 95.0) else "missed")
		fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", spacing_st.p50_ms)
		fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", spacing_st.p95_ms)
		fmt.sbprintf(&jb, "    \"p99_ms\": %.4f\n", spacing_st.p99_ms)
		fmt.sbprintln(&jb, "  },")
	}
	fmt.sbprintln(&jb, "  \"memory\": {")
	fmt.sbprintf(&jb, "    \"available\": %v,\n", fp.available)
	fmt.sbprintf(&jb, "    \"phys_footprint_bytes\": %d,\n", fp.phys_footprint_bytes)
	fmt.sbprintf(&jb, "    \"phys_footprint_mb\": %.2f,\n", fp.phys_footprint_mb)
	fmt.sbprintf(&jb, "    \"rss_bytes\": %d,\n", fp.rss_bytes)
	fmt.sbprintf(&jb, "    \"rss_mb\": %.2f\n", fp.rss_mb)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"gates\": {")
	if second_model {
		fmt.sbprintf(&jb, "    \"mozc_second_top1_ge_85\": %v,\n", gate_mozc_85)
		fmt.sbprintf(&jb, "    \"mozc_second_target_87\": \"%s\",\n", "met" if target_mozc_87 else "missed")
	} else {
		fmt.sbprintf(&jb, "    \"mozc_model_top1_ge_79\": %v,\n", gate_mozc_79)
		fmt.sbprintf(&jb, "    \"mozc_model_target_82\": \"%s\",\n", "met" if target_mozc_82 else "missed")
	}
	fmt.sbprintf(&jb, "    \"mozc_broken_target_3\": \"%s\",\n", "met" if target_mozc_broken_3 else "missed")
	fmt.sbprintf(&jb, "    \"context_test_top1_ge_60\": %v,\n", gate_ctx_test_60)
	fmt.sbprintf(&jb, "    \"context_test_target_70\": \"%s\",\n", "met" if target_ctx_test_70 else "missed")
	fmt.sbprintf(&jb, "    \"context_test_gain_ge_15\": %v,\n", gate_ctx_gain_15)
	fmt.sbprintf(&jb, "    \"context_test_gain_target_25\": \"%s\",\n", "met" if target_ctx_gain_25 else "missed")
	fmt.sbprintf(&jb, "    \"zero_reading_mismatch\": %v,\n", gate_zero_reading)
	fmt.sbprintf(&jb, "    \"zero_protected_changed\": %v,\n", gate_zero_prot)
	fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", gate_zero_path_ok)
	fmt.sbprintf(&jb, "    \"zero_feasible_failures\": %v,\n", gate_zero_feas)
	fmt.sbprintf(&jb, "    \"zero_optimal_cert_failures\": %v,\n", gate_zero_opt_cert)
	fmt.sbprintf(&jb, "    \"live_classic_all_match\": %v,\n", gate_live_classic)
	fmt.sbprintf(&jb, "    \"no_model_oscillation\": %v,\n", gate_no_osc)
	fmt.sbprintf(&jb, "    \"model_req_p50_le_20ms\": %v,\n", gate_req_p50)
	fmt.sbprintf(&jb, "    \"model_req_p50_target_8ms\": \"%s\",\n", "met" if target_req_p50 else "missed")
	fmt.sbprintf(&jb, "    \"model_req_p95_target_25ms\": \"%s\",\n", "met" if target_req_p95 else "missed")
	fmt.sbprintf(&jb, "    \"ranking_op_p50_le_20ms\": %v,\n", gate_ranking_op_p50)
	fmt.sbprintf(&jb, "    \"footprint_le_160mb\": %v,\n", gate_footprint)
	fmt.sbprintf(&jb, "    \"footprint_target_110mb\": \"%s\",\n", footprint_target_label(fp))
	fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_gates_pass)
	fmt.sbprintln(&jb, "  }")
	fmt.sbprintln(&jb, "}")

	json_str := strings.to_string(jb)
	if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
		fmt.eprintf("failed to write %s: %v\n", out_path, werr)
		os.exit(1)
	}

	// 9. Print human-readable summary.
	summary_labels := format_context_summary_labels(
		second_model,
		gate_mozc_79, target_mozc_82, gate_mozc_85, target_mozc_87,
		len(timing.request_ns), len(timing.round1_ns), len(timing.round2_ns),
		timing.round1_deadline, timing.round1_failed, timing.round2_deadline, timing.round2_failed, timing.round2_dropped_time,
		req_p50_ms, req_p95_ms, req_p99_ms,
		gate_req_p50, target_req_p50, target_req_p95,
		len(timing.ranking_op_ns),
		op_p50_ms, op_p95_ms, op_p99_ms, op_mean_ms,
		gate_ranking_op_p50,
		metrics,
		fp,
	)
	defer destroy_context_summary_labels(&summary_labels)

	fmt.printf("dataset_mode: %s (model_role=%s)\n", dataset_mode, model_role)
	fmt.printf("model: %s (backend=%s, context_range=%s, deadline=%d ms, lm_w=%d, dict_w=%d, ctx_w=%d, use_ctx=%v, name_margin=%d)\n",
		minfo.name, minfo.backend, cr_label, deadline_ms, params.lm_weight, params.dict_weight, params.context_dict_weight, params.use_context_weight, params.name_margin)
	fmt.printf("mozc (%d rows): dict=%.2f%% (%d/%d) -> model=%.2f%% (%d/%d, tune=%.2f%%, test=%.2f%%) %s\n",
		mozc_st.total, mozc_dict_pct, mozc_st.dict_top1_hits, mozc_st.total,
		mozc_model_pct, mozc_st.model_top1_hits, mozc_st.total,
		pct(mozc_st.tune_model_hits, mozc_st.tune_total),
		pct(mozc_st.test_model_hits, mozc_st.test_total),
		summary_labels.mozc_tag)
	fmt.printf("  mozc broken=%d/%d (%.2f%%, target <=3%%: %s) fixed=%d r1: reqs=%d done=%d deadline=%d failed=%d; r2: wanted=%d ran=%d done=%d changed=%d dropped_time=%d deadline=%d failed=%d path_ok_err=%d\n",
		mozc_st.broken_dict_correct, mozc_st.dict_top1_hits, mozc_broken_pct,
		"met" if target_mozc_broken_3 else "missed",
		mozc_st.fixed_dict_wrong,
		mozc_st.round1_requests, mozc_st.round1_done, mozc_st.round1_deadline, mozc_st.round1_failed,
		mozc_st.round2_wanted, mozc_st.round2_ran, mozc_st.round2_done, mozc_st.round2_changed,
		mozc_st.round2_dropped_time, mozc_st.round2_deadline, mozc_st.round2_failed, mozc_st.round2_path_ok_failures)
	fmt.printf("context (%d cases, %d pairs; left=%d, right=%d): dict=%.2f%% -> model=%.2f%% (tune: dict=%.2f%% -> model=%.2f%%; test: dict=%.2f%% -> model=%.2f%%, gain=+%.2f pts)\n",
		ctx_st.total, ctx_st.pairs, ctx_st.left_total, ctx_st.right_total,
		ctx_dict_all_pct, ctx_model_all_pct,
		ctx_dict_tune_pct, ctx_model_tune_pct,
		ctx_dict_test_pct, ctx_model_test_pct, ctx_test_gain_pts)
	fmt.printf("  context test gates: top1>=60%%: %s (target>=70%%: %s), gain>=15pts: %s (target>=25pts: %s)\n",
		"PASS" if gate_ctx_test_60 else "FAIL", "met" if target_ctx_test_70 else "missed",
		"PASS" if gate_ctx_gain_15 else "FAIL", "met" if target_ctx_gain_25 else "missed")
	fmt.printf("  context test split: left=%.2f%%->%.2f%% (%d), right=%.2f%%->%.2f%% (%d); broken=%d/%d (%.2f%%) r1: reqs=%d done=%d deadline=%d failed=%d; r2: wanted=%d ran=%d done=%d changed=%d dropped_time=%d deadline=%d failed=%d path_ok_err=%d\n",
		pct(ctx_st.test_left_dict, ctx_st.test_left_total), pct(ctx_st.test_left_model, ctx_st.test_left_total), ctx_st.test_left_total,
		pct(ctx_st.test_right_dict, ctx_st.test_right_total), pct(ctx_st.test_right_model, ctx_st.test_right_total), ctx_st.test_right_total,
		ctx_st.broken_dict_correct, ctx_st.dict_top1_hits, ctx_broken_pct,
		ctx_st.round1_requests, ctx_st.round1_done, ctx_st.round1_deadline, ctx_st.round1_failed,
		ctx_st.round2_wanted, ctx_st.round2_ran, ctx_st.round2_done, ctx_st.round2_changed,
		ctx_st.round2_dropped_time, ctx_st.round2_deadline, ctx_st.round2_failed, ctx_st.round2_path_ok_failures)
	fmt.printf("live vs classic (eval/context.tsv): %d/%d matched (scored_both=%d mismatches=%d incomplete=%d live_ok=%d/%d classic_ok=%d/%d key_err=%d space_err=%d final_unscored=%d: %s)\n",
		lc_st.matched, lc_st.total, lc_st.scored_both, lc_st.mismatches, lc_st.incomplete,
		lc_st.live_scored_ok, lc_st.live_requests, lc_st.classic_scored_ok, lc_st.classic_requests,
		lc_st.key_failures, lc_st.space_failures, lc_st.final_gen_unscored,
		"PASS" if gate_live_classic else "FAIL")
	fmt.printf("typing stability (%d sentences, %d keys, %d model reqs): revisions=%d dict_flickers=%d bounces=%d unsettled_revisits=%d settled_changes=%d non_final_changed=%.2f%% (%s)\n",
		stab_st.sentences, stab_st.total_keys, stab_st.model_requests,
		stab_st.model_revisions, stab_st.model_dict_flickers, stab_st.model_bounces,
		stab_st.model_unsettled_revisits, stab_st.settled_changes, stab_st.non_final_changed_pct,
		"PASS" if gate_no_osc else "FAIL")
	fmt.printf("invariants: reading_err=%d prot_err=%d path_ok_err=%d feas_err=%d opt_cert_err=%d\n",
		total_reading_err, total_prot_err, total_path_ok_err, total_feas_err, total_opt_cert_err)
	if measure_120ms {
		fmt.printf("spacing 120ms (%d reqs, deadline=%d ms): within_deadline=%d/%d (%.2f%%, target >=95%%: %s) p50=%.3f ms p95=%.3f ms p99=%.3f ms\n",
			spacing_st.requests, spacing_st.deadline_ms, spacing_st.within_deadline, spacing_st.requests,
			spacing_st.within_deadline_pct, "met" if (spacing_st.measured && spacing_st.within_deadline_pct >= 95.0) else "missed",
			spacing_st.p50_ms, spacing_st.p95_ms, spacing_st.p99_ms)
	}
	fmt.println(summary_labels.req_timing_line)
	fmt.println(summary_labels.op_timing_line)
	fmt.println(summary_labels.memory_line)
	fmt.printf("report written: %s\n", out_path)

	if !all_gates_pass {
		os.exit(1)
	}
}

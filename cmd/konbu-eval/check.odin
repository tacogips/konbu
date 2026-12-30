package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:correct"
import "konbu:core/dict"
import "konbu:core/text"
import "konbu:dictfile"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

Correct_Row :: struct {
	id:      string,
	text:    string,
	chars:   int,
	is_test: bool,
}

Planted_Error :: struct {
	rune_start: int,
	byte_start: u32,
	byte_end:   u32,
	original:   string,
	expected:   string,
}

Planted_Row :: struct {
	id:      string,
	text:    string,
	is_test: bool,
	errors:  [dynamic]Planted_Error,
}

Correct_Eval_Stats :: struct {
	expected_rows:         int,
	expected_tune_rows:    int,
	expected_test_rows:    int,
	expected_chars:        int,
	expected_tune_chars:   int,
	expected_test_chars:   int,
	rows:                  int,
	row_errors:            int,
	rows_cut:              int,
	rows_incomplete:       int,
	chars:                 int,
	false_alarms:          int,
	auto_corrections:      int,
	tune_rows:             int,
	tune_chars:            int,
	tune_false_alarms:     int,
	tune_auto_corrections: int,
	test_rows:             int,
	test_chars:            int,
	test_false_alarms:     int,
	test_auto_corrections: int,
	parts_total:           u32,
	parts_checked:         u32,
	parts_partial:         u32,
	parts_failed:          u32,
	parts_skipped_tokens:  u32,
	batches_built:         u32,
	batches_done:          u32,
	batches_failed:        u32,
	alts_dropped_cap:      u32,
}

Planted_Eval_Stats :: struct {
	expected_rows:        int,
	expected_tune_rows:   int,
	expected_test_rows:   int,
	expected_errors:      int,
	expected_tune_errors: int,
	expected_test_errors: int,
	expected_multi_rows:  int,
	rows:                 int,
	row_errors:           int,
	rows_cut:             int,
	rows_incomplete:      int,
	errors:               int,
	suggested_hits:       int,
	auto_hits:            int,
	alt_hits:             int,
	extra_false_alarms:   int,
	multi_rows:           int,
	multi_rows_all_hit:   int,
	multi_rows_any_hit:   int,
	tune_rows:            int,
	tune_errors:          int,
	tune_suggested:       int,
	tune_auto:            int,
	test_rows:            int,
	test_errors:          int,
	test_suggested:       int,
	test_auto:            int,
	parts_total:          u32,
	parts_checked:        u32,
	parts_partial:        u32,
	parts_failed:         u32,
	parts_skipped_tokens: u32,
	batches_built:        u32,
	batches_done:         u32,
	batches_failed:       u32,
	alts_dropped_cap:     u32,
}

EMOJI_SCENARIO_TEXT        :: "😀🎉貴重な機械を逃した𠀋。"
EMOJI_EXPECTED_ORIGINAL    :: "機械"
EMOJI_EXPECTED_PROPOSAL    :: "機会"
EMOJI_EXPECTED_BYTE_START  :: u32(17)
EMOJI_EXPECTED_BYTE_END    :: u32(23)
EMOJI_EXPECTED_UTF16_START :: u32(7)
EMOJI_EXPECTED_UTF16_LEN   :: u32(2)

@(private)
init_expected_correct_stats :: proc(rows: []Correct_Row) -> Correct_Eval_Stats {
	st := Correct_Eval_Stats{expected_rows = len(rows)}
	for row in rows {
		st.expected_chars += row.chars
		if row.is_test {
			st.expected_test_rows += 1
			st.expected_test_chars += row.chars
		} else {
			st.expected_tune_rows += 1
			st.expected_tune_chars += row.chars
		}
	}
	return st
}

@(private)
init_expected_planted_stats :: proc(rows: []Planted_Row) -> Planted_Eval_Stats {
	st := Planted_Eval_Stats{expected_rows = len(rows)}
	for row in rows {
		ne := len(row.errors)
		st.expected_errors += ne
		if ne >= 2 {
			st.expected_multi_rows += 1
		}
		if row.is_test {
			st.expected_test_rows += 1
			st.expected_test_errors += ne
		} else {
			st.expected_tune_rows += 1
			st.expected_tune_errors += ne
		}
	}
	return st
}

@(private)
correct_set_complete :: proc(cs: Correct_Eval_Stats, only_tune: bool, canonical_corpus: bool = false) -> bool {
	if cs.row_errors != 0 || cs.rows_cut != 0 || cs.rows_incomplete != 0 {
		return false
	}
	if cs.batches_built == 0 || cs.batches_done != cs.batches_built || cs.batches_failed != 0 {
		return false
	}
	if cs.parts_total == 0 || cs.parts_checked != cs.parts_total ||
	   cs.parts_partial != 0 || cs.parts_failed != 0 || cs.parts_skipped_tokens != 0 {
		return false
	}
	if cs.alts_dropped_cap != 0 {
		return false
	}
	if only_tune {
		if cs.rows != cs.expected_tune_rows || cs.tune_rows != cs.expected_tune_rows ||
		   cs.tune_rows <= 0 || cs.test_rows != 0 || cs.tune_chars != cs.expected_tune_chars {
			return false
		}
	} else {
		if cs.rows != cs.expected_rows || cs.tune_rows != cs.expected_tune_rows ||
		   cs.test_rows != cs.expected_test_rows || cs.chars != cs.expected_chars ||
		   cs.tune_rows <= 0 || cs.test_rows <= 0 {
			return false
		}
		if canonical_corpus {
			if cs.expected_rows < 80 || cs.expected_chars < 2000 ||
			   cs.expected_tune_chars < 1000 || cs.expected_test_chars < 1000 {
				return false
			}
		}
	}
	return true
}

@(private)
planted_set_complete :: proc(ps: Planted_Eval_Stats, only_tune: bool, canonical_corpus: bool = false) -> bool {
	if ps.row_errors != 0 || ps.rows_cut != 0 || ps.rows_incomplete != 0 {
		return false
	}
	if ps.batches_built == 0 || ps.batches_done != ps.batches_built || ps.batches_failed != 0 {
		return false
	}
	if ps.parts_total == 0 || ps.parts_checked != ps.parts_total ||
	   ps.parts_partial != 0 || ps.parts_failed != 0 || ps.parts_skipped_tokens != 0 {
		return false
	}
	if ps.alts_dropped_cap != 0 {
		return false
	}
	if only_tune {
		if ps.rows != ps.expected_tune_rows || ps.tune_rows != ps.expected_tune_rows ||
		   ps.tune_rows <= 0 || ps.test_rows != 0 || ps.tune_errors != ps.expected_tune_errors {
			return false
		}
	} else {
		if ps.rows != ps.expected_rows || ps.tune_rows != ps.expected_tune_rows ||
		   ps.test_rows != ps.expected_test_rows || ps.errors != ps.expected_errors ||
		   ps.tune_errors <= 0 || ps.test_errors <= 0 {
			return false
		}
		if canonical_corpus {
			if ps.expected_rows < 50 || ps.expected_errors < 60 ||
			   ps.expected_multi_rows < 10 || ps.expected_tune_errors < 25 || ps.expected_test_errors < 25 {
				return false
			}
		}
	}
	return true
}

@(private = "file")
rune_to_byte_offset :: proc(s: string, rune_idx: int) -> (u32, bool) {
	if rune_idx < 0 {
		return 0, false
	}
	r_cur := 0
	pos := 0
	for pos < len(s) && r_cur < rune_idx {
		_, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 {
			return 0, false
		}
		pos += w
		r_cur += 1
	}
	if r_cur != rune_idx {
		return 0, false
	}
	return u32(pos), true
}

@(private)
load_correct_tsv :: proc(
	path: string,
	expected_rows: int = 0,
	diag: ^Tsv_Load_Diagnostic = nil,
) -> ([dynamic]Correct_Row, []u8, bool) {
	set_tsv_diag(diag, .None, path, 0)
	rows := make([dynamic]Correct_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
		set_tsv_diag(diag, .Read_Failed, path, 0)
		delete(rows)
		return nil, nil, false
	}
	content := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&content) {
		lineno += 1
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			continue
		}
		tab := strings.index_byte(line, '\t')
		if tab <= 0 || tab + 1 >= len(line) {
			fmt.eprintf("%s:%d: expected 2 tab-separated columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		id := line[:tab]
		txt := line[tab + 1:]
		if strings.index_byte(txt, '\t') >= 0 {
			fmt.eprintf("%s:%d: too many columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		if len(strings.trim_space(id)) == 0 || len(strings.trim_space(txt)) == 0 {
			fmt.eprintf("%s:%d: empty column in row\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		h := dict.key_hash(transmute([]u8)id)
		_, _ = append(&rows, Correct_Row{
			id      = id,
			text    = txt,
			chars   = utf8.rune_count_in_string(txt),
			is_test = (h & 1) != 0,
		})
	}
	if len(rows) == 0 {
		fmt.eprintf("%s:%d: empty evaluation dataset (0 rows)\n", path, lineno)
		set_tsv_diag(diag, .Empty_Set, path, lineno, expected_rows, 0)
		delete(rows)
		delete(data)
		return nil, nil, false
	}
	if expected_rows > 0 && len(rows) != expected_rows {
		fmt.eprintf("%s:%d: expected %d rows, got %d\n", path, lineno, expected_rows, len(rows))
		set_tsv_diag(diag, .Row_Count_Mismatch, path, lineno, expected_rows, len(rows))
		delete(rows)
		delete(data)
		return nil, nil, false
	}
	return rows, data, true
}

@(private)
free_planted_rows :: proc(rows: ^[dynamic]Planted_Row) {
	for &r in rows^ {
		delete(r.errors)
	}
	delete(rows^)
}

@(private)
load_planted_tsv :: proc(
	path: string,
	expected_rows: int = 0,
	diag: ^Tsv_Load_Diagnostic = nil,
) -> ([dynamic]Planted_Row, []u8, bool) {
	set_tsv_diag(diag, .None, path, 0)
	rows := make([dynamic]Planted_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
		set_tsv_diag(diag, .Read_Failed, path, 0)
		delete(rows)
		return nil, nil, false
	}
	content := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&content) {
		lineno += 1
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			continue
		}
		tab1 := strings.index_byte(line, '\t')
		if tab1 <= 0 {
			fmt.eprintf("%s:%d: expected 3 tab-separated columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			free_planted_rows(&rows)
			delete(data)
			return nil, nil, false
		}
		rest1 := line[tab1 + 1:]
		tab2 := strings.index_byte(rest1, '\t')
		if tab2 <= 0 || tab2 + 1 >= len(rest1) {
			fmt.eprintf("%s:%d: expected 3 tab-separated columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			free_planted_rows(&rows)
			delete(data)
			return nil, nil, false
		}
		id := line[:tab1]
		txt := rest1[:tab2]
		errs_str := rest1[tab2 + 1:]
		if strings.index_byte(errs_str, '\t') >= 0 {
			fmt.eprintf("%s:%d: too many columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			free_planted_rows(&rows)
			delete(data)
			return nil, nil, false
		}
		if len(strings.trim_space(id)) == 0 || len(strings.trim_space(txt)) == 0 || len(strings.trim_space(errs_str)) == 0 {
			fmt.eprintf("%s:%d: empty column in row\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			free_planted_rows(&rows)
			delete(data)
			return nil, nil, false
		}

		row := Planted_Row{
			id      = id,
			text    = txt,
			is_test = (dict.key_hash(transmute([]u8)id) & 1) != 0,
			errors  = make([dynamic]Planted_Error),
		}
		rem := errs_str
		for len(rem) > 0 {
			semi := strings.index_byte(rem, ';')
			item := rem if semi < 0 else rem[:semi]
			rem = "" if semi < 0 else rem[semi + 1:]

			colon := strings.index_byte(item, ':')
			arrow := strings.index(item, "->")
			if colon <= 0 || arrow <= colon + 1 || arrow + 2 >= len(item) {
				fmt.eprintf("%s:%d: malformed error spec %s\n", path, lineno, item)
				set_tsv_diag(diag, .Malformed_Row, path, lineno)
				delete(row.errors)
				free_planted_rows(&rows)
				delete(data)
				return nil, nil, false
			}
			r_start, rok := strconv.parse_int(item[:colon])
			orig := item[colon + 1 : arrow]
			exp := item[arrow + 2:]
			b0, bok := rune_to_byte_offset(txt, r_start)
			b1 := b0 + u32(len(orig))
			if !rok || !bok || int(b1) > len(txt) || txt[b0:b1] != orig || orig == exp {
				fmt.eprintf("%s:%d: error span mismatch for %s in %s\n", path, lineno, item, txt)
				set_tsv_diag(diag, .Malformed_Row, path, lineno)
				delete(row.errors)
				free_planted_rows(&rows)
				delete(data)
				return nil, nil, false
			}
			_, _ = append(&row.errors, Planted_Error{
				rune_start = r_start,
				byte_start = b0,
				byte_end   = b1,
				original   = orig,
				expected   = exp,
			})
		}
		_, _ = append(&rows, row)
	}
	if len(rows) == 0 {
		fmt.eprintf("%s:%d: empty evaluation dataset (0 rows)\n", path, lineno)
		set_tsv_diag(diag, .Empty_Set, path, lineno, expected_rows, 0)
		free_planted_rows(&rows)
		delete(data)
		return nil, nil, false
	}
	if expected_rows > 0 && len(rows) != expected_rows {
		fmt.eprintf("%s:%d: expected %d rows, got %d\n", path, lineno, expected_rows, len(rows))
		set_tsv_diag(diag, .Row_Count_Mismatch, path, lineno, expected_rows, len(rows))
		free_planted_rows(&rows)
		delete(data)
		return nil, nil, false
	}
	return rows, data, true
}

// True iff applying `replacement` over `[f_b0, f_b1)` produces the exact same text over the
// covering union span as applying `pe.expected` over `[pe.byte_start, pe.byte_end)`.
@(private)
replacement_matches_planted :: proc(
	src: string,
	f_b0: u32,
	f_b1: u32,
	replacement: string,
	pe: Planted_Error,
) -> bool {
	if f_b0 >= pe.byte_end || pe.byte_start >= f_b1 {
		return false
	}
	u0 := min(f_b0, pe.byte_start)
	u1 := max(f_b1, pe.byte_end)
	if int(u1) > len(src) {
		return false
	}

	b_got: strings.Builder
	strings.builder_init(&b_got)
	defer strings.builder_destroy(&b_got)
	strings.write_string(&b_got, src[u0:f_b0])
	strings.write_string(&b_got, replacement)
	strings.write_string(&b_got, src[f_b1:u1])

	b_exp: strings.Builder
	strings.builder_init(&b_exp)
	defer strings.builder_destroy(&b_exp)
	strings.write_string(&b_exp, src[u0:pe.byte_start])
	strings.write_string(&b_exp, pe.expected)
	strings.write_string(&b_exp, src[pe.byte_end:u1])

	return strings.to_string(b_got) == strings.to_string(b_exp)
}

@(private)
per_1k :: proc(count: int, chars: int) -> f64 {
	if chars <= 0 {
		return 0.0
	}
	return (f64(count) * 1000.0) / f64(chars)
}

@(private = "file")
Timed_Check_Adapter :: struct {
	inner:        model.Adapter,
	inner_handle: model.Handle,
	request_ns:   [dynamic]i64,
}

@(private = "file")
timed_check_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name = "timed-check",
		info = proc(h: model.Handle) -> model.Info {
			tc := (^Timed_Check_Adapter)(h)
			return tc.inner.info(tc.inner_handle)
		},
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			tc := (^Timed_Check_Adapter)(h)
			t0 := time.tick_now()
			st := tc.inner.score(tc.inner_handle, r, cancel, out)
			dt := time.tick_since(t0)
			_, _ = append(&tc.request_ns, time.duration_nanoseconds(dt))
			return st
		},
	}
}

@(private)
evaluate_correct_set :: proc(
	v: dictfile.View,
	adp: model.Adapter,
	handle: model.Handle,
	rows: []Correct_Row,
	thr: correct.Thresholds,
	only_tune: bool,
	verbose: bool,
	context_range: model.Context_Range = {},
) -> Correct_Eval_Stats {
	st := init_expected_correct_stats(rows)
	for row in rows {
		if only_tune && row.is_test {
			continue
		}
		res, err := correct.run_sync(v, adp, handle, row.text, "", "", thr, false, context.allocator, context_range)
		defer correct.free_result(&res)
		if err != .None {
			st.row_errors += 1
			continue
		}
		tally_correct_findings(&st, row, res.stats, res.findings, thr, verbose)
	}
	return st
}

@(private)
evaluate_planted_set :: proc(
	v: dictfile.View,
	adp: model.Adapter,
	handle: model.Handle,
	rows: []Planted_Row,
	thr: correct.Thresholds,
	only_tune: bool,
	verbose: bool,
	context_range: model.Context_Range = {},
) -> Planted_Eval_Stats {
	st := init_expected_planted_stats(rows)
	for row in rows {
		if only_tune && row.is_test {
			continue
		}
		res, err := correct.run_sync(v, adp, handle, row.text, "", "", thr, false, context.allocator, context_range)
		defer correct.free_result(&res)
		if err != .None {
			st.row_errors += 1
			continue
		}
		tally_planted_findings(&st, row, res.stats, res.findings, verbose)
	}
	return st
}

// Build an exact 2,000-rune Japanese text from `eval/correct.tsv` sentences for timing (design 16).
@(private)
build_2000_char_doc :: proc(rows: []Correct_Row, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	defer strings.builder_destroy(&b)

	runes_written := 0
	for idx := 0; runes_written < correct.MAX_SELECTION_RUNES && len(rows) > 0; idx += 1 {
		txt := rows[idx % len(rows)].text
		for r in txt {
			if runes_written >= correct.MAX_SELECTION_RUNES {
				break
			}
			strings.write_rune(&b, r)
			runes_written += 1
		}
	}
	out, _ := strings.clone(strings.to_string(b), allocator)
	return out
}

Check_Eval_Summary :: struct {
	cs:                    Correct_Eval_Stats,
	ps:                    Planted_Eval_Stats,
	context_range:         model.Context_Range,
	requests_measured:     int,
	req_p50_ms:            f64,
	req_p95_ms:            f64,
	req_p99_ms:            f64,
	req_mean_ms:           f64,
	doc2k_runes:           int,
	doc2k_stats:           correct.Check_Stats,
	doc2k_findings:        int,
	doc2k_ms:              f64,
	gate_correct_complete: bool,
	gate_planted_complete: bool,
	gate_completeness:     bool,
	doc2k_ok:              bool,
	no_model_ok:           bool,
	over_token_ok:         bool,
	emoji_ok:              bool,
	emoji_findings:        int,
	gate_fa_test:          bool,
	gate_fa_all:           bool,
	target_fa_test:        bool,
	target_fa_all:         bool,
	gate_auto_zero:        bool,
	gate_planted_test:     bool,
	gate_planted_all:      bool,
	target_planted_test:   bool,
	target_planted_all:    bool,
	target_2k_5s:          bool,
	all_gates_pass:        bool,
}

@(private)
evaluate_check_all :: proc(
	v: dictfile.View,
	adp: model.Adapter,
	handle: model.Handle,
	c_rows: []Correct_Row,
	p_rows: []Planted_Row,
	thr: correct.Thresholds,
	verbose: bool,
	canonical_corpus: bool = false,
	context_range: model.Context_Range = {},
) -> Check_Eval_Summary {
	tc := Timed_Check_Adapter{
		inner        = adp,
		inner_handle = handle,
		request_ns   = make([dynamic]i64, 0, 512),
	}
	defer delete(tc.request_ns)
	t_adp := timed_check_adapter()
	t_handle := model.Handle(&tc)

	cs := evaluate_correct_set(v, t_adp, t_handle, c_rows, thr, false, verbose, context_range)
	ps := evaluate_planted_set(v, t_adp, t_handle, p_rows, thr, false, verbose, context_range)
	req_p50, req_p95, req_p99, req_mean := percentiles_ms(tc.request_ns[:])

	// 2. Benchmark 2,000-character document check with real dict and model (design 16, LE1).
	doc2k := build_2000_char_doc(c_rows)
	defer delete(doc2k)
	doc2k_runes := utf8.rune_count_in_string(doc2k)
	t2k_0 := time.tick_now()
	res2k, err2k := correct.run_sync(v, adp, handle, doc2k, "", "", thr, true, context.allocator, context_range)
	doc2k_ms := f64(time.duration_nanoseconds(time.tick_since(t2k_0))) / 1e6
	defer correct.free_result(&res2k)
	doc2k_ok := (err2k == .None &&
		doc2k_runes == correct.MAX_SELECTION_RUNES &&
		!res2k.stats.cut &&
		!correct.check_is_incomplete(res2k.stats) &&
		res2k.stats.batches_built > 0 &&
		res2k.stats.batches_done == res2k.stats.batches_built &&
		res2k.stats.batches_failed == 0 &&
		res2k.stats.parts_total > 0 &&
		res2k.stats.parts_checked == res2k.stats.parts_total &&
		res2k.stats.parts_partial == 0 &&
		res2k.stats.parts_failed == 0 &&
		res2k.stats.parts_skipped_tokens == 0)

	// 3. Special scenarios: no-model, over-token-limit, and deterministic emoji/non-BMP finding (LE1).
	no_model_res, no_model_err := correct.run_sync(v, model.Adapter{}, nil, "貴重な機械を逃さない。")
	defer correct.free_result(&no_model_res)
	no_model_ok := (no_model_err == .No_Model &&
		no_model_res.stats.no_model &&
		len(no_model_res.findings) == 0 &&
		no_model_res.stats.batches_built == 0)

	long_b: strings.Builder
	strings.builder_init(&long_b)
	defer strings.builder_destroy(&long_b)
	for _ in 0 ..< 25 {
		strings.write_string(&long_b, "今日の会議資料")
	}
	strings.write_string(&long_b, "。貴重な機械を逃した。")
	long_res, long_err := correct.run_sync(v, adp, handle, strings.to_string(long_b), "", "", thr, false)
	defer correct.free_result(&long_res)
	over_token_ok := (long_err == .None &&
		long_res.stats.parts_total == 2 &&
		long_res.stats.parts_skipped_tokens == 1 &&
		long_res.stats.parts_checked == 1 &&
		long_res.stats.parts_partial == 0 &&
		long_res.stats.parts_failed == 0 &&
		long_res.stats.batches_built > 0 &&
		long_res.stats.batches_done == long_res.stats.batches_built &&
		long_res.stats.batches_failed == 0)

	emoji_sel := EMOJI_SCENARIO_TEXT
	emoji_res, emoji_err := correct.run_sync(v, adp, handle, emoji_sel, "", "", thr, false)
	defer correct.free_result(&emoji_res)
	emoji_ok := (emoji_err == .None &&
		!correct.check_is_incomplete(emoji_res.stats) &&
		emoji_res.stats.batches_built > 0 &&
		emoji_res.stats.batches_done == emoji_res.stats.batches_built &&
		emoji_res.stats.batches_failed == 0 &&
		emoji_res.stats.skipped_chars >= 3 &&
		len(emoji_res.findings) >= 1)
	emoji_matched_target := false
	emoji_raw := transmute([]u8)emoji_sel
	for f in emoji_res.findings {
		exp_u16_s := text.utf16_of_byte(emoji_raw, f.byte_start)
		exp_u16_e := text.utf16_of_byte(emoji_raw, f.byte_end)
		if f.utf16_start != exp_u16_s || f.utf16_len != (exp_u16_e - exp_u16_s) ||
		   emoji_sel[f.byte_start:f.byte_end] != f.original {
			emoji_ok = false
		}
		if f.original == EMOJI_EXPECTED_ORIGINAL &&
		   f.proposal == EMOJI_EXPECTED_PROPOSAL &&
		   f.byte_start == EMOJI_EXPECTED_BYTE_START &&
		   f.byte_end == EMOJI_EXPECTED_BYTE_END &&
		   f.utf16_start == EMOJI_EXPECTED_UTF16_START &&
		   f.utf16_len == EMOJI_EXPECTED_UTF16_LEN {
			emoji_matched_target = true
		}
	}
	if !emoji_matched_target {
		emoji_ok = false
	}

	// 4. Independent evaluation-completeness gate + quality gates and targets (design 16, LE1).
	gate_correct_complete := correct_set_complete(cs, false, canonical_corpus)
	gate_planted_complete := planted_set_complete(ps, false, canonical_corpus)
	gate_completeness := gate_correct_complete && gate_planted_complete && doc2k_ok

	fa_all_per_1k := per_1k(cs.false_alarms, cs.chars)
	fa_test_per_1k := per_1k(cs.test_false_alarms, cs.test_chars)
	planted_all_pct := pct(ps.suggested_hits, ps.errors)
	planted_test_pct := pct(ps.test_suggested, ps.test_errors)

	gate_fa_test := gate_correct_complete && fa_test_per_1k <= 2.0
	gate_fa_all := gate_correct_complete && fa_all_per_1k <= 2.0
	target_fa_test := gate_correct_complete && fa_test_per_1k <= 1.0
	target_fa_all := gate_correct_complete && fa_all_per_1k <= 1.0
	gate_auto_zero := gate_correct_complete && cs.auto_corrections == 0
	gate_planted_test := gate_planted_complete && planted_test_pct >= 40.0
	gate_planted_all := gate_planted_complete && planted_all_pct >= 40.0
	target_planted_test := gate_planted_complete && planted_test_pct >= 60.0
	target_planted_all := gate_planted_complete && planted_all_pct >= 60.0
	target_2k_5s := doc2k_ok && doc2k_ms <= 5000.0

	all_gates_pass := gate_completeness &&
		gate_fa_test && gate_fa_all && gate_auto_zero &&
		gate_planted_test && gate_planted_all &&
		no_model_ok && over_token_ok && emoji_ok

	return Check_Eval_Summary{
		cs                    = cs,
		ps                    = ps,
		context_range         = context_range,
		requests_measured     = len(tc.request_ns),
		req_p50_ms            = req_p50,
		req_p95_ms            = req_p95,
		req_p99_ms            = req_p99,
		req_mean_ms           = req_mean,
		doc2k_runes           = doc2k_runes,
		doc2k_stats           = res2k.stats,
		doc2k_findings        = len(res2k.findings),
		doc2k_ms              = doc2k_ms,
		gate_correct_complete = gate_correct_complete,
		gate_planted_complete = gate_planted_complete,
		gate_completeness     = gate_completeness,
		doc2k_ok              = doc2k_ok,
		no_model_ok           = no_model_ok,
		over_token_ok         = over_token_ok,
		emoji_ok              = emoji_ok,
		emoji_findings        = len(emoji_res.findings),
		gate_fa_test          = gate_fa_test,
		gate_fa_all           = gate_fa_all,
		target_fa_test        = target_fa_test,
		target_fa_all         = target_fa_all,
		gate_auto_zero        = gate_auto_zero,
		gate_planted_test     = gate_planted_test,
		gate_planted_all      = gate_planted_all,
		target_planted_test   = target_planted_test,
		target_planted_all    = target_planted_all,
		target_2k_5s          = target_2k_5s,
		all_gates_pass        = all_gates_pass,
	}
}

@(private)
run_check_eval_with_adapter :: proc(
	v: dictfile.View,
	adp: model.Adapter,
	handle: model.Handle,
	dict_path: string,
	c_rows: []Correct_Row,
	p_rows: []Planted_Row,
	out_path: string,
	thr: correct.Thresholds,
	tune_sweep: bool,
	verbose: bool,
	canonical_corpus: bool,
	context_range: model.Context_Range = {},
	tune_only: bool = false,
) -> int {
	minfo := adp.info(handle)
	cr_buf: [16]u8
	cr_label := format_context_range_label(context_range, cr_buf[:])

	// Tune-only mode (NEVER evaluates test rows; used for S08c context_range comparison).
	if tune_only {
		tc := Timed_Check_Adapter{
			inner        = adp,
			inner_handle = handle,
			request_ns   = make([dynamic]i64, 0, 512),
		}
		defer delete(tc.request_ns)
		t_adp := timed_check_adapter()
		t_handle := model.Handle(&tc)

		cs := evaluate_correct_set(v, t_adp, t_handle, c_rows, thr, true, verbose, context_range)
		ps := evaluate_planted_set(v, t_adp, t_handle, p_rows, thr, true, verbose, context_range)
		c_ok := correct_set_complete(cs, true, false)
		p_ok := planted_set_complete(ps, true, false)
		req_p50, req_p95, req_p99, req_mean := percentiles_ms(tc.request_ns[:])
		metrics := read_process_metrics()

		fmt.printf(
			"TUNE ONLY context_range=%s model=%s backend=%s\n",
			cr_label, minfo.name, minfo.backend,
		)
		fmt.printf(
			"  correct_tune: %d/%d chars (%.3f/1k; auto=%d; batches=%d/%d fail=%d complete=%v)\n",
			cs.tune_false_alarms, cs.tune_chars, per_1k(cs.tune_false_alarms, cs.tune_chars),
			cs.tune_auto_corrections, cs.batches_done, cs.batches_built, cs.batches_failed, c_ok,
		)
		fmt.printf(
			"  planted_tune: %d/%d (%.2f%%; auto=%d; alt=%d; batches=%d/%d fail=%d complete=%v)\n",
			ps.tune_suggested, ps.tune_errors, pct(ps.tune_suggested, ps.tune_errors),
			ps.tune_auto, ps.alt_hits, ps.batches_done, ps.batches_built, ps.batches_failed, p_ok,
		)
		fmt.printf(
			"  timing (%d reqs): p50=%.3f ms p95=%.3f ms p99=%.3f ms mean=%.3f ms load=%.2f/%.2f/%.2f\n",
			len(tc.request_ns), req_p50, req_p95, req_p99, req_mean,
			metrics.load_1m, metrics.load_5m, metrics.load_15m,
		)
		return 0 if (c_ok && p_ok) else 1
	}

	// Tune-half sweep mode: NEVER evaluates test rows, groups by preparation settings (LE14).
	if tune_sweep {
		fmt.printf("Tune-half threshold sweep (%s, backend=%s, max_tokens=%d):\n", minfo.name, minfo.backend, minfo.max_tokens)
		fmt.println("| dict_w | pure_hira | suggest_gain (nats) | auto_gain (nats) | auto_dict | name_margin | tune FA / 1k (count) | tune auto_FA | tune planted suggested | tune planted auto | complete |")
		fmt.println("|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---|")
		cells, row_preps, all_complete := run_sweep_eval(v, adp, handle, c_rows, p_rows, DEFAULT_SWEEP_POINTS[:])
		defer delete(cells)
		for cell in cells {
			pt := cell.point
			cs := cell.correct_stats
			ps := cell.planted_stats
			lm_w := correct.DEFAULT_LM_WEIGHT
			fmt.printf(
				"| %d | %v | %d (%.2f) | %d (%.2f) | %d | %d | %.2f (%d/%d) | %d | %.2f%% (%d/%d) | %.2f%% (%d/%d) | %s |\n",
				pt.dict_w,
				pt.pure_hira,
				pt.suggest, correct.gain_nats(pt.suggest, lm_w),
				pt.auto_g, correct.gain_nats(pt.auto_g, lm_w),
				pt.auto_dict,
				pt.name_margin,
				per_1k(cs.tune_false_alarms, cs.tune_chars), cs.tune_false_alarms, cs.tune_chars,
				cs.tune_auto_corrections,
				pct(ps.tune_suggested, ps.tune_errors), ps.tune_suggested, ps.tune_errors,
				pct(ps.tune_auto, ps.tune_errors), ps.tune_auto, ps.tune_errors,
				"ok" if cell.complete else "INCOMPLETE",
			)
		}
		fmt.printf("sweep row preparations: %d (complete=%v)\n", row_preps, all_complete)
		return 0 if all_complete else 1
	}

	sum := evaluate_check_all(v, adp, handle, c_rows, p_rows, thr, verbose, canonical_corpus, context_range)
	metrics := read_process_metrics()
	if !write_check_report_json(out_path, dict_path, minfo, thr, sum, metrics, canonical_corpus) {
		return 1
	}
	print_check_summary(out_path, minfo, thr, sum, metrics, canonical_corpus)
	return 0 if sum.all_gates_pass else 1
}

run_check_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	model_dir := ".raven/models/genmai-90M"
	adapter_kind := "gpt2"
	eval_dir := "eval"
	out_path := ".raven/eval/check.json"
	tune_sweep := false
	tune_only := false
	verbose := false
	experimental := false
	thr := correct.default_thresholds()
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
		case "--tune-sweep":
			tune_sweep = true
			i += 1
		case "--verbose":
			verbose = true
			i += 1
		case "--suggest-gain":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok { fmt.eprintln("invalid --suggest-gain"); os.exit(2) }
			thr.suggest_gain = v
			i += 2
		case "--auto-gain":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok { fmt.eprintln("invalid --auto-gain"); os.exit(2) }
			thr.auto_gain = v
			i += 2
		case "--auto-dict-limit":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_int(args[i + 1])
			if !ok { fmt.eprintln("invalid --auto-dict-limit"); os.exit(2) }
			thr.auto_dict_limit = i32(v)
			i += 2
		case "--alt-cost-limit":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_int(args[i + 1])
			if !ok { fmt.eprintln("invalid --alt-cost-limit"); os.exit(2) }
			thr.alt_cost_limit = i32(v)
			i += 2
		case "--name-margin":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_i64(args[i + 1])
			if !ok { fmt.eprintln("invalid --name-margin"); os.exit(2) }
			thr.name_margin = v
			i += 2
		case "--lm-weight":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_int(args[i + 1])
			if !ok { fmt.eprintln("invalid --lm-weight"); os.exit(2) }
			thr.lm_weight = i32(v)
			i += 2
		case "--dict-weight":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_int(args[i + 1])
			if !ok { fmt.eprintln("invalid --dict-weight"); os.exit(2) }
			thr.dict_weight = i32(v)
			i += 2
		case "--check-pure-hiragana":
			thr.check_pure_hiragana = true
			i += 1
		case "--experimental":
			experimental = true
			i += 1
		case:
			print_usage()
			os.exit(2)
		}
	}

	if !correct.validate_thresholds(thr) {
		fmt.eprintln("invalid thresholds (out of core/rank bounds)")
		os.exit(2)
	}

	// Validate datasets before opening dictionary/model or publishing reports (LE12).
	c_path, _ := filepath.join({eval_dir, "correct.tsv"}, context.allocator)
	defer delete(c_path)
	p_path, _ := filepath.join({eval_dir, "planted.tsv"}, context.allocator)
	defer delete(p_path)

	want_c_rows := 0 if experimental else CANONICAL_CORRECT_ROWS
	c_rows, c_buf, c_ok := load_correct_tsv(c_path, want_c_rows)
	if !c_ok {
		os.exit(1)
	}
	defer {
		delete(c_rows)
		delete(c_buf)
	}

	want_p_rows := 0 if experimental else CANONICAL_PLANTED_ROWS
	p_rows, p_buf, p_ok := load_planted_tsv(p_path, want_p_rows)
	if !p_ok {
		os.exit(1)
	}
	defer {
		free_planted_rows(&p_rows)
		delete(p_buf)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	adp := gpt2_metal.adapter()
	handle, merr := adp.open(model_dir, context.allocator)
	if merr != .None {
		fmt.eprintf("failed to open model %s: %v\n", model_dir, merr)
		os.exit(1)
	}
	defer adp.close(handle)

	// Warm up adapter once so cold Metal pipeline compilation does not skew the first timed request.
	{
		warm_cands := [1]string{"今日"}
		warm_scores: [1]model.Score
		_ = adp.score(handle, model.Request{reading = "きょう", candidates = warm_cands[:], context_range = context_range}, nil, warm_scores[:])
	}

	code := run_check_eval_with_adapter(
		df.v,
		adp,
		handle,
		dict_path,
		c_rows[:],
		p_rows[:],
		out_path,
		thr,
		tune_sweep,
		verbose,
		!experimental,
		context_range,
		tune_only,
	)
	if code != 0 {
		os.exit(code)
	}
}

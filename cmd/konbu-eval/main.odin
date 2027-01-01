package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "konbu:core/dict"
import "konbu:core/lattice"
import "konbu:dictfile"
import "konbu:engine"

// Canonical checked-in evaluation corpus sizes (eval/README.md, design 16, LE12).
CANONICAL_MOZC_ROWS    :: 307
CANONICAL_NAMES_ROWS   :: 30
CANONICAL_MIXED_ROWS   :: 24
CANONICAL_SHORT_ROWS   :: 30
CANONICAL_TYPING_ROWS  :: 50
CANONICAL_CONTEXT_ROWS :: 270
CANONICAL_CORRECT_ROWS :: 136
CANONICAL_PLANTED_ROWS :: 116
CANONICAL_LONG_ROWS    :: 40

Tsv_Load_Error_Kind :: enum u8 {
	None,
	Read_Failed,
	Malformed_Row,
	Empty_Set,
	Row_Count_Mismatch,
}

Tsv_Load_Diagnostic :: struct {
	kind:          Tsv_Load_Error_Kind,
	path:          string,
	line:          int,
	expected_rows: int,
	actual_rows:   int,
}

@(private)
set_tsv_diag :: proc(
	diag: ^Tsv_Load_Diagnostic,
	kind: Tsv_Load_Error_Kind,
	path: string,
	line: int,
	expected_rows: int = 0,
	actual_rows: int = 0,
) {
	if diag != nil {
		diag^ = Tsv_Load_Diagnostic{
			kind          = kind,
			path          = path,
			line          = line,
			expected_rows = expected_rows,
			actual_rows   = actual_rows,
		}
	}
}

Eval_Row :: struct {
	reading:  string,
	expected: string,
	is_test:  bool,
}

Set_Stats :: struct {
	name:                   string,
	total:                  int,
	top1_hits:              int,
	top16_hits:             int,
	tune_total:             int,
	tune_top1_hits:         int,
	test_total:             int,
	test_top1_hits:         int,
	reading_mismatches:     int,
	protected_changed:      int,
	path_ok_failures:       int,
	feasible_failures:      int,
	optimal_cert_failures:  int,
	incremental_mismatches: int,
	prefixes_checked:       int,
}

print_usage :: proc() {
	fmt.eprintln("usage:")
	fmt.eprintln("  konbu-eval dict [--dict PATH] [--eval-dir DIR] [--out PATH] [--experimental]")
	fmt.eprintln("  konbu-eval typing [--dict PATH] [--eval-dir DIR] [--out PATH] [--experimental]")
	fmt.eprintln("  konbu-eval context [--dict PATH] [--model-dir DIR] [--adapter gpt2] [--eval-dir DIR] [--out PATH] [--context-range N|line] [--second-model] [--include-extra-sets] [--measure-120ms] [--tune-only] [--lm-weight N] [--dict-weight N] [--context-dict-weight N] [--no-context-weight] [--all-sets] [--tune-sweep] [--experimental]")
	fmt.eprintln("  konbu-eval check [--dict PATH] [--model-dir DIR] [--adapter gpt2] [--eval-dir DIR] [--out PATH] [--context-range N|line] [--tune-only] [--tune-sweep] [--verbose] [--experimental]")
	fmt.eprintln("  konbu-eval long [--dict PATH] [--model-dir DIR] [--adapter gpt2] [--eval-dir DIR] [--out PATH] [--context-range N|line] [--deadline-ms N] [--experimental]")
	fmt.eprintln("  konbu-eval predict [--dict PATH] [--model-dir DIR] [--eval-dir DIR] [--out PATH] [--tune-only] [--tune-sweep] [--no-continue] [--threshold F] [--experimental]")
	fmt.eprintln("  konbu-eval external --dict PATH --tsv PATH --name LABEL [--model-dir DIR] [--adapter gpt2] [--deadline-ms N] [--out PATH]")
}

load_tsv :: proc(
	path: string,
	expected_rows: int = 0,
	diag: ^Tsv_Load_Diagnostic = nil,
) -> ([dynamic]Eval_Row, []u8, bool) {
	set_tsv_diag(diag, .None, path, 0)
	rows := make([dynamic]Eval_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
		set_tsv_diag(diag, .Read_Failed, path, 0)
		delete(rows)
		return nil, nil, false
	}
	text := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&text) {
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
		rest := line[tab + 1:]
		if strings.index_byte(rest, '\t') >= 0 {
			fmt.eprintf("%s:%d: too many columns (expected 2)\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		reading := strings.trim_space(line[:tab])
		expected := strings.trim_space(rest)
		if len(reading) == 0 || len(expected) == 0 {
			fmt.eprintf("%s:%d: empty column\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		// Deterministic 50/50 tune/test split via FNV-1a hash of the reading (design 15.2).
		h := dict.key_hash(transmute([]u8)reading)
		append(&rows, Eval_Row{
			reading  = reading,
			expected = expected,
			is_test  = (h & 1) != 0,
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

pct :: proc(hits: int, total: int) -> f64 {
	if total <= 0 {
		return 0.0
	}
	return (f64(hits) * 100.0) / f64(total)
}

evaluate_set :: proc(
	name: string,
	rows: []Eval_Row,
	e_full: ^engine.Engine,
	e_inc: ^engine.Engine,
) -> Set_Stats {
	st := Set_Stats{name = name, total = len(rows)}
	offs: [lattice.MAX_READING + 1]u32

	for row in rows {
		if row.is_test {
			st.test_total += 1
		} else {
			st.tune_total += 1
		}

		// Full conversion with `feasible` and top-1 optimality certificate checks (LE5).
		engine.reset(e_full)
		res, err := engine.convert(e_full, row.reading, nil, 0, engine.MAX_CANDIDATES, true)
		if err != .None {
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
		if !res.optimal_certified || engine.verify_top1_certificate(e_full, res) != .Certified {
			st.optimal_cert_failures += 1
		}
		if len(res.candidates) > 0 {
			top1 := res.candidates[0]
			if engine.eval_surfaces_width_equal(top1.surface, row.expected) {
				st.top1_hits += 1
				if row.is_test {
					st.test_top1_hits += 1
				} else {
					st.tune_top1_hits += 1
				}
			}
			for cand in res.candidates {
				if engine.eval_surfaces_width_equal(cand.surface, row.expected) {
					st.top16_hits += 1
					break
				}
			}
			for cand in res.candidates {
				if !engine.segments_match_reading(row.reading, cand.segs) {
					st.reading_mismatches += 1
				}
				if !engine.verify_protected_spans(row.reading, cand.surface) {
					st.protected_changed += 1
				}
			}
		} else {
			st.reading_mismatches += 1
		}

		// Differential incremental append vs full rebuild for every prefix of every row.
		n_runes, rok := engine.split_runes(row.reading, offs[:], int(lattice.MAX_READING))
		if !rok {
			st.incremental_mismatches += 1
			continue
		}
		engine.reset(e_inc)
		for p in 1 ..= n_runes {
			prefix := row.reading[:offs[p]]
			st.prefixes_checked += 1

			r_inc, err_i := engine.convert(e_inc, prefix, nil, 0, engine.MAX_CANDIDATES, true)
			if err_i != .None {
				st.incremental_mismatches += 1
				continue
			}
			defer engine.free_convert_result(&r_inc)

			engine.reset(e_full)
			r_ful, err_f := engine.convert(e_full, prefix, nil, 0, engine.MAX_CANDIDATES, true)
			if err_f != .None {
				st.incremental_mismatches += 1
				continue
			}
			defer engine.free_convert_result(&r_ful)

			if !r_inc.feasible_ok {
				st.feasible_failures += 1
			}
			if !r_ful.feasible_ok {
				st.feasible_failures += 1
			}
			if !r_inc.optimal_certified || engine.verify_top1_certificate(e_inc, r_inc) != .Certified {
				st.optimal_cert_failures += 1
			}
			if !r_ful.optimal_certified || engine.verify_top1_certificate(e_full, r_ful) != .Certified {
				st.optimal_cert_failures += 1
			}
			st.path_ok_failures += int(r_inc.path_ok_failures) + int(r_ful.path_ok_failures)
			if len(r_inc.candidates) != len(r_ful.candidates) {
				st.incremental_mismatches += 1
			} else {
				same := true
				for ci in 0 ..< len(r_inc.candidates) {
					if r_inc.candidates[ci].surface != r_ful.candidates[ci].surface ||
					   r_inc.candidates[ci].cost != r_ful.candidates[ci].cost {
						same = false
						break
					}
				}
				if !same {
					st.incremental_mismatches += 1
				}
			}
		}
	}
	return st
}

benchmark_keys :: proc(
	all_rows: [][]Eval_Row,
	e_bench: ^engine.Engine,
	min_keys: int,
) -> (p50_ms: f64, p95_ms: f64, p99_ms: f64, mean_ms: f64, total_keys: int) {
	latencies_ns := make([dynamic]i64, 0, min_keys + 256)
	defer delete(latencies_ns)

	offs: [lattice.MAX_READING + 1]u32
	// Warmup pass over first set to fault dictionary pages deterministically before timing.
	if len(all_rows) > 0 {
		for row in all_rows[0] {
			engine.reset(e_bench)
			res, err := engine.convert(e_bench, row.reading)
			if err == .None {
				engine.free_convert_result(&res)
			}
		}
	}

	for len(latencies_ns) < min_keys {
		progressed := false
		for set_rows in all_rows {
			for row in set_rows {
				n_runes, rok := engine.split_runes(row.reading, offs[:], int(lattice.MAX_READING))
				if !rok || n_runes == 0 {
					continue
				}
				engine.reset(e_bench)
				for p in 1 ..= n_runes {
					prefix := row.reading[:offs[p]]
					t0 := time.tick_now()
					res, err := engine.convert(e_bench, prefix)
					dt := time.tick_since(t0)
					if err == .None {
						engine.free_convert_result(&res)
					}
					append(&latencies_ns, time.duration_nanoseconds(dt))
					progressed = true
				}
				if len(latencies_ns) >= min_keys {
					break
				}
			}
			if len(latencies_ns) >= min_keys {
				break
			}
		}
		if !progressed {
			break
		}
	}

	if len(latencies_ns) == 0 {
		return 0, 0, 0, 0, 0
	}
	slice.sort(latencies_ns[:])
	total_ns: i64 = 0
	for v in latencies_ns {
		total_ns += v
	}
	n := len(latencies_ns)
	p50_ms = f64(latencies_ns[n / 2]) / 1e6
	p95_idx := (n * 95) / 100
	if p95_idx >= n do p95_idx = n - 1
	p95_ms = f64(latencies_ns[p95_idx]) / 1e6
	p99_idx := (n * 99) / 100
	if p99_idx >= n do p99_idx = n - 1
	p99_ms = f64(latencies_ns[p99_idx]) / 1e6
	mean_ms = (f64(total_ns) / f64(n)) / 1e6
	total_keys = n
	return
}

main :: proc() {
	args := os.args[1:]
	if len(args) < 1 {
		print_usage()
		os.exit(2)
	}
	if args[0] == "typing" {
		run_typing_eval(args[1:])
		return
	}
	if args[0] == "context" {
		run_context_eval(args[1:])
		return
	}
	if args[0] == "check" {
		run_check_eval(args[1:])
		return
	}
	if args[0] == "long" {
		run_long_eval(args[1:])
		return
	}
	if args[0] == "predict" {
		run_predict_eval(args[1:])
		return
	}
	if args[0] == "external" {
		run_external_eval(args[1:])
		return
	}
	if args[0] != "dict" {
		print_usage()
		os.exit(2)
	}

	dict_path := ".raven/konbu.dict"
	eval_dir := "eval"
	out_path := ".raven/eval/report.json"
	experimental := false

	i := 1
	for i < len(args) {
		switch args[i] {
		case "--dict":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			dict_path = args[i + 1]
			i += 2
		case "--eval-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			eval_dir = args[i + 1]
			i += 2
		case "--out":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			out_path = args[i + 1]
			i += 2
		case "--experimental":
			experimental = true
			i += 1
		case:
			print_usage()
			os.exit(2)
		}
	}

	// 1. Load and validate all four evaluation datasets before running or writing reports (LE12).
	set_names := [4]string{"mozc", "names", "mixed", "short"}
	set_files := [4]string{"mozc.tsv", "names.tsv", "mixed.tsv", "short.tsv"}
	canonical_counts := [4]int{
		CANONICAL_MOZC_ROWS,
		CANONICAL_NAMES_ROWS,
		CANONICAL_MIXED_ROWS,
		CANONICAL_SHORT_ROWS,
	}
	loaded_rows: [4][dynamic]Eval_Row
	loaded_bufs: [4][]u8
	defer {
		for s in 0 ..< 4 {
			delete(loaded_rows[s])
			delete(loaded_bufs[s])
		}
	}
	for s in 0 ..< 4 {
		p, jerr := filepath.join({eval_dir, set_files[s]}, context.allocator)
		if jerr != .None {
			fmt.eprintf("failed to build eval path for %s\n", set_files[s])
			os.exit(1)
		}
		defer delete(p)
		want_rows := 0 if experimental else canonical_counts[s]
		rows, buf, ok := load_tsv(p, want_rows)
		if !ok {
			os.exit(1)
		}
		loaded_rows[s] = rows
		loaded_bufs[s] = buf
	}

	// 2. Measure dictfile.open latency.
	open_t0 := time.tick_now()
	df, derr := dictfile.open(dict_path)
	open_ms := f64(time.duration_nanoseconds(time.tick_since(open_t0))) / 1e6
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	e_full, eerr1 := engine.init(df.v)
	if eerr1 != .None {
		fmt.eprintf("engine.init failed: %v\n", eerr1)
		os.exit(1)
	}
	defer engine.destroy(&e_full)

	e_inc, eerr2 := engine.init(df.v)
	if eerr2 != .None {
		fmt.eprintf("engine.init failed: %v\n", eerr2)
		os.exit(1)
	}
	defer engine.destroy(&e_inc)

	// 3. Evaluate all sets (accuracy + invariants + optimal cert + prefix incremental equivalence).
	stats: [4]Set_Stats
	total_reading_mismatch := 0
	total_protected_changed := 0
	total_path_ok_fail := 0
	total_feasible_fail := 0
	total_optimal_cert_fail := 0
	total_inc_mismatch := 0

	for s in 0 ..< 4 {
		stats[s] = evaluate_set(set_names[s], loaded_rows[s][:], &e_full, &e_inc)
		total_reading_mismatch += stats[s].reading_mismatches
		total_protected_changed += stats[s].protected_changed
		total_path_ok_fail += stats[s].path_ok_failures
		total_feasible_fail += stats[s].feasible_failures
		total_optimal_cert_fail += stats[s].optimal_cert_failures
		total_inc_mismatch += stats[s].incremental_mismatches
	}

	// 4. Per-key latency benchmark (>= 1,000 incremental keys) + footprint/RSS/loadavg.
	row_slices := [4][]Eval_Row{
		loaded_rows[0][:],
		loaded_rows[1][:],
		loaded_rows[2][:],
		loaded_rows[3][:],
	}
	p50_ms, p95_ms, p99_ms, mean_ms, bench_keys := benchmark_keys(row_slices[:], &e_inc, 1200)
	metrics := read_process_metrics()
	fp := evaluate_dict_footprint(metrics)

	// 5. Evaluate gates and targets.
	mozc_top1_pct := pct(stats[0].top1_hits, stats[0].total)
	mozc_top16_pct := pct(stats[0].top16_hits, stats[0].total)
	gate_mozc_70 := mozc_top1_pct >= 70.0
	target_mozc_73 := mozc_top1_pct >= 73.0
	gate_zero_reading := total_reading_mismatch == 0
	gate_zero_protected := total_protected_changed == 0
	gate_zero_path_ok := total_path_ok_fail == 0
	gate_zero_feasible := total_feasible_fail == 0
	gate_zero_optimal_cert := total_optimal_cert_fail == 0
	gate_zero_inc := total_inc_mismatch == 0
	gate_p50 := p50_ms <= 0.5
	target_p50 := p50_ms <= 0.1
	target_p99 := p99_ms <= 1.0
	gate_footprint := fp.gate_passed

	all_gates_pass := gate_mozc_70 && gate_zero_reading && gate_zero_protected &&
		gate_zero_path_ok && gate_zero_feasible && gate_zero_optimal_cert && gate_zero_inc &&
		gate_p50 && gate_footprint

	// 6. Write JSON report to `out_path`.
	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)

	dataset_mode := "experimental" if experimental else "canonical"
	fmt.sbprintln(&jb, "{")
	fmt.sbprintf(&jb, "  \"dataset_mode\": \"%s\",\n", dataset_mode)
	fmt.sbprintf(&jb, "  \"dict_path\": \"%s\",\n", dict_path)
	fmt.sbprintf(&jb, "  \"dict_open_ms\": %.4f,\n", open_ms)
	fmt.sbprintln(&jb, "  \"sets\": {")
	for s in 0 ..< 4 {
		st := stats[s]
		comma := "," if s < 3 else ""
		fmt.sbprintf(&jb, "    \"%s\": {{\n", st.name)
		fmt.sbprintf(&jb, "      \"total\": %d,\n", st.total)
		fmt.sbprintf(&jb, "      \"top1_hits\": %d,\n", st.top1_hits)
		fmt.sbprintf(&jb, "      \"top1_pct\": %.2f,\n", pct(st.top1_hits, st.total))
		fmt.sbprintf(&jb, "      \"top16_hits\": %d,\n", st.top16_hits)
		fmt.sbprintf(&jb, "      \"top16_pct\": %.2f,\n", pct(st.top16_hits, st.total))
		fmt.sbprintf(&jb, "      \"tune_total\": %d,\n", st.tune_total)
		fmt.sbprintf(&jb, "      \"tune_top1_pct\": %.2f,\n", pct(st.tune_top1_hits, st.tune_total))
		fmt.sbprintf(&jb, "      \"test_total\": %d,\n", st.test_total)
		fmt.sbprintf(&jb, "      \"test_top1_pct\": %.2f,\n", pct(st.test_top1_hits, st.test_total))
		fmt.sbprintf(&jb, "      \"reading_mismatches\": %d,\n", st.reading_mismatches)
		fmt.sbprintf(&jb, "      \"protected_changed\": %d,\n", st.protected_changed)
		fmt.sbprintf(&jb, "      \"path_ok_failures\": %d,\n", st.path_ok_failures)
		fmt.sbprintf(&jb, "      \"feasible_failures\": %d,\n", st.feasible_failures)
		fmt.sbprintf(&jb, "      \"optimal_cert_failures\": %d,\n", st.optimal_cert_failures)
		fmt.sbprintf(&jb, "      \"prefixes_checked\": %d,\n", st.prefixes_checked)
		fmt.sbprintf(&jb, "      \"incremental_mismatches\": %d\n", st.incremental_mismatches)
		fmt.sbprintf(&jb, "    }}%s\n", comma)
	}
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"timing\": {")
	fmt.sbprintf(&jb, "    \"keys_measured\": %d,\n", bench_keys)
	fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", p50_ms)
	fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", p95_ms)
	fmt.sbprintf(&jb, "    \"p99_ms\": %.4f,\n", p99_ms)
	fmt.sbprintf(&jb, "    \"mean_ms\": %.4f,\n", mean_ms)
	fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", metrics.load_1m)
	fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", metrics.load_5m)
	fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f\n", metrics.load_15m)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"memory\": {")
	fmt.sbprintf(&jb, "    \"available\": %v,\n", fp.available)
	fmt.sbprintf(&jb, "    \"phys_footprint_bytes\": %d,\n", fp.phys_footprint_bytes)
	fmt.sbprintf(&jb, "    \"phys_footprint_mb\": %.2f,\n", fp.phys_footprint_mb)
	fmt.sbprintf(&jb, "    \"rss_bytes\": %d,\n", fp.rss_bytes)
	fmt.sbprintf(&jb, "    \"rss_mb\": %.2f\n", fp.rss_mb)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"gates\": {")
	fmt.sbprintf(&jb, "    \"mozc_top1_ge_70\": %v,\n", gate_mozc_70)
	fmt.sbprintf(&jb, "    \"mozc_top1_target_73\": \"%s\",\n", "met" if target_mozc_73 else "missed")
	fmt.sbprintf(&jb, "    \"zero_reading_mismatch\": %v,\n", gate_zero_reading)
	fmt.sbprintf(&jb, "    \"zero_protected_changed\": %v,\n", gate_zero_protected)
	fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", gate_zero_path_ok)
	fmt.sbprintf(&jb, "    \"zero_feasible_failures\": %v,\n", gate_zero_feasible)
	fmt.sbprintf(&jb, "    \"zero_optimal_cert_failures\": %v,\n", gate_zero_optimal_cert)
	fmt.sbprintf(&jb, "    \"zero_incremental_mismatches\": %v,\n", gate_zero_inc)
	fmt.sbprintf(&jb, "    \"p50_le_0_5ms\": %v,\n", gate_p50)
	fmt.sbprintf(&jb, "    \"p50_target_0_1ms\": \"%s\",\n", "met" if target_p50 else "missed")
	fmt.sbprintf(&jb, "    \"p99_target_1_0ms\": \"%s\",\n", "met" if target_p99 else "missed")
	fmt.sbprintf(&jb, "    \"footprint_le_60mb\": %v,\n", gate_footprint)
	fmt.sbprintf(&jb, "    \"footprint_target_40mb\": \"%s\",\n", footprint_target_label(fp))
	fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_gates_pass)
	fmt.sbprintln(&jb, "  }")
	fmt.sbprintln(&jb, "}")

	json_str := strings.to_string(jb)
	if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
		fmt.eprintf("failed to write report %s: %v\n", out_path, werr)
		os.exit(1)
	}

	// 7. Print summary to stdout.
	fmt.printf("dataset_mode: %s\n", dataset_mode)
	fmt.printf("dictfile.open: %.3f ms\n", open_ms)
	for s in 0 ..< 4 {
		st := stats[s]
		fmt.printf(
			"set %-5s: top1=%d/%d (%.2f%%, tune=%.2f%%, test=%.2f%%) top16=%d/%d (%.2f%%) reading_err=%d prot_err=%d path_ok_err=%d feas_err=%d opt_cert_err=%d inc_err=%d (%d prefixes)\n",
			st.name, st.top1_hits, st.total, pct(st.top1_hits, st.total),
			pct(st.tune_top1_hits, st.tune_total), pct(st.test_top1_hits, st.test_total),
			st.top16_hits, st.total, pct(st.top16_hits, st.total),
			st.reading_mismatches, st.protected_changed, st.path_ok_failures, st.feasible_failures,
			st.optimal_cert_failures, st.incremental_mismatches, st.prefixes_checked,
		)
	}
	fmt.printf("mozc top-1: %.2f%% (gate >= 70%%: %s; target >= 73%%: %s; top-16: %.2f%%)\n",
		mozc_top1_pct, "PASS" if gate_mozc_70 else "FAIL", "met" if target_mozc_73 else "missed", mozc_top16_pct)
	fmt.printf("timing (%d keys): p50=%.4f ms (gate <= 0.5ms: %s; target <= 0.1ms: %s) p95=%.4f ms p99=%.4f ms (target <= 1.0ms: %s) load=%.2f/%.2f/%.2f\n",
		bench_keys, p50_ms, "PASS" if gate_p50 else "FAIL", "met" if target_p50 else "missed",
		p95_ms, p99_ms, "met" if target_p99 else "missed",
		metrics.load_1m, metrics.load_5m, metrics.load_15m)
	if fp.available {
		fmt.printf("memory: phys_footprint=%.2f MB (%d B; gate <= 60 MB: %s; target <= 40 MB: %s) rss=%.2f MB (%d B)\n",
			fp.phys_footprint_mb, fp.phys_footprint_bytes,
			footprint_gate_label(fp), footprint_target_label(fp),
			fp.rss_mb, fp.rss_bytes)
	} else {
		fmt.printf("memory: phys_footprint=unavailable (gate <= 60 MB: %s; target <= 40 MB: %s) rss=unavailable\n",
			footprint_gate_label(fp), footprint_target_label(fp))
	}
	fmt.printf("report written: %s\n", out_path)

	if !all_gates_pass {
		os.exit(1)
	}
}

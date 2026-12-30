package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

Long_Row :: struct {
	id:       string,
	reading:  string,
	expected: string,
	is_test:  bool,
}

@(private = "file")
load_long_tsv :: proc(
	path: string,
	canonical: bool,
) -> ([dynamic]Long_Row, []u8, bool) {
	rows := make([dynamic]Long_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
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
		t1 := strings.index_byte(line, '\t')
		if t1 <= 0 || t1 + 1 >= len(line) {
			fmt.eprintf("%s:%d: expected 3 tab-separated columns\n", path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		rest1 := line[t1 + 1:]
		t2 := strings.index_byte(rest1, '\t')
		if t2 <= 0 || t2 + 1 >= len(rest1) {
			fmt.eprintf("%s:%d: expected 3 tab-separated columns\n", path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		rest2 := rest1[t2 + 1:]
		if strings.index_byte(rest2, '\t') >= 0 {
			fmt.eprintf("%s:%d: too many columns (expected 3)\n", path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		id := strings.trim_space(line[:t1])
		reading := strings.trim_space(rest1[:t2])
		expected := strings.trim_space(rest2)
		if len(id) == 0 || utf8.rune_count_in_string(reading) <= 64 || len(expected) == 0 {
			fmt.eprintf("%s:%d: invalid long row (id=%q, runes=%d)\n", path, lineno, id, utf8.rune_count_in_string(reading))
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		is_test := (dict.key_hash(transmute([]u8)id) & 1) != 0
		append(&rows, Long_Row{
			id       = id,
			reading  = reading,
			expected = expected,
			is_test  = is_test,
		})
	}
	if canonical && len(rows) < CANONICAL_LONG_ROWS {
		fmt.eprintf("%s: expected >= %d rows, got %d\n", path, CANONICAL_LONG_ROWS, len(rows))
		delete(rows)
		delete(data)
		return nil, nil, false
	}
	return rows, data, true
}

@(private = "file")
build_synthetic_long_reading :: proc(target_runes: int, punctuated: bool) -> string {
	unit_punct := "きょうはいいてんきなので、こうえんをさんぽした。"
	unit_unpunct := "きょうはいいてんきなのでこうえんをさんぽした"
	unit := unit_punct if punctuated else unit_unpunct
	b: strings.Builder
	strings.builder_init(&b)
	count := 0
	for count < target_runes {
		pos := 0
		for pos < len(unit) && count < target_runes {
			r, w := utf8.decode_rune_in_string(unit[pos:])
			if w <= 0 do break
			strings.write_rune(&b, r)
			pos += w
			count += 1
		}
	}
	return strings.to_string(b)
}

Long_Stress_Case :: struct {
	name:        string,
	runes:       int,
	punctuated:  bool,
	ok:          bool,
	reading_ok:  bool,
	prot_ok:     bool,
	path_ok_err: int,
	elapsed_ms:  f64,
}

run_long_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	model_dir := ""
	adapter_kind := "gpt2"
	eval_dir := "eval"
	out_path := ".raven/eval/long.json"
	deadline_ms: u16 = 0
	experimental := false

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
		case "--deadline-ms":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_uint(args[i + 1])
			if !ok || v > uint(max(u16)) {
				fmt.eprintf("error: invalid --deadline-ms %q\n", args[i + 1])
				os.exit(2)
			}
			deadline_ms = u16(v)
			i += 2
		case "--experimental":
			experimental = true
			i += 1
		case:
			print_usage()
			os.exit(2)
		}
	}

	long_path, jerr := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	if jerr != .None { os.exit(1) }
	defer delete(long_path)

	rows, rows_buf, rok := load_long_tsv(long_path, !experimental)
	if !rok {
		os.exit(1)
	}
	defer delete(rows)
	defer delete(rows_buf)

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	eng_full, eerr1 := engine.init(df.v)
	if eerr1 != .None { os.exit(1) }
	defer engine.destroy(&eng_full)

	eng_inc, eerr2 := engine.init(df.v)
	if eerr2 != .None { os.exit(1) }
	defer engine.destroy(&eng_inc)

	adp := model.Adapter{}
	handle: model.Handle = nil
	model_name := "dict-only"
	if model_dir != "" {
		adp = gpt2_metal.adapter()
		h, merr := adp.open(model_dir, context.allocator)
		if merr != .None {
			fmt.eprintf("failed to open model %s (adapter=%s): %v\n", model_dir, adapter_kind, merr)
			os.exit(1)
		}
		handle = h
		model_name = adp.info(handle).name
		// Warm up once before timing.
		warm_cands := [1]string{"今日"}
		warm_scores: [1]model.Score
		_ = adp.score(handle, model.Request{reading = "きょう", candidates = warm_cands[:]}, nil, warm_scores[:])
	}
	defer if handle != nil && adp.close != nil {
		adp.close(handle)
	}

	params := engine.default_rank_params()

	// 1. Stress check: 65, 129, 300, and 2,000 characters with and without punctuation.
	lengths := [4]int{65, 129, 300, 2000}
	stress_cases: [8]Long_Stress_Case
	stress_all_ok := true
	ci := 0
	for target_len in lengths {
		for punct in ([2]bool{true, false}) {
			rd := build_synthetic_long_reading(target_len, punct)
			defer delete(rd)
			engine.reset(&eng_full)
			t0 := time.tick_now()
			res, cerr := engine.convert_and_rank(&eng_full, adp, handle, "", "", rd, engine.MAX_CANDIDATES, params, deadline_ms, true, context.allocator, false)
			dt_ms := f64(time.duration_nanoseconds(time.tick_since(t0))) / 1e6
			sc := Long_Stress_Case{
				name       = fmt.aprintf("%d_%s", target_len, "punct" if punct else "unpunct"),
				runes      = target_len,
				punctuated = punct,
				elapsed_ms = dt_ms,
			}
			if cerr == .None && len(res.candidates) > 0 {
				sc.ok = true
				sc.reading_ok = engine.segments_match_reading(rd, res.candidates[0].segs)
				sc.prot_ok = engine.verify_protected_spans(rd, res.candidates[0].surface)
				sc.path_ok_err = int(res.path_ok_failures)
				engine.free_convert_and_rank_result(&res)
			} else if cerr == .None {
				engine.free_convert_and_rank_result(&res)
			}
			if !sc.ok || !sc.reading_ok || !sc.prot_ok || sc.path_ok_err != 0 {
				stress_all_ok = false
			}
			stress_cases[ci] = sc
			ci += 1
		}
	}
	defer for sc in stress_cases {
		delete(sc.name)
	}

	// 2. Evaluate all 40 rows in eval/long.tsv:
	//    (a) at-once (fresh full)
	//    (b) at-once (fresh live)
	//    (c) key-by-key incremental typing (live prefix-by-prefix ending at full reading)
	// Report exact agreement for both key-by-key vs at-once-live AND key-by-key vs at-once-full,
	// plus every differing row ID and exact expected-surface accuracy on tune/test.
	tune_total := 0
	test_total := 0
	tune_full_hits := 0
	test_full_hits := 0
	tune_live_hits := 0
	test_live_hits := 0
	match_inc_vs_live := 0
	match_inc_vs_full := 0
	match_live_vs_full := 0
	reading_err := 0
	prot_err := 0
	path_ok_err := 0

	Diff_Entry :: struct {
		id:         string,
		split:      string,
		kind:       string,
		key_by_key: string,
		at_once:    string,
	}
	diffs := make([dynamic]Diff_Entry)
	defer {
		for d in diffs {
			delete(d.key_by_key)
			delete(d.at_once)
		}
		delete(diffs)
	}

	for row in rows {
		if row.is_test {
			test_total += 1
		} else {
			tune_total += 1
		}

		// (a) At-once full
		engine.reset(&eng_full)
		r_full, err_f := engine.convert_and_rank(&eng_full, adp, handle, "", "", row.reading, engine.MAX_CANDIDATES, params, deadline_ms, true, context.allocator, false)
		if err_f != .None || len(r_full.candidates) == 0 {
			path_ok_err += 1
			continue
		}
		defer engine.free_convert_and_rank_result(&r_full)
		surf_full := r_full.candidates[0].surface
		if !engine.segments_match_reading(row.reading, r_full.candidates[0].segs) do reading_err += 1
		if !engine.verify_protected_spans(row.reading, surf_full) do prot_err += 1
		path_ok_err += int(r_full.path_ok_failures)

		// (b) At-once live
		engine.reset(&eng_full)
		r_live, err_l := engine.convert_and_rank(&eng_full, adp, handle, "", "", row.reading, engine.MAX_CANDIDATES, params, deadline_ms, true, context.allocator, true)
		if err_l != .None || len(r_live.candidates) == 0 {
			path_ok_err += 1
			continue
		}
		defer engine.free_convert_and_rank_result(&r_live)
		surf_live := r_live.candidates[0].surface
		if !engine.segments_match_reading(row.reading, r_live.candidates[0].segs) do reading_err += 1
		if !engine.verify_protected_spans(row.reading, surf_live) do prot_err += 1
		path_ok_err += int(r_live.path_ok_failures)

		// (c) Key-by-key incremental typing (every rune prefix 1..N through live convert_and_rank).
		engine.reset(&eng_inc)
		surf_inc := ""
		inc_owned := ""
		defer if inc_owned != "" do delete(inc_owned)

		pos := 0
		inc_ok := true
		for pos < len(row.reading) {
			_, w := utf8.decode_rune_in_string(row.reading[pos:])
			if w <= 0 {
				inc_ok = false
				break
			}
			pos += w
			prefix := row.reading[:pos]
			r_step, err_s := engine.convert_and_rank(&eng_inc, adp, handle, "", "", prefix, engine.MAX_CANDIDATES, params, deadline_ms, true, context.allocator, true)
			if err_s != .None || len(r_step.candidates) == 0 {
				inc_ok = false
				path_ok_err += 1
				break
			}
			path_ok_err += int(r_step.path_ok_failures)
			if !engine.segments_match_reading(prefix, r_step.candidates[0].segs) do reading_err += 1
			if !engine.verify_protected_spans(prefix, r_step.candidates[0].surface) do prot_err += 1
			if pos == len(row.reading) {
				cl, _ := strings.clone(r_step.candidates[0].surface)
				inc_owned = cl
				surf_inc = inc_owned
			}
			engine.free_convert_and_rank_result(&r_step)
		}

		if surf_full == row.expected {
			if row.is_test do test_full_hits += 1
			else do tune_full_hits += 1
		}
		if surf_live == row.expected {
			if row.is_test do test_live_hits += 1
			else do tune_live_hits += 1
		}
		if surf_live == surf_full {
			match_live_vs_full += 1
		}
		if inc_ok && surf_inc == surf_live {
			match_inc_vs_live += 1
		} else {
			c1, _ := strings.clone(surf_inc)
			c2, _ := strings.clone(surf_live)
			append(&diffs, Diff_Entry{
				id         = row.id,
				split      = "test" if row.is_test else "tune",
				kind       = "key_by_key_vs_at_once_live",
				key_by_key = c1,
				at_once    = c2,
			})
		}
		if inc_ok && surf_inc == surf_full {
			match_inc_vs_full += 1
		} else {
			c1, _ := strings.clone(surf_inc)
			c2, _ := strings.clone(surf_full)
			append(&diffs, Diff_Entry{
				id         = row.id,
				split      = "test" if row.is_test else "tune",
				kind       = "key_by_key_vs_at_once_full",
				key_by_key = c1,
				at_once    = c2,
			})
		}
	}

	all_passed := stress_all_ok && reading_err == 0 && prot_err == 0 && path_ok_err == 0 && match_inc_vs_live == len(rows)

	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)

	fmt.sbprintln(&jb, "{")
	fmt.sbprintf(&jb, "  \"model\": \"%s\",\n", model_name)
	fmt.sbprintf(&jb, "  \"deadline_ms\": %d,\n", deadline_ms)
	fmt.sbprintln(&jb, "  \"stress\": [")
	for sc, idx in stress_cases {
		comma := "," if idx + 1 < len(stress_cases) else ""
		fmt.sbprintf(&jb, "    {{\"name\": \"%s\", \"runes\": %d, \"punctuated\": %v, \"ok\": %v, \"reading_ok\": %v, \"prot_ok\": %v, \"path_ok_err\": %d, \"elapsed_ms\": %.3f}}%s\n",
			sc.name, sc.runes, sc.punctuated, sc.ok, sc.reading_ok, sc.prot_ok, sc.path_ok_err, sc.elapsed_ms, comma)
	}
	fmt.sbprintln(&jb, "  ],")
	fmt.sbprintln(&jb, "  \"long_tsv\": {")
	fmt.sbprintf(&jb, "    \"total\": %d,\n", len(rows))
	fmt.sbprintf(&jb, "    \"tune_total\": %d,\n", tune_total)
	fmt.sbprintf(&jb, "    \"test_total\": %d,\n", test_total)
	fmt.sbprintf(&jb, "    \"tune_full_hits\": %d,\n", tune_full_hits)
	fmt.sbprintf(&jb, "    \"test_full_hits\": %d,\n", test_full_hits)
	fmt.sbprintf(&jb, "    \"tune_live_hits\": %d,\n", tune_live_hits)
	fmt.sbprintf(&jb, "    \"test_live_hits\": %d,\n", test_live_hits)
	fmt.sbprintf(&jb, "    \"match_key_by_key_vs_at_once_live\": %d,\n", match_inc_vs_live)
	fmt.sbprintf(&jb, "    \"match_key_by_key_vs_at_once_full\": %d,\n", match_inc_vs_full)
	fmt.sbprintf(&jb, "    \"match_at_once_live_vs_full\": %d,\n", match_live_vs_full)
	fmt.sbprintf(&jb, "    \"reading_mismatches\": %d,\n", reading_err)
	fmt.sbprintf(&jb, "    \"protected_changed\": %d,\n", prot_err)
	fmt.sbprintf(&jb, "    \"path_ok_failures\": %d,\n", path_ok_err)
	fmt.sbprintf(&jb, "    \"diff_count\": %d\n", len(diffs))
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"gates\": {")
	fmt.sbprintf(&jb, "    \"stress_all_ok\": %v,\n", stress_all_ok)
	fmt.sbprintf(&jb, "    \"zero_reading_mismatch\": %v,\n", reading_err == 0)
	fmt.sbprintf(&jb, "    \"zero_protected_changed\": %v,\n", prot_err == 0)
	fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", path_ok_err == 0)
	fmt.sbprintf(&jb, "    \"key_by_key_matches_at_once_live\": %v,\n", match_inc_vs_live == len(rows))
	fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_passed)
	fmt.sbprintln(&jb, "  }")
	fmt.sbprintln(&jb, "}")

	json_str := strings.to_string(jb)
	if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
		fmt.eprintf("failed to write %s: %v\n", out_path, werr)
		os.exit(1)
	}

	fmt.printf("long eval (model=%s, deadline_ms=%d):\n", model_name, deadline_ms)
	for sc in stress_cases {
		fmt.printf("  stress %-12s: ok=%v reading_ok=%v prot_ok=%v path_ok_err=%d elapsed=%.2f ms\n",
			sc.name, sc.ok, sc.reading_ok, sc.prot_ok, sc.path_ok_err, sc.elapsed_ms)
	}
	fmt.printf("  long.tsv (%d rows: tune=%d, test=%d): full=%d/%d (tune=%d/%d %.2f%%, test=%d/%d %.2f%%) live=%d/%d (tune=%d/%d %.2f%%, test=%d/%d %.2f%%)\n",
		len(rows), tune_total, test_total,
		tune_full_hits + test_full_hits, len(rows),
		tune_full_hits, tune_total, pct(tune_full_hits, tune_total),
		test_full_hits, test_total, pct(test_full_hits, test_total),
		tune_live_hits + test_live_hits, len(rows),
		tune_live_hits, tune_total, pct(tune_live_hits, tune_total),
		test_live_hits, test_total, pct(test_live_hits, test_total))
	fmt.printf("  equivalence: key_by_key==at_once(live): %d/%d, key_by_key==at_once(full): %d/%d, at_once(live)==at_once(full): %d/%d\n",
		match_inc_vs_live, len(rows), match_inc_vs_full, len(rows), match_live_vs_full, len(rows))
	fmt.printf("  invariants: reading_err=%d prot_err=%d path_ok_err=%d\n", reading_err, prot_err, path_ok_err)
	if len(diffs) > 0 {
		fmt.println("  differences:")
		for d in diffs {
			fmt.printf("    [%s/%s] %s: key_by_key=%q vs at_once=%q\n", d.id, d.split, d.kind, d.key_by_key, d.at_once)
		}
	}
	fmt.printf("report written: %s\n", out_path)

	if !all_passed {
		os.exit(1)
	}
}

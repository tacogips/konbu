package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

External_Row :: struct {
	id:      string,
	left:    string,
	reading: string,
	right:   string,
}

@(private = "file")
unescape_tsv_field :: proc(s: string, allocator := context.allocator) -> (string, bool) {
	if strings.index_byte(s, '\\') < 0 {
		cl, err := strings.clone(s, allocator)
		return cl, err == .None
	}
	b: strings.Builder
	strings.builder_init(&b, allocator)
	i := 0
	for i < len(s) {
		if s[i] == '\\' && i + 1 < len(s) {
			switch s[i + 1] {
			case 't':
				strings.write_byte(&b, '\t')
			case 'n':
				strings.write_byte(&b, '\n')
			case 'r':
				strings.write_byte(&b, '\r')
			case '\\':
				strings.write_byte(&b, '\\')
			case:
				strings.write_byte(&b, '\\')
				strings.write_byte(&b, s[i + 1])
			}
			i += 2
		} else {
			strings.write_byte(&b, s[i])
			i += 1
		}
	}
	return strings.to_string(b), true
}

@(private = "file")
write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\b':
			strings.write_string(b, `\b`)
		case '\f':
			strings.write_string(b, `\f`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, "\\u%04x", ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private = "file")
load_external_tsv :: proc(path: string) -> ([dynamic]External_Row, bool) {
	rows := make([dynamic]External_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s: failed to read external TSV: %v\n", path, err)
		delete(rows)
		return nil, false
	}
	defer delete(data)

	text := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&text) {
		lineno += 1
		line := strings.trim_right(raw_line, "\r\n")
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		parts := strings.split(line, "\t")
		defer delete(parts)
		if len(parts) != 4 {
			fmt.eprintf("%s:%d: expected 4 tab-separated columns (id, left, reading, right), got %d\n", path, lineno, len(parts))
			for r in rows {
				delete(r.id)
				delete(r.left)
				delete(r.reading)
				delete(r.right)
			}
			delete(rows)
			return nil, false
		}
		id_s, ok0 := unescape_tsv_field(parts[0])
		left_s, ok1 := unescape_tsv_field(parts[1])
		read_s, ok2 := unescape_tsv_field(parts[2])
		right_s, ok3 := unescape_tsv_field(parts[3])
		if !ok0 || !ok1 || !ok2 || !ok3 || len(id_s) == 0 || len(read_s) == 0 {
			delete(id_s)
			delete(left_s)
			delete(read_s)
			delete(right_s)
			for r in rows {
				delete(r.id)
				delete(r.left)
				delete(r.reading)
				delete(r.right)
			}
			delete(rows)
			return nil, false
		}
		append(&rows, External_Row{
			id      = id_s,
			left    = left_s,
			reading = read_s,
			right   = right_s,
		})
	}
	if len(rows) == 0 {
		fmt.eprintf("%s: empty external benchmark dataset\n", path)
		delete(rows)
		return nil, false
	}
	return rows, true
}

run_external_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	tsv_path := ""
	label := "external"
	model_dir := ""
	adapter_kind := "gpt2"
	out_path := ""
	deadline_ms: u16 = 0
	deadline_explicit := false

	i := 0
	for i < len(args) {
		switch args[i] {
		case "--dict":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			dict_path = args[i + 1]
			i += 2
		case "--tsv":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			tsv_path = args[i + 1]
			i += 2
		case "--name":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			label = args[i + 1]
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
		case "--deadline-ms":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_u64(args[i + 1])
			if !ok || v > 60000 {
				fmt.eprintf("error: invalid --deadline-ms %q\n", args[i + 1])
				os.exit(2)
			}
			deadline_ms = u16(v)
			deadline_explicit = true
			i += 2
		case "--out":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			out_path = args[i + 1]
			i += 2
		case:
			print_usage()
			os.exit(2)
		}
	}
	if len(tsv_path) == 0 || len(out_path) == 0 {
		print_usage()
		os.exit(2)
	}

	rows, rok := load_external_tsv(tsv_path)
	if !rok {
		os.exit(1)
	}
	defer {
		for r in rows {
			delete(r.id)
			delete(r.left)
			delete(r.reading)
			delete(r.right)
		}
		delete(rows)
	}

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

	adp := model.Adapter{}
	handle: model.Handle = nil
	model_name := "dictionary"
	backend_name := "none"
	if len(model_dir) > 0 {
		adp = gpt2_metal.adapter()
		h, merr := adp.open(model_dir, context.allocator)
		if merr != .None {
			fmt.eprintf("failed to open model %s: %v\n", model_dir, merr)
			os.exit(1)
		}
		handle = h
		info := adp.info(handle)
		model_name = info.name
		backend_name = info.backend
		if !deadline_explicit {
			deadline_ms = info.rank_deadline_ms
		}
		// Warm up once before timing rows.
		warm_cands := [1]string{"今日"}
		warm_scores: [1]model.Score
		_ = adp.score(handle, model.Request{reading = "きょう", candidates = warm_cands[:]}, nil, warm_scores[:])
	}
	defer if handle != nil && adp.close != nil {
		adp.close(handle)
	}

	params := engine.default_rank_params()
	lat_ns := make([dynamic]i64, 0, len(rows))
	defer delete(lat_ns)

	Row_Out :: struct {
		id:         string,
		refused:    bool,
		err_name:   string,
		elapsed_ms: f64,
		cands:      [dynamic]string,
	}
	outs := make([dynamic]Row_Out, 0, len(rows))
	defer {
		for o in outs {
			for s in o.cands {
				delete(s)
			}
			delete(o.cands)
		}
		delete(outs)
	}

	refused_count := 0
	for r in rows {
		engine.reset(&eng)
		t0 := time.tick_now()
		res, cerr := engine.convert_and_rank(
			&eng,
			adp,
			handle,
			r.left,
			r.right,
			r.reading,
			engine.MAX_CANDIDATES,
			params,
			deadline_ms,
			check_feas = false,
			live = false,
		)
		dt_ns := time.duration_nanoseconds(time.tick_since(t0))
		append(&lat_ns, dt_ns)

		ro := Row_Out{
			id         = r.id,
			elapsed_ms = f64(dt_ns) / 1e6,
		}
		if cerr != .None || len(res.candidates) == 0 {
			ro.refused = true
			ro.err_name = fmt.tprintf("%v", cerr) if cerr != .None else "Empty_Candidates"
			refused_count += 1
			if cerr == .None {
				engine.free_convert_and_rank_result(&res)
			}
		} else {
			defer engine.free_convert_and_rank_result(&res)
			n := min(len(res.candidates), int(engine.MAX_CANDIDATES))
			ro.cands = make([dynamic]string, 0, n)
			for ci in 0 ..< n {
				cl, clerr := strings.clone(res.candidates[ci].surface)
				if clerr == .None {
					append(&ro.cands, cl)
				}
			}
		}
		append(&outs, ro)
	}

	p50_ms, p95_ms, p99_ms, mean_ms := percentiles_ms(lat_ns[:])
	metrics := read_process_metrics()

	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)

	fmt.sbprintln(&jb, "{")
	strings.write_string(&jb, "  \"benchmark\": ")
	write_json_string(&jb, label)
	strings.write_string(&jb, ",\n  \"model\": ")
	write_json_string(&jb, model_name)
	strings.write_string(&jb, ",\n  \"backend\": ")
	write_json_string(&jb, backend_name)
	fmt.sbprintf(&jb, ",\n  \"deadline_ms\": %d,\n", deadline_ms)
	fmt.sbprintf(&jb, "  \"total\": %d,\n", len(outs))
	fmt.sbprintf(&jb, "  \"refused\": %d,\n", refused_count)
	fmt.sbprintln(&jb, "  \"timing\": {")
	fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", p50_ms)
	fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", p95_ms)
	fmt.sbprintf(&jb, "    \"p99_ms\": %.4f,\n", p99_ms)
	fmt.sbprintf(&jb, "    \"mean_ms\": %.4f\n", mean_ms)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"load\": {")
	fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", metrics.load_1m)
	fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", metrics.load_5m)
	fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f\n", metrics.load_15m)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"memory\": {")
	fmt.sbprintf(&jb, "    \"available\": %v,\n", metrics.ok)
	fmt.sbprintf(&jb, "    \"phys_footprint_bytes\": %d,\n", metrics.phys_footprint_bytes)
	fmt.sbprintf(&jb, "    \"phys_footprint_mb\": %.2f,\n", f64(metrics.phys_footprint_bytes) / 1e6)
	fmt.sbprintf(&jb, "    \"rss_bytes\": %d,\n", metrics.rss_bytes)
	fmt.sbprintf(&jb, "    \"rss_mb\": %.2f\n", f64(metrics.rss_bytes) / 1e6)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"rows\": [")
	for ro, idx in outs {
		comma := "," if idx + 1 < len(outs) else ""
		strings.write_string(&jb, "    {\"id\": ")
		write_json_string(&jb, ro.id)
		fmt.sbprintf(&jb, ", \"refused\": %v, \"error\": ", ro.refused)
		write_json_string(&jb, ro.err_name)
		fmt.sbprintf(&jb, ", \"elapsed_ms\": %.4f, \"candidates\": [", ro.elapsed_ms)
		for cand, ci in ro.cands {
			if ci > 0 do strings.write_string(&jb, ", ")
			write_json_string(&jb, cand)
		}
		fmt.sbprintf(&jb, "]}}%s\n", comma)
	}
	fmt.sbprintln(&jb, "  ]")
	fmt.sbprintln(&jb, "}")

	json_str := strings.to_string(jb)
	if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
		fmt.eprintf("failed to write %s: %v\n", out_path, werr)
		os.exit(1)
	}
	fmt.printf(
		"external[%s] model=%s (%s): total=%d refused=%d p50=%.3fms p95=%.3fms p99=%.3fms mean=%.3fms load=%.2f/%.2f/%.2f\n",
		label, model_name, backend_name, len(outs), refused_count,
		p50_ms, p95_ms, p99_ms, mean_ms,
		metrics.load_1m, metrics.load_5m, metrics.load_15m,
	)
}

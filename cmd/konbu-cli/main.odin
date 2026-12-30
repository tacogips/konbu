package konbu_cli

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/lattice"
import "konbu:correct"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

print_usage :: proc() {
	fmt.eprintln("usage:")
	fmt.eprintln("  konbu-cli convert [--dict PATH] [--limit N] READING")
	fmt.eprintln("  konbu-cli segments [--dict PATH] READING")
	fmt.eprintln("  konbu-cli type [--dict PATH] [--classic] [KEY ...]")
	fmt.eprintln("  konbu-cli check [--dict PATH] [--model-dir DIR] [--no-model] [--left TEXT] [--right TEXT] [--context-range N|line] [TEXT]")
}

parse_key_name :: proc(tok: string) -> (engine.Key, bool) {
	if len(tok) == 0 {
		return engine.Key{}, false
	}

	// Single UTF-8 rune token (ASCII character or direct kana).
	r, w := utf8.decode_rune_in_string(tok)
	if w == len(tok) && w > 0 && !(r == utf8.RUNE_ERROR && w == 1) {
		return engine.Key{kind = .Char, r = r}, true
	}

	switch tok {
	case "Space", "space", "SPC":
		return engine.Key{kind = .Space}, true
	case "Enter", "enter", "Return", "return", "RET":
		return engine.Key{kind = .Enter}, true
	case "Backspace", "backspace", "BS", "Delete", "delete":
		return engine.Key{kind = .Backspace}, true
	case "Escape", "escape", "Esc", "esc":
		return engine.Key{kind = .Escape}, true
	case "Left", "left":
		return engine.Key{kind = .Left}, true
	case "Right", "right":
		return engine.Key{kind = .Right}, true
	case "Up", "up":
		return engine.Key{kind = .Up}, true
	case "Down", "down":
		return engine.Key{kind = .Down}, true
	case "PageUp", "Page_Up", "PgUp", "pageup":
		return engine.Key{kind = .Page_Up}, true
	case "PageDown", "Page_Down", "PgDn", "pagedown":
		return engine.Key{kind = .Page_Down}, true
	case "Shift+Left", "S-Left", "shift+left":
		return engine.Key{kind = .Left, mods = {.Shift}}, true
	case "Shift+Right", "S-Right", "shift+right":
		return engine.Key{kind = .Right, mods = {.Shift}}, true
	case "Ctrl+Backspace", "C-Backspace", "ctrl+backspace", "Undo", "undo":
		return engine.Key{kind = .Undo}, true
	case "Commit", "commit", "Finish", "finish", "FocusOut":
		return engine.Key{kind = .Commit}, true
	}

	if strings.has_prefix(tok, "Cmd+") || strings.has_prefix(tok, "cmd+") ||
	   strings.has_prefix(tok, "Ctrl+") || strings.has_prefix(tok, "ctrl+") ||
	   strings.has_prefix(tok, "C-") || strings.has_prefix(tok, "M-") {
		return engine.Key{kind = .Pass_Mod}, true
	}

	return engine.Key{}, false
}

apply_cli_key :: proc(
	sess: ^engine.Session,
	doc: ^strings.Builder,
	k: engine.Key,
) -> (st: engine.Step_Output, kerr: engine.Error) {
	if k.kind == .Undo {
		ls, _, beff := engine.session_undo_begin(sess)
		if beff.accepted && ls != "" {
			saved_surf, serr := strings.clone(ls)
			if serr != .None {
				_, _ = engine.session_undo_done(sess, false)
				return engine.Step_Output{}, .Out_Of_Memory
			}
			defer delete(saved_surf)
			cur := strings.to_string(doc^)
			can_undo := strings.has_suffix(cur, saved_surf)
			st, kerr = engine.session_undo_done(sess, can_undo)
			if kerr == .None && can_undo && st.effect.accepted && st.restored_kana > 0 {
				resize(&doc.buf, len(cur) - len(saved_surf))
			}
			return st, kerr
		}
		return engine.session_key(sess, k)
	}
	st, kerr = engine.session_key(sess, k)
	if kerr == .None && st.inserted != "" {
		strings.write_string(doc, st.inserted)
	}
	return st, kerr
}

run_type_command :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	live := true
	key_tokens := make([dynamic]string)
	defer delete(key_tokens)

	i := 0
	for i < len(args) {
		a := args[i]
		if a == "--dict" {
			if i + 1 >= len(args) {
				print_usage()
				os.exit(2)
			}
			dict_path = args[i + 1]
			i += 2
		} else if a == "--classic" {
			live = false
			i += 1
		} else if a == "--live" {
			live = true
			i += 1
		} else {
			_, _ = append(&key_tokens, a)
			i += 1
		}
	}

	// If no key arguments were passed on the command line, read whitespace-separated key names from stdin.
	stdin_buf: []u8
	defer if stdin_buf != nil do delete(stdin_buf)
	if len(key_tokens) == 0 {
		data, rerr := os.read_entire_file(os.stdin, context.allocator)
		if rerr != nil {
			fmt.eprintf("failed to read keys from stdin: %v\n", rerr)
			os.exit(1)
		}
		stdin_buf = data
		rem := string(stdin_buf)
		for tok in strings.fields_iterator(&rem) {
			_, _ = append(&key_tokens, tok)
		}
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("failed to initialize engine: %v\n", eerr)
		os.exit(1)
	}
	defer engine.destroy(&eng)

	sess, serr := engine.session_init(&eng, live = live, model_off = true)
	if serr != .None {
		fmt.eprintf("failed to initialize session: %v\n", serr)
		os.exit(1)
	}
	defer engine.session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	for tok in key_tokens {
		k, ok := parse_key_name(tok)
		if !ok {
			fmt.eprintf("unknown key name: %s\n", tok)
			os.exit(2)
		}
		st, kerr := apply_cli_key(&sess, &doc, k)
		if kerr != .None {
			fmt.eprintf("session_key error on %s: %v\n", tok, kerr)
			os.exit(1)
		}
		fmt.printf("key=%s\tmode=%v\tmarked=%s\tinserted=%s\tdoc=%s\n",
			tok, st.mode, st.marked, st.inserted, strings.to_string(doc))
	}

	fmt.printf("final: %s\n", strings.to_string(doc))
}

Check_Args :: struct {
	dict_path:     string,
	model_dir:     string,
	no_model:      bool,
	left_ctx:      string,
	right_ctx:     string,
	context_range: model.Context_Range,
	text:          string,
	has_text:      bool,
}

parse_check_args :: proc(args: []string) -> (Check_Args, bool) {
	out := Check_Args{
		dict_path = ".raven/konbu.dict",
		model_dir = ".raven/models/genmai-90M",
	}
	i := 0
	for i < len(args) {
		a := args[i]
		switch a {
		case "--dict":
			if i + 1 >= len(args) do return Check_Args{}, false
			out.dict_path = args[i + 1]
			i += 2
		case "--model-dir":
			if i + 1 >= len(args) do return Check_Args{}, false
			out.model_dir = args[i + 1]
			i += 2
		case "--no-model":
			out.no_model = true
			i += 1
		case "--left":
			if i + 1 >= len(args) do return Check_Args{}, false
			out.left_ctx = args[i + 1]
			i += 2
		case "--right":
			if i + 1 >= len(args) do return Check_Args{}, false
			out.right_ctx = args[i + 1]
			i += 2
		case "--context-range":
			if i + 1 >= len(args) do return Check_Args{}, false
			cr, cr_ok := model.parse_context_range(args[i + 1])
			if !cr_ok do return Check_Args{}, false
			out.context_range = cr
			i += 2
		case:
			if out.has_text do return Check_Args{}, false
			out.text = a
			out.has_text = true
			i += 1
		}
	}
	return out, true
}

format_finding_line :: proc(
	idx: int,
	f: correct.Finding,
	lm_weight: i32,
	allocator := context.allocator,
) -> (string, bool) {
	b: strings.Builder
	if _, err := strings.builder_init(&b, allocator); err != nil {
		return "", false
	}
	defer strings.builder_destroy(&b)

	fmt.sbprintf(
		&b,
		"%2d\tbyte=[%d,%d)\tu16=[%d,%d)\t%s -> %s\treading=%s\tgain=%.2f nats (%d)\tdict_delta=%+d\tauto=%s\talts=[",
		idx + 1,
		f.byte_start,
		f.byte_end,
		f.utf16_start,
		f.utf16_start + f.utf16_len,
		f.original,
		f.proposal,
		f.reading,
		correct.gain_nats(f.gain, lm_weight),
		f.gain,
		f.dict_cost_delta,
		"yes" if f.eligible else "no",
	)
	for alt, ai in f.alternatives {
		if ai > 0 {
			strings.write_string(&b, ", ")
		}
		fmt.sbprintf(&b, "%s(%+.2f)", alt.surface, correct.gain_nats(alt.gain, lm_weight))
	}
	strings.write_byte(&b, ']')
	cl, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != .None {
		return "", false
	}
	return cl, true
}

run_check_command :: proc(args: []string) {
	cfg, ok := parse_check_args(args)
	if !ok {
		print_usage()
		os.exit(2)
	}

	stdin_buf: []u8
	defer if stdin_buf != nil do delete(stdin_buf)
	input_text := cfg.text
	if !cfg.has_text {
		data, rerr := os.read_entire_file(os.stdin, context.allocator)
		if rerr != nil {
			fmt.eprintf("failed to read text from stdin: %v\n", rerr)
			os.exit(1)
		}
		stdin_buf = data
		input_text = strings.trim_right(string(stdin_buf), "\r\n")
	}

	if cfg.no_model || cfg.model_dir == "" {
		res, _ := correct.run_sync(dictfile.View{}, model.Adapter{}, nil, input_text, cfg.left_ctx, cfg.right_ctx)
		defer correct.free_result(&res)
		msg, _ := correct.status_message(res.stats, len(res.findings))
		defer delete(msg)
		fmt.println(msg)
		return
	}

	df, derr := dictfile.open(cfg.dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", cfg.dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	adp := gpt2_metal.adapter()
	handle, merr := adp.open(cfg.model_dir, context.allocator)
	if merr != .None {
		res, _ := correct.run_sync(df.v, model.Adapter{}, nil, input_text, cfg.left_ctx, cfg.right_ctx)
		defer correct.free_result(&res)
		msg, _ := correct.status_message(res.stats, len(res.findings))
		defer delete(msg)
		fmt.printf("%s (open %s: %v)\n", msg, cfg.model_dir, merr)
		return
	}
	defer adp.close(handle)

	thr := correct.default_thresholds()
	res, cerr := correct.run_sync(df.v, adp, handle, input_text, cfg.left_ctx, cfg.right_ctx, thr, true, context.allocator, cfg.context_range)
	defer correct.free_result(&res)
	if cerr != .None {
		fmt.eprintf("check error: %v\n", cerr)
		os.exit(1)
	}

	msg, _ := correct.status_message(res.stats, len(res.findings))
	defer delete(msg)
	fmt.println(msg)
	for f, idx in res.findings {
		line, fok := format_finding_line(idx, f, thr.lm_weight)
		if fok {
			defer delete(line)
			fmt.println(line)
		}
	}
}

main :: proc() {
	args := os.args[1:]
	if len(args) < 1 {
		print_usage()
		os.exit(2)
	}

	subcmd := args[0]
	if subcmd == "type" {
		run_type_command(args[1:])
		return
	}
	if subcmd == "check" {
		run_check_command(args[1:])
		return
	}

	if len(args) < 2 {
		print_usage()
		os.exit(2)
	}

	dict_path := ".raven/konbu.dict"
	limit: u32 = engine.MAX_CANDIDATES
	reading := ""

	i := 1
	for i < len(args) {
		a := args[i]
		if a == "--dict" {
			if i + 1 >= len(args) {
				print_usage()
				os.exit(2)
			}
			dict_path = args[i + 1]
			i += 2
		} else if a == "--limit" {
			if i + 1 >= len(args) {
				print_usage()
				os.exit(2)
			}
			val, ok := strconv.parse_uint(args[i + 1])
			if !ok || val == 0 || val > uint(engine.MAX_CANDIDATES) {
				fmt.eprintln("invalid --limit value:", args[i + 1])
				os.exit(2)
			}
			limit = u32(val)
			i += 2
		} else if reading == "" {
			reading = a
			i += 1
		} else {
			print_usage()
			os.exit(2)
		}
	}

	if reading == "" {
		print_usage()
		os.exit(2)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("failed to initialize engine: %v\n", eerr)
		os.exit(1)
	}
	defer engine.destroy(&eng)

	switch subcmd {
	case "convert":
		if utf8.rune_count_in_string(reading) > int(lattice.MAX_READING) {
			res, cerr := engine.convert_and_rank(&eng, model.Adapter{}, nil, "", "", reading, limit, engine.default_rank_params(), 0, true)
			if cerr != .None {
				fmt.eprintf("conversion error: %v\n", cerr)
				os.exit(1)
			}
			defer engine.free_convert_and_rank_result(&res)
			fmt.printf("reading: %s\n", reading)
			for cand, idx in res.candidates {
				fmt.printf("%2d\tcost=%d\t%s\t[", idx + 1, cand.cost, cand.surface)
				for sg, si in cand.segs {
					if si > 0 {
						fmt.print(" | ")
					}
					fmt.printf("%s:%s", sg.reading, sg.surface)
				}
				fmt.println("]")
			}
			return
		}
		res, cerr := engine.convert(&eng, reading, nil, 0, limit, true)
		if cerr != .None {
			fmt.eprintf("conversion error: %v\n", cerr)
			os.exit(1)
		}
		defer engine.free_convert_result(&res)

		fmt.printf("reading: %s\n", reading)
		for cand, idx in res.candidates {
			fmt.printf("%2d\tcost=%d\t%s\t[", idx + 1, cand.cost, cand.surface)
			for sg, si in cand.segs {
				if si > 0 {
					fmt.print(" | ")
				}
				fmt.printf("%s:%s", sg.reading, sg.surface)
			}
			fmt.println("]")
		}
	case "segments":
		cands, serr := engine.segment_candidates(&eng, reading)
		if serr != .None {
			fmt.eprintf("segment candidates error: %v\n", serr)
			os.exit(1)
		}
		defer engine.free_seg_candidates(cands)

		fmt.printf("segment: %s (%d candidates)\n", reading, len(cands))
		for c, idx in cands {
			fmt.printf("%2d\t%v\t%s\n", idx + 1, c.kind, c.surface)
		}
	case:
		print_usage()
		os.exit(2)
	}
}

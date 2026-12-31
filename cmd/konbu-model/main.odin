package konbu_model

// Family-agnostic CLI commands for `konbu-model`:
//   list, fetch, conformance, parity-eval, tokenize, bench.
// All model-family operations are dispatched through `Adapter_Binding` in `registry.odin`.

import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"

import "konbu:model"
import "konbu:model/bpe"
import model_fetch "konbu:model/fetch"

when ODIN_OS == .Darwin {
	foreign import libc "system:System"
} else {
	foreign import libc "system:c"
}

@(default_calling_convention = "c")
foreign libc {
	getloadavg :: proc(loadavg: [^]f64, nelem: c.int) -> c.int ---
}

File_Entry :: model_fetch.File_Entry
Model_Entry :: model_fetch.Model_Entry
Convert_Stats :: model_fetch.Convert_Stats
Fetch_Options :: model_fetch.Fetch_Options
Fetch_Result :: model_fetch.Fetch_Result

destroy_model_entry :: model_fetch.destroy_model_entry
load_model_entry :: model_fetch.load_model_entry
verify_file_hash :: model_fetch.verify_file_hash
rename_atomic :: model_fetch.rename_atomic
mkdir_p :: model_fetch.mkdir_p
detect_weights_adapter :: model_fetch.detect_weights_adapter
fetch_model :: model_fetch.fetch_model

@(private)
read_load_avg :: proc() -> [3]f64 {
	la: [3]f64
	_ = getloadavg(&la[0], 3)
	return la
}

@(private = "file")
argmax_f32 :: proc(logits: []f32) -> u32 {
	if len(logits) == 0 {
		return 0
	}
	best_idx := u32(0)
	best_val := logits[0]
	for i in 1 ..< len(logits) {
		if logits[i] > best_val {
			best_val = logits[i]
			best_idx = u32(i)
		}
	}
	return best_idx
}

@(private = "file")
g_fetch_cancel: u32

@(private = "file")
on_fetch_signal :: proc "c" (_: posix.Signal) {
	sync.atomic_store_explicit(&g_fetch_cancel, 1, .Release)
}

@(private = "file")
cmd_list :: proc(args: []string) -> int {
	manifest_path := "models/models.json"
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--manifest":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --manifest")
				return 2
			}
			i += 1
			manifest_path = args[i]
		case:
			fmt.eprintf("unknown flag: %s\n", args[i])
			return 2
		}
	}
	names, ok := resolve_target_models("all", manifest_path)
	if !ok {
		fmt.eprintf("cannot load models from %s\n", manifest_path)
		return 1
	}
	defer destroy_string_slice(names)
	for nm in names {
		fmt.println(nm)
	}
	return 0
}

FETCH_EXIT_BUSY      :: 3
FETCH_EXIT_CANCELLED :: 4

@(private = "file")
fetch_stage_token :: proc "contextless" (s: model_fetch.Stage) -> string {
	switch s {
	case .Idle:        return "idle"
	case .Checking:    return "checking"
	case .Downloading: return "downloading"
	case .Verifying:   return "verifying"
	case .Converting:  return "converting"
	case .Installing:  return "installing"
	case .Done:        return "done"
	case .Cancelled:   return "cancelled"
	case .Failed:      return "failed"
	}
	return "idle"
}

@(private)
classify_fetch_error :: proc(msg: string) -> string {
	if strings.contains(msg, "stalled") || strings.contains(msg, "timed out") || strings.contains(msg, "exit 28") {
		return "timeout"
	}
	if strings.contains(msg, "SHA-256") || strings.contains(msg, "exceeded expected size") || strings.contains(msg, "mismatch") ||
	   strings.contains(msg, "Maximum file size exceeded") || strings.contains(msg, "exit 63") {
		return "verify"
	}
	if strings.contains(msg, "disk write") || strings.contains(msg, "No space") || strings.contains(msg, "cannot create") ||
	   strings.contains(msg, "renaming") || strings.contains(msg, "failed moving verified source") ||
	   strings.contains(msg, "exit 23") || strings.contains(msg, "Write error") {
		return "disk"
	}
	if strings.contains(msg, "download failed") || strings.contains(msg, "curl") {
		return "network"
	}
	if strings.contains(msg, "not found in") || strings.contains(msg, "unsupported adapter") {
		return "not_found"
	}
	if strings.contains(msg, "convert") || strings.contains(msg, "invalid gpt2 config.json") ||
	   strings.contains(msg, "compile tokenizer") || strings.contains(msg, "manifest missing required") ||
	   strings.contains(msg, "cannot read config.json") || strings.contains(msg, "cannot read tokenizer.json") ||
	   strings.contains(msg, "weights failed") || strings.contains(msg, "safetensors") {
		return "convert"
	}
	return "unknown"
}

@(private = "file")
Progress_Printer :: struct {
	last_stage: model_fetch.Stage,
	last_pct:   int,
	has_sent:   bool,
}

@(private = "file")
on_cli_progress :: proc(p: model_fetch.Progress, user: rawptr) {
	pp := (^Progress_Printer)(user)
	if pp == nil {
		return
	}
	if p.stage == .Done || p.stage == .Cancelled || p.stage == .Failed {
		return
	}
	pct := int(clamp(p.fraction, 0.0, 1.0) * 100.0 + 0.5)
	if pp.has_sent && p.stage == pp.last_stage && pct == pp.last_pct {
		return
	}
	pp.last_stage = p.stage
	pp.last_pct = pct
	pp.has_sent = true
	fmt.printf("PROGRESS %s %d %d %d %d %d\n", fetch_stage_token(p.stage), pct, p.bytes_done, p.bytes_total, p.file_index, p.file_count)
}

@(private = "file")
cmd_fetch :: proc(args: []string) -> int {
	if len(args) < 1 {
		fmt.eprintln("usage: konbu-model fetch NAME|all [--dir DIR] [--manifest PATH] [--base-url URL] [--progress]")
		return 2
	}
	target := args[0]
	opts := Fetch_Options{
		out_dir       = ".raven/models",
		manifest_path = "models/models.json",
	}
	emit_progress_lines := false
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--dir":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --dir"); return 2 }
			i += 1
			opts.out_dir = args[i]
		case "--manifest":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --manifest"); return 2 }
			i += 1
			opts.manifest_path = args[i]
		case "--base-url":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --base-url"); return 2 }
			i += 1
			opts.base_url = args[i]
		case "--progress":
			emit_progress_lines = true
		case "--all-sections":
			// All sections (including f16 matrices for the default Metal backend) are always written.
		case:
			fmt.eprintf("unknown flag: %s\n", args[i])
			return 2
		}
	}

	sync.atomic_store_explicit(&g_fetch_cancel, 0, .Release)
	opts.cancel = &g_fetch_cancel
	pp := Progress_Printer{last_pct = -1}
	if emit_progress_lines {
		opts.on_progress = on_cli_progress
		opts.progress_user = &pp
	}

	sa := posix.sigaction_t{sa_handler = on_fetch_signal}
	_ = posix.sigemptyset(&sa.sa_mask)
	old_int, old_term: posix.sigaction_t
	has_int := posix.sigaction(.SIGINT, &sa, &old_int) == .OK
	has_term := posix.sigaction(.SIGTERM, &sa, &old_term) == .OK
	defer {
		if has_int { _ = posix.sigaction(.SIGINT, &old_int, nil) }
		if has_term { _ = posix.sigaction(.SIGTERM, &old_term, nil) }
	}

	return run_fetch_with_bindings(default_adapters(), target, opts, emit_progress_lines)
}

run_fetch_with_bindings :: proc(bindings: []Adapter_Binding, target: string, base_opts: Fetch_Options, emit_progress_lines := false) -> int {
	names, ok := resolve_target_models(target, base_opts.manifest_path)
	if !ok {
		if emit_progress_lines {
			fmt.printf("ERROR not_found cannot resolve models from %s\n", base_opts.manifest_path)
		}
		fmt.eprintf("konbu-model fetch failed: cannot resolve models from %s\n", base_opts.manifest_path)
		return 1
	}
	defer destroy_string_slice(names)

	converters := build_converter_entries(bindings)
	defer delete(converters)

	for nm in names {
		if base_opts.cancel != nil && sync.atomic_load_explicit(base_opts.cancel, .Acquire) != 0 {
			if emit_progress_lines {
				fmt.println("CANCELLED")
			}
			fmt.eprintln("konbu-model fetch cancelled")
			return FETCH_EXIT_CANCELLED
		}
		opts := base_opts
		opts.model_name = nm
		opts.converters = converters

		res := fetch_model(opts)
		defer delete(res.err_msg)
		if !res.ok {
			if res.busy {
				if emit_progress_lines {
					fmt.println("BUSY")
				}
				fmt.eprintln("konbu-model fetch busy: another download is already in progress")
				return FETCH_EXIT_BUSY
			}
			if res.cancelled {
				if emit_progress_lines {
					fmt.println("CANCELLED")
				}
				fmt.eprintln("konbu-model fetch cancelled")
				return FETCH_EXIT_CANCELLED
			}
			if emit_progress_lines {
				fmt.printf("ERROR %s %s\n", classify_fetch_error(res.err_msg), res.err_msg)
			}
			fmt.eprintf("konbu-model fetch failed: %s\n", res.err_msg)
			return 1
		}
		stats := res.stats
		if emit_progress_lines {
			fmt.printf("DONE %d %d\n", stats.file_bytes, stats.total_tensors)
		} else {
			fmt.printf(
				"Fetched and converted %s -> %s/%s/konbu.weights (%d bytes, %d tensors)\n",
				nm, opts.out_dir, nm, stats.file_bytes, stats.total_tensors,
			)
			fmt.printf(
				"Rounded/quantized values: %d total (matrices=%d)\n",
				stats.rounded_values, stats.rounded_matrices,
			)
		}
	}
	return 0
}

@(private = "file")
create_bad_weight_fixtures :: proc(valid_w, trunc_w, wrong_w: string) -> bool {
	cpath, _ := strings.clone_to_cstring(valid_w, context.allocator)
	defer delete(cpath)
	fd := posix.open(cpath, {})
	if fd < 0 {
		fmt.eprintf("cannot open %s (run `mise run model:fetch` first)\n", valid_w)
		return false
	}
	hdr_sample := make([]u8, COMMON_PAGE_SIZE + 128)
	defer delete(hdr_sample)
	n_read := posix.read(fd, raw_data(hdr_sample), uint(len(hdr_sample)))
	_ = posix.close(fd)
	if n_read < 48 {
		fmt.eprintln("cannot read weights header")
		return false
	}

	trunc_len := min(int(n_read), COMMON_PAGE_SIZE + 64)
	if trunc_len >= int(n_read) && int(n_read) > 48 {
		trunc_len = int(n_read) / 2
	}
	if os.write_entire_file(trunc_w, hdr_sample[:trunc_len]) != nil {
		return false
	}

	wrong_len := min(int(n_read), COMMON_PAGE_SIZE)
	wrong_buf := make([]u8, wrong_len)
	defer delete(wrong_buf)
	copy(wrong_buf, hdr_sample[:wrong_len])
	for i in 16 ..< 48 {
		wrong_buf[i] = 0
	}
	copy(wrong_buf[16:48], "other-adapter")
	return os.write_entire_file(wrong_w, wrong_buf) == nil
}

run_conformance_with_bindings :: proc(
	bindings: []Adapter_Binding,
	model_name: string,
	dir: string,
	iters: int,
	check_metal: bool = true,
) -> int {
	valid_dir, _ := filepath.join({dir, model_name}, context.allocator)
	defer delete(valid_dir)
	valid_w, _ := filepath.join({valid_dir, "konbu.weights"}, context.allocator)
	defer delete(valid_w)

	ad_name, ad_ok := detect_weights_adapter(valid_dir, context.allocator)
	if !ad_ok {
		fmt.eprintf("cannot detect adapter for %s\n", valid_dir)
		return 1
	}
	defer delete(ad_name)

	binding, found := find_adapter(bindings, ad_name)
	if !found {
		reg := format_registered_adapters(bindings)
		defer delete(reg)
		fmt.eprintf("unsupported adapter %q for %s (registered: %s)\n", ad_name, model_name, reg)
		return 1
	}

	tmp_dir, terr := os.make_directory_temp("", "konbu-conf-*", context.allocator)
	if terr != nil {
		fmt.eprintf("failed making temp dir: %v\n", terr)
		return 1
	}
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	missing_dir, _ := filepath.join({tmp_dir, "missing"}, context.allocator)
	trunc_dir, _ := filepath.join({tmp_dir, "trunc"}, context.allocator)
	wrong_dir, _ := filepath.join({tmp_dir, "wrong"}, context.allocator)
	defer {
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}
	_ = os.make_directory(trunc_dir)
	_ = os.make_directory(wrong_dir)

	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"}, context.allocator)
	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"}, context.allocator)
	defer {
		delete(trunc_w)
		delete(wrong_w)
	}
	if !create_bad_weight_fixtures(valid_w, trunc_w, wrong_w) {
		return 1
	}

	cfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}

	// 1. Accelerate conformance.
	acc_ad, ha_chk, err_a, ok_a_open := open_checked_backend(binding, .Accelerate, valid_dir)
	defer delete(err_a)
	if !ok_a_open {
		fmt.eprintf("FAIL %s accelerate open: %s\n", model_name, err_a)
		return 1
	}
	acc_ad.close(ha_chk)
	fmt.printf("Running conformance on %s (%s accelerate)...\n", model_name, binding.adapter)
	ok_a, msg_a := model.run_conformance(acc_ad, cfg)
	defer delete(msg_a)
	if !ok_a {
		fmt.eprintf("FAIL %s accelerate conformance: %s\n", binding.adapter, msg_a)
		return 1
	}
	fmt.printf("PASS %s accelerate conformance\n", binding.adapter)

	// 2. Plain conformance.
	pln_ad, hp_chk, err_p, ok_p_open := open_checked_backend(binding, .Plain, valid_dir)
	defer delete(err_p)
	if !ok_p_open {
		fmt.eprintf("FAIL %s plain open: %s\n", model_name, err_p)
		return 1
	}
	pln_ad.close(hp_chk)
	fmt.printf("Running conformance on %s (%s plain)...\n", model_name, binding.adapter)
	ok_p, msg_p := model.run_conformance(pln_ad, cfg)
	defer delete(msg_p)
	if !ok_p {
		fmt.eprintf("FAIL %s plain conformance: %s\n", binding.adapter, msg_p)
		return 1
	}
	fmt.printf("PASS %s plain conformance\n", binding.adapter)

	// 3. Metal conformance (macOS).
	when ODIN_OS == .Darwin {
		if check_metal {
			mtl_ad, hm_chk, err_m, ok_m_open := open_checked_backend(binding, .Metal, valid_dir)
			defer delete(err_m)
			if !ok_m_open {
				fmt.eprintf("FAIL %s metal open check: %s\n", binding.adapter, err_m)
				return 1
			}
			open_cbs := binding_command_buffers(binding, hm_chk)
			zc := binding_zero_copy(binding, hm_chk)
			mtl_ad.close(hm_chk)
			if open_cbs != 0 {
				fmt.eprintf("FAIL %s metal open check: open_cbs=%d != 0\n", binding.adapter, open_cbs)
				return 1
			}
			fmt.printf("Running conformance on %s (%s metal)...\n", model_name, binding.adapter)
			ok_m, msg_m := model.run_conformance(mtl_ad, cfg)
			defer delete(msg_m)
			if !ok_m {
				fmt.eprintf("FAIL %s metal conformance: %s\n", binding.adapter, msg_m)
				return 1
			}
			fmt.printf("PASS %s metal conformance (zero_copy=%v, open_cbs=%d)\n", binding.adapter, zc, open_cbs)
		}
	}

	// 4. Cross-backend 16-candidate agreement check.
	_, ha, ea_msg, oka := open_checked_backend(binding, .Accelerate, valid_dir)
	defer delete(ea_msg)
	if !oka {
		fmt.eprintf("open accelerate failed: %s\n", ea_msg)
		return 1
	}
	defer acc_ad.close(ha)

	_, hp, ep_msg, okp := open_checked_backend(binding, .Plain, valid_dir)
	defer delete(ep_msg)
	if !okp {
		fmt.eprintf("open plain failed: %s\n", ep_msg)
		return 1
	}
	defer pln_ad.close(hp)

	cands_16 := [model.MAX_CANDIDATES]string{
		"橋を渡る", "端を渡る", "箸を渡る", "はしを渡る",
		"橋をわたる", "端をわたる", "箸をわたる", "はしをわたる",
		"橋を渡った", "端を渡った", "箸を渡った", "はしを渡った",
		"橋渡る", "端渡る", "箸渡る", "ハシヲワタル",
	}
	cancel: u32 = 0
	bench_req := model.Request{
		left       = "川の近くまで歩いて",
		right      = "前に一度立ち止まった。",
		reading    = "はしをわたる",
		candidates = cands_16[:],
	}
	cross_backend_budget := i64(180 * time.Second) if binding.slow_plain_cpu else i64(60 * time.Second)
	out_acc: [model.MAX_CANDIDATES]model.Score
	out_pln: [model.MAX_CANDIDATES]model.Score
	bench_req.deadline = time.Tick{_nsec = time.tick_now()._nsec + cross_backend_budget}
	if st := acc_ad.score(ha, bench_req, &cancel, out_acc[:]); st != .Done {
		fmt.eprintf("FAIL %s accelerate 16-cand score (status=%v)\n", binding.adapter, st)
		return 1
	}
	bench_req.deadline = time.Tick{_nsec = time.tick_now()._nsec + cross_backend_budget}
	if st := pln_ad.score(hp, bench_req, &cancel, out_pln[:]); st != .Done {
		fmt.eprintf("FAIL %s plain 16-cand score (status=%v)\n", binding.adapter, st)
		return 1
	}
	max_diff := f32(0)
	for i in 0 ..< model.MAX_CANDIDATES {
		d := math.abs(out_acc[i].log_prob - out_pln[i].log_prob)
		if math.is_nan(d) || d > max_diff {
			max_diff = d
		}
	}
	fmt.printf("%s Plain vs Accelerate 16-candidate max |log_prob diff| = %.6e\n", binding.adapter, max_diff)
	if math.is_nan(max_diff) || max_diff > 1e-3 {
		fmt.eprintf("FAIL %s plain vs accelerate diff %.6e > 1e-3\n", binding.adapter, max_diff)
		return 1
	}

	when ODIN_OS == .Darwin {
		if check_metal {
			mtl_ad2, hm, em_msg, okm := open_checked_backend(binding, .Metal, valid_dir)
			defer delete(em_msg)
			if !okm {
				fmt.eprintf("open metal failed: %s\n", em_msg)
				return 1
			}
			defer mtl_ad2.close(hm)
			out_mtl: [model.MAX_CANDIDATES]model.Score
			bench_req.deadline = time.Tick{_nsec = time.tick_now()._nsec + cross_backend_budget}
			if st := mtl_ad2.score(hm, bench_req, &cancel, out_mtl[:]); st != .Done {
				fmt.eprintf("FAIL %s metal 16-cand score (status=%v)\n", binding.adapter, st)
				return 1
			}
			max_diff_m := f32(0)
			for i in 0 ..< model.MAX_CANDIDATES {
				d := math.abs(out_acc[i].log_prob - out_mtl[i].log_prob)
				if math.is_nan(d) || d > max_diff_m {
					max_diff_m = d
				}
			}
			cbs := binding_last_command_buffers(binding, hm)
			fmt.printf("%s Metal vs Accelerate 16-candidate max |log_prob diff| = %.6e (cbs=%d)\n", binding.adapter, max_diff_m, cbs)
			if math.is_nan(max_diff_m) || max_diff_m > 1e-3 {
				fmt.eprintf("FAIL %s metal vs accelerate diff %.6e > 1e-3\n", binding.adapter, max_diff_m)
				return 1
			}
			max_cbs := binding.max_score_command_buffers if binding.max_score_command_buffers > 0 else 1
			if cbs == 0 || cbs > max_cbs {
				fmt.eprintf("FAIL %s metal 16-cand command buffers %d not in 1..%d\n", binding.adapter, cbs, max_cbs)
				return 1
			}
		}
	}

	// 5. Optional adapter-specific extra conformance checks (e.g. gpt2 right-context & 5-beam checks).
	if binding.extra_conformance != nil {
		if !binding.extra_conformance(binding, valid_dir, iters) {
			return 1
		}
	}
	return 0
}

@(private = "file")
cmd_conformance :: proc(args: []string) -> int {
	if len(args) < 1 {
		fmt.eprintln("usage: konbu-model conformance NAME|all [--dir DIR] [--manifest PATH] [--iters N]")
		return 2
	}
	target := args[0]
	dir := ".raven/models"
	manifest_path := "models/models.json"
	iters := 25
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--dir":
			if i + 1 >= len(args) { return 2 }
			i += 1
			dir = args[i]
		case "--manifest":
			if i + 1 >= len(args) { return 2 }
			i += 1
			manifest_path = args[i]
		case "--iters":
			if i + 1 >= len(args) { return 2 }
			i += 1
			v, ok := strconv.parse_int(args[i])
			if !ok || v <= 0 { return 2 }
			iters = v
		case:
			fmt.eprintf("unknown flag: %s\n", args[i])
			return 2
		}
	}

	names, ok := resolve_target_models(target, manifest_path)
	if !ok {
		fmt.eprintf("cannot resolve models from %s\n", manifest_path)
		return 1
	}
	defer destroy_string_slice(names)

	bindings := default_adapters()
	for nm in names {
		rc := run_conformance_with_bindings(bindings, nm, dir, iters)
		if rc != 0 {
			return rc
		}
	}
	return 0
}

run_parity_eval_with_bindings :: proc(
	bindings: []Adapter_Binding,
	model_name: string,
	dir: string,
	kind: Backend_Kind,
	reuse: bool,
	prompts_path: string,
	out_path: string,
	open_opts: Open_Backend_Options = {},
) -> int {
	model_dir, _ := filepath.join({dir, model_name}, context.allocator)
	defer delete(model_dir)

	ad_name, ad_ok := detect_weights_adapter(model_dir, context.allocator)
	if !ad_ok {
		fmt.eprintf("cannot detect adapter in %s\n", model_dir)
		return 1
	}
	defer delete(ad_name)

	binding, found := find_adapter(bindings, ad_name)
	if !found {
		reg := format_registered_adapters(bindings)
		defer delete(reg)
		fmt.eprintf("unsupported adapter %q for %s (registered: %s)\n", ad_name, model_name, reg)
		return 1
	}

	sess, open_err, open_ok := open_checked_parity(binding, kind, model_dir, open_opts)
	defer delete(open_err)
	if !open_ok {
		fmt.eprintf("parity-eval open failed: %s\n", open_err)
		return 1
	}
	defer if sess.close != nil {
		sess.close(&sess)
	}

	p_data, rerr := os.read_entire_file_from_path(prompts_path, context.allocator)
	if rerr != nil {
		fmt.eprintf("read prompts failed: %v\n", rerr)
		return 1
	}
	defer delete(p_data, context.allocator)

	cout, _ := strings.clone_to_cstring(out_path, context.allocator)
	defer delete(cout)
	fd := posix.open(cout, {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR, .IRGRP, .IROTH})
	if fd < 0 {
		fmt.eprintf("cannot create %s\n", out_path)
		return 1
	}
	defer _ = posix.close(fd)

	logits := make([]f32, sess.vocab_size)
	defer delete(logits)
	toks: [256]u32

	write_exact :: proc(fd: posix.FD, b: []u8) -> bool {
		rem := b
		for len(rem) > 0 {
			n := posix.write(fd, raw_data(rem), uint(len(rem)))
			if n <= 0 { return false }
			rem = rem[int(n):]
		}
		return true
	}

	text := string(p_data)
	count := 0
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		n, ok := bpe.encode(sess.tok, line, toks[:])
		if !ok || n == 0 {
			fmt.eprintf("encode failed on prompt %d\n", count)
			return 1
		}
		if !sess.forward_raw(&sess, toks[:n], reuse, logits) {
			fmt.eprintf("forward failed on prompt %d (len=%d)\n", count, n)
			return 1
		}
		argmax_id := argmax_f32(logits)

		hdr_rec := [2]u32{u32(n), argmax_id}
		if !write_exact(fd, mem.slice_to_bytes(hdr_rec[:])) ||
		   !write_exact(fd, mem.slice_to_bytes(toks[:n])) ||
		   !write_exact(fd, mem.slice_to_bytes(logits)) {
			fmt.eprintln("write parity output failed")
			return 1
		}
		count += 1
	}
	fmt.printf("Evaluated %d prompts (%s, reuse=%v) -> %s\n", count, backend_kind_label(kind), reuse, out_path)
	return 0
}

@(private = "file")
cmd_parity_eval :: proc(args: []string) -> int {
	if len(args) < 1 {
		fmt.eprintln("usage: konbu-model parity-eval NAME [--dir DIR] [--backend accelerate|plain|metal] [--reuse] --prompts PATH --out PATH")
		return 2
	}
	model_name := args[0]
	dir := ".raven/models"
	kind := Backend_Kind.Accelerate
	reuse := false
	prompts_path := ""
	out_path := ""

	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--dir":
			if i + 1 >= len(args) { return 2 }
			i += 1
			dir = args[i]
		case "--backend":
			if i + 1 >= len(args) { return 2 }
			i += 1
			parsed, pok := parse_backend_name(args[i])
			if !pok {
				fmt.eprintf("unknown backend %q\n", args[i])
				return 2
			}
			kind = parsed
		case "--reuse":
			reuse = true
		case "--prompts":
			if i + 1 >= len(args) { return 2 }
			i += 1
			prompts_path = args[i]
		case "--out":
			if i + 1 >= len(args) { return 2 }
			i += 1
			out_path = args[i]
		case:
			fmt.eprintf("unknown flag: %s\n", args[i])
			return 2
		}
	}
	if len(prompts_path) == 0 || len(out_path) == 0 {
		fmt.eprintln("must specify --prompts and --out")
		return 2
	}

	return run_parity_eval_with_bindings(default_adapters(), model_name, dir, kind, reuse, prompts_path, out_path)
}

run_tokenize_with_bindings :: proc(
	bindings: []Adapter_Binding,
	model_name: string,
	dir: string,
	in_path: string,
	out_path: string,
) -> int {
	model_dir, _ := filepath.join({dir, model_name}, context.allocator)
	defer delete(model_dir)
	ad_name, ad_ok := detect_weights_adapter(model_dir, context.allocator)
	if !ad_ok {
		fmt.eprintf("cannot detect adapter in %s\n", model_dir)
		return 1
	}
	defer delete(ad_name)

	binding, found := find_adapter(bindings, ad_name)
	if !found {
		reg := format_registered_adapters(bindings)
		defer delete(reg)
		fmt.eprintf("unsupported adapter %q for %s (registered: %s)\n", ad_name, model_name, reg)
		return 1
	}
	if binding.open_tokenizer == nil {
		fmt.eprintf("adapter %q has no tokenizer opener\n", ad_name)
		return 1
	}

	ts, err_msg, ok := binding.open_tokenizer(model_dir, context.allocator)
	defer delete(err_msg)
	if !ok {
		fmt.eprintf("open tokenizer failed: %s\n", err_msg)
		return 1
	}
	defer if ts.close != nil {
		ts.close(&ts)
	}

	in_data, rerr := os.read_entire_file_from_path(in_path, context.allocator)
	if rerr != nil {
		fmt.eprintf("read input failed: %v\n", rerr)
		return 1
	}
	defer delete(in_data, context.allocator)

	b := strings.builder_make(0, len(in_data) * 4, context.allocator)
	defer strings.builder_destroy(&b)

	toks: [1024]u32
	text := string(in_data)
	for line in strings.split_lines_iterator(&text) {
		n, eok := bpe.encode(ts.tok, line, toks[:])
		if !eok {
			fmt.eprintln("encode failed")
			return 1
		}
		for i in 0 ..< n {
			if i > 0 { strings.write_byte(&b, ' ') }
			fmt.sbprintf(&b, "%d", toks[i])
		}
		strings.write_byte(&b, '\n')
	}

	if os.write_entire_file(out_path, transmute([]u8)strings.to_string(b)) != nil {
		fmt.eprintln("write output failed")
		return 1
	}
	return 0
}

@(private = "file")
cmd_tokenize :: proc(args: []string) -> int {
	if len(args) < 1 {
		fmt.eprintln("usage: konbu-model tokenize NAME [--dir DIR] --in PATH --out PATH")
		return 2
	}
	model_name := args[0]
	dir := ".raven/models"
	in_path := ""
	out_path := ""
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--dir":
			if i + 1 >= len(args) { return 2 }
			i += 1
			dir = args[i]
		case "--in":
			if i + 1 >= len(args) { return 2 }
			i += 1
			in_path = args[i]
		case "--out":
			if i + 1 >= len(args) { return 2 }
			i += 1
			out_path = args[i]
		case:
			return 2
		}
	}
	if len(in_path) == 0 || len(out_path) == 0 {
		return 2
	}

	return run_tokenize_with_bindings(default_adapters(), model_name, dir, in_path, out_path)
}

run_clean :: proc(
	opts: model_fetch.Clean_Options,
	do_delete: bool,
) -> int {
	clean_opts := opts
	if len(clean_opts.converters) == 0 {
		clean_opts.converters = model_fetch.default_converters()
	}

	plan := model_fetch.plan_clean(clean_opts, context.allocator)
	defer model_fetch.destroy_clean_plan(&plan)
	if !plan.ok {
		fmt.eprintf("konbu-model clean failed: %s\n", plan.err_msg)
		return 1
	}

	for it in plan.items {
		sz_h := model_fetch.format_clean_bytes(it.size, context.allocator)
		fmt.printf(
			"%s\t%d B (%s)\t%s\n",
			it.rel_path,
			it.size,
			sz_h,
			model_fetch.clean_reason_label(it.reason),
		)
		delete(sz_h)
	}
	for sk in plan.skips {
		fmt.printf("Skipped %s: %s\n", sk.model_name, sk.reason)
	}

	if len(plan.items) == 0 {
		fmt.printf("Nothing to clean in %s.\n", plan.models_dir)
		return 0
	}

	tot_h := model_fetch.format_clean_bytes(plan.total_bytes, context.allocator)
	defer delete(tot_h)

	if !do_delete {
		fmt.printf(
			"Total: %d item(s), %d bytes (%s). Run with --delete to remove.\n",
			len(plan.items), plan.total_bytes, tot_h,
		)
		return 0
	}

	res := model_fetch.execute_clean(&plan, context.allocator)
	defer model_fetch.destroy_clean_delete_result(&res)

	del_h := model_fetch.format_clean_bytes(res.deleted_bytes, context.allocator)
	defer delete(del_h)
	fmt.printf("Deleted %d item(s), %d bytes (%s).\n", res.deleted_count, res.deleted_bytes, del_h)
	for fl in res.failures {
		fmt.eprintf("Failed to delete %s: %s\n", fl.rel_path, fl.err_msg)
	}
	return 0 if res.ok else 1
}

@(private)
resolve_clean_defaults :: proc(
	dir_arg: string,
	manifest_arg: string,
	settings_arg: string,
	allocator := context.allocator,
) -> (models_dir: string, manifest_path: string, settings_path: string) {
	// Resolve manifest path: explicit flag -> repo models/models.json -> bundled Resources/models.json.
	if len(manifest_arg) > 0 {
		manifest_path = strings.clone(manifest_arg, allocator)
	} else if os.exists("models/models.json") {
		manifest_path = strings.clone("models/models.json", allocator)
	} else {
		bundled := ""
		if len(os.args) > 0 && len(os.args[0]) > 0 {
			exe_dir := filepath.dir(os.args[0])
			if cand, jerr := filepath.join({exe_dir, "..", "Resources", "models.json"}, allocator); jerr == nil {
				if os.exists(cand) {
					bundled = cand
				} else {
					delete(cand, allocator)
				}
			}
		}
		if len(bundled) > 0 {
			manifest_path = bundled
		} else {
			manifest_path = strings.clone("models/models.json", allocator)
		}
	}

	// Resolve models_dir and settings_path without ever touching ~/Library when inside the repo or under KONBU_HOME.
	if len(dir_arg) > 0 {
		models_dir = strings.clone(dir_arg, allocator)
		if len(settings_arg) > 0 {
			settings_path = strings.clone(settings_arg, allocator)
		} else {
			parent := filepath.dir(strings.trim_right(dir_arg, "/"))
			if len(parent) > 0 && parent != "." {
				if cand, jerr := filepath.join({parent, "settings.json"}, allocator); jerr == nil {
					if os.exists(cand) {
						settings_path = cand
					} else {
						delete(cand, allocator)
					}
				}
			}
		}
		return
	}

	if kh, kh_ok := os.lookup_env("KONBU_HOME", allocator); kh_ok {
		defer delete(kh, allocator)
		trimmed := strings.trim_space(kh)
		if len(trimmed) > 0 {
			models_dir, _ = filepath.join({trimmed, "models"}, allocator)
			if len(settings_arg) > 0 {
				settings_path = strings.clone(settings_arg, allocator)
			} else {
				settings_path, _ = filepath.join({trimmed, "settings.json"}, allocator)
			}
			return
		}
	}

	if os.exists(".raven/models") || os.exists("models/models.json") {
		models_dir = strings.clone(".raven/models", allocator)
		if len(settings_arg) > 0 {
			settings_path = strings.clone(settings_arg, allocator)
		}
		return
	}

	if home, h_ok := os.lookup_env("HOME", allocator); h_ok {
		defer delete(home, allocator)
		trimmed := strings.trim_space(home)
		if len(trimmed) > 0 {
			models_dir, _ = filepath.join({trimmed, "Library", "Application Support", "konbu", "models"}, allocator)
			if len(settings_arg) > 0 {
				settings_path = strings.clone(settings_arg, allocator)
			} else {
				settings_path, _ = filepath.join({trimmed, "Library", "Application Support", "konbu", "settings.json"}, allocator)
			}
			return
		}
	}

	models_dir = strings.clone(".raven/models", allocator)
	if len(settings_arg) > 0 {
		settings_path = strings.clone(settings_arg, allocator)
	}
	return
}

@(private = "file")
cmd_clean :: proc(args: []string) -> int {
	dir_arg := ""
	manifest_arg := ""
	settings_arg := ""
	named_model := ""
	do_delete := false

	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--dir":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --dir"); return 2 }
			i += 1
			dir_arg = args[i]
		case "--manifest":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --manifest"); return 2 }
			i += 1
			manifest_arg = args[i]
		case "--settings":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --settings"); return 2 }
			i += 1
			settings_arg = args[i]
		case "--model":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --model"); return 2 }
			i += 1
			if len(named_model) > 0 {
				fmt.eprintln("at most one model name may be specified")
				return 2
			}
			named_model = args[i]
		case "--delete":
			do_delete = true
		case "-h", "--help":
			fmt.eprintln("usage: konbu-model clean [NAME] [--dir DIR] [--manifest PATH] [--settings PATH] [--delete]")
			return 0
		case:
			if strings.has_prefix(args[i], "-") {
				fmt.eprintf("unknown flag: %s\n", args[i])
				return 2
			}
			if len(named_model) > 0 {
				fmt.eprintf("unexpected extra argument: %s\n", args[i])
				return 2
			}
			named_model = args[i]
		}
	}

	models_dir, manifest_path, settings_path := resolve_clean_defaults(dir_arg, manifest_arg, settings_arg)
	defer {
		delete(models_dir)
		delete(manifest_path)
		delete(settings_path)
	}

	chosen := model_fetch.read_chosen_model_from_settings(settings_path)
	defer delete(chosen)

	return run_clean(model_fetch.Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = chosen,
		named_model   = named_model,
	}, do_delete)
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: konbu-model <list|fetch|clean|conformance|parity-eval|tokenize|bench> ...")
		os.exit(2)
	}
	cmd := os.args[1]
	rest := os.args[2:]
	code := 0
	switch cmd {
	case "list":
		code = cmd_list(rest)
	case "fetch":
		code = cmd_fetch(rest)
	case "clean":
		code = cmd_clean(rest)
	case "conformance":
		code = cmd_conformance(rest)
	case "parity-eval":
		code = cmd_parity_eval(rest)
	case "tokenize":
		code = cmd_tokenize(rest)
	case "bench":
		code = cmd_bench(rest)
	case:
		fmt.eprintf("unknown subcommand: %s\n", cmd)
		code = 2
	}
	os.exit(code)
}

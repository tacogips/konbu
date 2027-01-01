#+build darwin
package konbu_app

import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

foreign import libc "system:c"

@(private = "file")
RUSAGE_INFO_V4 :: c.int(4)

@(private = "file", default_calling_convention = "c")
foreign libc {
	getpid :: proc() -> c.int ---
	proc_pid_rusage :: proc(pid: c.int, flavor: c.int, buffer: rawptr) -> c.int ---
	getloadavg :: proc(loadavg: [^]f64, nelem: c.int) -> c.int ---
}

@(private = "package")
DECIMAL_MB_BYTES :: u64(1_000_000)
@(private = "file")
DICT_FOOTPRINT_GATE_BYTES :: u64(60) * DECIMAL_MB_BYTES
@(private = "file")
DICT_FOOTPRINT_TARGET_BYTES :: u64(40) * DECIMAL_MB_BYTES
@(private = "package")
MODEL_FOOTPRINT_GATE_BYTES :: u64(160) * DECIMAL_MB_BYTES
@(private = "file")
MODEL_FOOTPRINT_TARGET_BYTES :: u64(110) * DECIMAL_MB_BYTES

@(private = "file")
BENCH_KEYS_PER_RUN :: 300
@(private = "file")
BENCH_ALTERNATING_PAIRS :: 4

@(private = "package")
Proc_Metrics :: struct {
	phys_footprint_bytes: u64,
	rss_bytes:            u64,
	load_1m:              f64,
	load_5m:              f64,
	load_15m:             f64,
	ok:                   bool,
}

@(private = "package")
read_proc_metrics :: proc() -> Proc_Metrics {
	out := Proc_Metrics{}
	buf: [512]u8
	if proc_pid_rusage(getpid(), RUSAGE_INFO_V4, raw_data(buf[:])) == 0 {
		rss: u64
		phys: u64
		mem.copy(&rss, &buf[64], size_of(u64))
		mem.copy(&phys, &buf[72], size_of(u64))
		out.rss_bytes = rss
		out.phys_footprint_bytes = phys
		out.ok = true
	}
	loads: [3]f64
	if getloadavg(raw_data(loads[:]), 3) == 3 {
		out.load_1m = loads[0]
		out.load_5m = loads[1]
		out.load_15m = loads[2]
	}
	return out
}

// Adapter that never returns from `score` until explicitly released after all 300 keys finish (design 16, S08 #3).
@(private = "file")
Blocking_Bench_Control :: struct {
	mu:            sync.Mutex,
	cond:          sync.Cond,
	score_entered: bool,
	score_exited:  bool,
	release:       bool,
	score_calls:   int,
	open_calls:    int,
	close_calls:   int,
}

@(private = "file")
g_bench_block_ctrl: ^Blocking_Bench_Control

@(private = "file")
blocking_open :: proc(dir: string, allocator: mem.Allocator) -> (model.Handle, model.Error) {
	_ = dir
	_ = allocator
	ctrl := g_bench_block_ctrl
	if ctrl == nil {
		return nil, .Device
	}
	sync.mutex_lock(&ctrl.mu)
	ctrl.open_calls += 1
	sync.mutex_unlock(&ctrl.mu)
	return model.Handle(rawptr(ctrl)), .None
}

@(private = "file")
blocking_close :: proc(h: model.Handle) {
	ctrl := (^Blocking_Bench_Control)(h)
	if ctrl == nil {
		return
	}
	sync.mutex_lock(&ctrl.mu)
	ctrl.close_calls += 1
	sync.mutex_unlock(&ctrl.mu)
}

@(private = "file")
blocking_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{
		name             = "blocking-bench",
		max_tokens       = 256,
		weights_bytes    = 0,
		backend          = "mock",
		rank_deadline_ms = 60,
	}
}

@(private = "file")
blocking_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = r
	_ = cancel
	_ = out
	ctrl := (^Blocking_Bench_Control)(h)
	if ctrl == nil {
		return .Failed
	}
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_calls += 1
	ctrl.score_entered = true
	sync.cond_broadcast(&ctrl.cond)
	for !ctrl.release {
		sync.cond_wait(&ctrl.cond, &ctrl.mu)
	}
	ctrl.score_exited = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
	return .Cancelled
}

@(private = "file")
blocking_bench_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = "blocking-bench",
		rank_deadline_ms = 60,
		open             = blocking_open,
		close            = blocking_close,
		info             = blocking_info,
		score            = blocking_score,
	}
}

@(private = "file")
build_300_key_workload :: proc(typing_path: string) -> ([dynamic]engine.Key, bool) {
	rows, raw_data, ok := load_typing_rows(typing_path)
	if !ok || len(rows) == 0 {
		return nil, false
	}
	defer delete(rows)
	defer delete(raw_data)

	keys, kerr := make([dynamic]engine.Key, 0, BENCH_KEYS_PER_RUN)
	if kerr != .None {
		return nil, false
	}
	row_idx := 0
	for len(keys) < BENCH_KEYS_PER_RUN {
		row := rows[row_idx % len(rows)]
		row_idx += 1
		for bi in 0 ..< len(row.keys) {
			if len(keys) >= BENCH_KEYS_PER_RUN {
				break
			}
			append(&keys, engine.Key{kind = .Char, r = rune(row.keys[bi])})
		}
		if len(keys) < BENCH_KEYS_PER_RUN {
			append(&keys, engine.Key{kind = .Enter})
		}
	}
	return keys, true
}

@(private = "file")
run_300_keys_pass :: proc(
	eng: ^engine.Engine,
	keys: []engine.Key,
	with_blocking_model: bool,
	latencies_ns: ^[dynamic]i64,
	record: bool,
) -> (final_text: string, finished_while_blocked: int, adapter_blocked_at_end: bool, path_ok_fails: u64, ok: bool) {
	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return "", 0, false, 0, false
	}
	defer imk.runtime_destroy()
	_ = imk.ensure_predict_ready(imk.runtime_table())

	ctrl_block: Blocking_Bench_Control
	if with_blocking_model {
		g_bench_block_ctrl = &ctrl_block
		if !imk.session_table_configure_model(imk.runtime_table(), imk.Model_Host_Config{
			enabled = true,
			initial_model = worker.Model_Config{
				adapter = blocking_bench_adapter(),
				dir     = "blocked",
			},
			initial_model_name = "blocking-bench",
			use_context        = true,
		}) {
			g_bench_block_ctrl = nil
			return "", 0, false, 0, false
		}
	}
	defer if with_blocking_model {
		sync.mutex_lock(&ctrl_block.mu)
		ctrl_block.release = true
		sync.cond_broadcast(&ctrl_block.cond)
		sync.mutex_unlock(&ctrl_block.mu)
		imk.runtime_destroy()
		g_bench_block_ctrl = nil
	}

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return "", 0, false, 0, false
	}
	defer imk.fake_client_destroy(&fc)
	c := imk.fake_client_table(&fc)

	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		return "", 0, false, 0, false
	}
	defer imk.release_controller(ctrl)

	id := imk.controller_session_id(ctrl)
	_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
	imk.controller_activate(ctrl)

	if with_blocking_model {
		w := imk.session_table_worker(imk.runtime_table())
		if w == nil {
			return "", 0, false, 0, false
		}
		_, ready_ok := worker.wait_for_have(w, 1, 2 * time.Second)
		if !ready_ok {
			return "", 0, false, 0, false
		}
	}

	// Pre-create NSEvents outside the timed loop so timing measures KonbuInputController.handleEvent:client:
	// rather than NSEvent allocation jitter, while still exercising real NSEvent translation on every key.
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	events := make([]rawptr, len(keys))
	defer delete(events)
	for k, i in keys {
		events[i] = imk.make_key_event(k)
	}

	for ev in events {
		t0 := time.tick_now()
		_ = imk.controller_send_key_event(ctrl, ev)
		dt := time.duration_nanoseconds(time.tick_since(t0))
		if record {
			append(latencies_ns, dt)
		}
		if with_blocking_model {
			sync.mutex_lock(&ctrl_block.mu)
			still_unreleased := !ctrl_block.release && !ctrl_block.score_exited
			sync.mutex_unlock(&ctrl_block.mu)
			if still_unreleased {
				finished_while_blocked += 1
			}
		}
	}

	if with_blocking_model {
		// Wait briefly if the worker thread hasn't yet entered the first score call on a slow scheduler,
		// without releasing it, to confirm the blocking adapter is actively stuck in score.
		deadline := time.tick_add(time.tick_now(), 500 * time.Millisecond)
		sync.mutex_lock(&ctrl_block.mu)
		for !ctrl_block.score_entered {
			rem := time.tick_diff(time.tick_now(), deadline)
			if rem <= 0 {
				break
			}
			_ = sync.cond_wait_with_timeout(&ctrl_block.cond, &ctrl_block.mu, rem)
		}
		adapter_blocked_at_end = ctrl_block.score_entered && !ctrl_block.score_exited && !ctrl_block.release
		sync.mutex_unlock(&ctrl_block.mu)
	}

	// Commit any trailing composition so we compare final document text cleanly.
	imk.controller_commit(ctrl)

	if with_blocking_model {
		// Release the blocked adapter ONLY AFTER all 300 keys returned and state was checked.
		sync.mutex_lock(&ctrl_block.mu)
		ctrl_block.release = true
		sync.cond_broadcast(&ctrl_block.cond)
		sync.mutex_unlock(&ctrl_block.mu)
	}

	path_ok_fails = imk.runtime_table().total_path_ok_failures
	cloned, cerr := strings.clone(imk.fake_client_text(&fc))
	if cerr != .None {
		return "", finished_while_blocked, adapter_blocked_at_end, path_ok_fails, false
	}
	return cloned, finished_while_blocked, adapter_blocked_at_end, path_ok_fails, true
}

@(private = "package")
write_json_escaped_string :: proc(b: ^strings.Builder, s: string) {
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
Real_Model_Bench :: struct {
	measured:             bool,
	model_name:           string,
	backend:              string,
	live_reqs:            int,
	live_p50_ms:          f64,
	live_p95_ms:          f64,
	live_p99_ms:          f64,
	pause_reqs:           int,
	pause_p50_ms:         f64,
	pause_p95_ms:         f64,
	pause_p99_ms:         f64,
	app_live_reqs:        int,
	app_live_p50_ms:      f64,
	app_live_p95_ms:      f64,
	app_live_p99_ms:      f64,
	app_pause_reqs:       int,
	app_pause_p50_ms:     f64,
	app_pause_p95_ms:     f64,
	app_pause_p99_ms:     f64,
	metrics:              Proc_Metrics,
	peak_phys_bytes:      u64,
	peak_rss_bytes:       u64,
}

@(private = "file")
measure_footprint_with_real_model :: proc(
	eng: ^engine.Engine,
	keys: []engine.Key,
	model_dir: string,
	context_range: model.Context_Range = {},
) -> (res: Real_Model_Bench) {
	ctx_range := model.resolve_context_range(context_range)
	if len(model_dir) == 0 {
		return {}
	}
	wpath, jerr := filepath.join({model_dir, "konbu.weights"}, context.allocator)
	if jerr != .None {
		return {}
	}
	defer delete(wpath)
	if !os.exists(wpath) {
		return {}
	}

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return {}
	}
	defer imk.runtime_destroy()
	_ = imk.ensure_predict_ready(imk.runtime_table())

	base_name := filepath.base(strings.trim_right(model_dir, "/"))
	if len(base_name) == 0 {
		base_name = "genmai-90M"
	}

	if !imk.session_table_configure_model(imk.runtime_table(), imk.Model_Host_Config{
		enabled = true,
		initial_model = worker.Model_Config{
			adapter = gpt2_metal.adapter(),
			dir     = model_dir,
		},
		initial_model_name = base_name,
		use_context        = true,
		context_range      = ctx_range,
	}) {
		return {}
	}

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return {}
	}
	defer imk.fake_client_destroy(&fc)
	c := imk.fake_client_table(&fc)

	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		return {}
	}
	defer imk.release_controller(ctrl)

	id := imk.controller_session_id(ctrl)
	_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
	imk.controller_activate(ctrl)

	w := imk.session_table_worker(imk.runtime_table())
	if w == nil {
		return {}
	}
	snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
	if !rok || snap.model_state != .Ready {
		return {}
	}

	res.model_name = strings.clone(worker.snapshot_model_name(&snap)) if len(worker.snapshot_model_name(&snap)) > 0 else strings.clone(base_name)
	res.backend = strings.clone(worker.snapshot_backend(&snap)) if len(worker.snapshot_backend(&snap)) > 0 else strings.clone("metal")

	// Type 1,000+ keys (4 × 300 = 1,200 keys) with the real default model active,
	// pumping the main run loop periodically so real model results are delivered and applied,
	// then measure ri_phys_footprint and ri_resident_size (design 16).
	for pass in 0 ..< 4 {
		_ = pass
		for k, idx in keys {
			_ = send_key_event(ctrl, k)
			if (idx % 30) == 29 {
				imk.pump_main_runloop(0.005)
			}
		}
		imk.controller_commit(ctrl)
		imk.pump_main_runloop(0.02)
		cur := read_proc_metrics()
		if cur.ok {
			if cur.phys_footprint_bytes > res.peak_phys_bytes {
				res.peak_phys_bytes = cur.phys_footprint_bytes
			}
			if cur.rss_bytes > res.peak_rss_bytes {
				res.peak_rss_bytes = cur.rss_bytes
			}
		}
	}
	res.metrics = read_proc_metrics()
	if res.metrics.ok {
		if res.metrics.phys_footprint_bytes > res.peak_phys_bytes {
			res.peak_phys_bytes = res.metrics.phys_footprint_bytes
		}
		if res.metrics.rss_bytes > res.peak_rss_bytes {
			res.peak_rss_bytes = res.metrics.rss_bytes
		}
	}

	// 16 representative Japanese readings spanning short (10 kana), medium (20 kana),
	// long (40 kana), and multi-chunk (~65-80 kana) inputs for typed-key vs pause timing.
	readings := [16]string{
		"きょうはいいてんき",
		"はしをわたってえきへ",
		"かみをみじかくきった",
		"きかいがあればあいたい",
		"ていねいにてがみをかくことがすきです",
		"りょこうさきできねんしゃしんをとるよてい",
		"たいおんけいでねつをはかってやすむことにした",
		"しゅうまつにたかいやまへのぼるけいかくをたてる",
		"あめがはげしくふってきたのでかさをさしてえきまであるいていくことにしました",
		"かわがはんらんしてしゅうへんのどうろがかんすいしたためこうつうきせいがはじまった",
		"ないかのいしがかんじゃをみるびょういんへいってけんさけっかをきいてくるよていです",
		"かんきのためにまどをあけてくうきをいれかえてからかいぎをはじめることにしましょう",
		"ながいぶんしょうをながれのままにゅうりょくしているととちゅうからかくていされていくしくみになっているのでそのままつづけてうてます",
		"きょねんのなつにかぞくでほっかいどうへりょこうにいっておいしいらーめんやかいせんどんをたくさんたべたことがいまでもよいおもいでです",
		"あたらしいぷろじぇくとのせつめいかいをらいしゅうのげつようびのぜんごにひらいてたんとうしゃどうしですけじゅーるをかくにんします",
		"としょかんでかりたほんをきげんまでにかえしにいってからえきまえのしょてんでしんかんのしょうせつをかってかえるつもりです",
	}

	// Measure live and pause settlement latency directly through the real app path
	// (`KonbuInputController` + `worker.Worker` thread + real `genmai-90M`) on the 12
	// single-composition readings (10..40 kana) and live on all 16 readings before teardown.
	if entry, eok := imk.session_table_lookup(imk.runtime_table(), id); eok {
		app_live_ns := make([dynamic]i64, 0, 16)
		defer delete(app_live_ns)
		app_pause_ns := make([dynamic]i64, 0, 16)
		defer delete(app_pause_ns)

		for rd, ri in readings {
			is_long := ri >= 12
			ol := drive_app_row(imk.runtime_table(), ctrl, entry, id, "", "", rd, true, is_long)
			delete(ol.surface)
			append(&app_live_ns, ol.settle_ns)
			if !is_long {
				op := drive_app_row(imk.runtime_table(), ctrl, entry, id, "", "", rd, false, false)
				delete(op.surface)
				append(&app_pause_ns, op.settle_ns)
			}
			cur := read_proc_metrics()
			if cur.ok {
				if cur.phys_footprint_bytes > res.peak_phys_bytes {
					res.peak_phys_bytes = cur.phys_footprint_bytes
				}
				if cur.rss_bytes > res.peak_rss_bytes {
					res.peak_rss_bytes = cur.rss_bytes
				}
			}
		}
		res.app_live_reqs = len(app_live_ns)
		res.app_live_p50_ms, res.app_live_p95_ms, res.app_live_p99_ms, _ = percentiles_ms(app_live_ns[:])
		res.app_pause_reqs = len(app_pause_ns)
		res.app_pause_p50_ms, res.app_pause_p95_ms, res.app_pause_p99_ms, _ = percentiles_ms(app_pause_ns[:])
	}

	// Shut down controller/worker before opening a standalone handle for clean whole-request
	// typed-key (live=true) vs pause (live=false) timing (never holding two handles at once).
	imk.controller_will_close(ctrl)
	imk.runtime_destroy()

	adp := gpt2_metal.adapter()
	handle, herr := adp.open(model_dir, context.allocator)
	if herr == .None && handle != nil {
		defer adp.close(handle)

		// Warmup one request so one-time shader setup is excluded.
		engine.reset(eng)
		warm_res, werr := engine.convert_and_rank(
			eng,
			adp,
			handle,
			"",
			"",
			"きょうはいいてんき",
			engine.MAX_CANDIDATES,
			engine.default_rank_params(),
			0,
			check_feas = false,
			live = true,
			context_range = ctx_range,
		)
		if werr == .None {
			engine.free_convert_and_rank_result(&warm_res)
		}

		live_ns := make([dynamic]i64, 0, 256)
		defer delete(live_ns)
		pause_ns := make([dynamic]i64, 0, 32)
		defer delete(pause_ns)

		params := engine.default_rank_params()
		for rd in readings {
			// Pause (full conversion: Pass 1 + Round 2 + 5-beam generation when needed).
			engine.reset(eng)
			tp0 := time.tick_now()
			pr, perr := engine.convert_and_rank(
				eng,
				adp,
				handle,
				"",
				"",
				rd,
				engine.MAX_CANDIDATES,
				params,
				0,
				check_feas = false,
				live = false,
				context_range = ctx_range,
			)
			pdt := time.duration_nanoseconds(time.tick_since(tp0))
			if perr == .None {
				engine.free_convert_and_rank_result(&pr)
				append(&pause_ns, pdt)
			}

			// Typed keys (live=true): sample prefixes every 4 runes to reflect live incremental keystrokes.
			engine.reset(eng)
			off := 0
			rune_i := 0
			for off < len(rd) {
				b := rd[off]
				step := 1
				if b >= 0xF0 { step = 4 } else if b >= 0xE0 { step = 3 } else if b >= 0xC0 { step = 2 }
				if off + step > len(rd) { break }
				off += step
				rune_i += 1
				if rune_i >= 4 && (rune_i % 4 == 0 || off == len(rd)) {
					tl0 := time.tick_now()
					lr, lerr := engine.convert_and_rank(
						eng,
						adp,
						handle,
						"",
						"",
						rd[:off],
						engine.MAX_CANDIDATES,
						params,
						0,
						check_feas = false,
						live = true,
						context_range = ctx_range,
					)
					ldt := time.duration_nanoseconds(time.tick_since(tl0))
					if lerr == .None {
						engine.free_convert_and_rank_result(&lr)
						append(&live_ns, ldt)
					}
				}
			}

			cur := read_proc_metrics()
			if cur.ok {
				if cur.phys_footprint_bytes > res.peak_phys_bytes {
					res.peak_phys_bytes = cur.phys_footprint_bytes
				}
				if cur.rss_bytes > res.peak_rss_bytes {
					res.peak_rss_bytes = cur.rss_bytes
				}
			}
		}

		res.live_reqs = len(live_ns)
		res.live_p50_ms, res.live_p95_ms, res.live_p99_ms, _ = percentiles_ms(live_ns[:])
		res.pause_reqs = len(pause_ns)
		res.pause_p50_ms, res.pause_p95_ms, res.pause_p99_ms, _ = percentiles_ms(pause_ns[:])
	}

	res.measured = true
	return res
}

@(private = "package")
percentiles_ms :: proc(latencies_ns: []i64) -> (p50_ms, p95_ms, p99_ms, mean_ms: f64) {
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
	p95_ms = f64(sorted[min(n - 1, (n * 95) / 100)]) / 1e6
	p99_ms = f64(sorted[min(n - 1, (n * 99) / 100)]) / 1e6
	mean_ms = (f64(total) / f64(n)) / 1e6
	return
}

// Run `konbu --self-test --bench` (design 16, S08-context acceptance #3).
// Measures 300 key events in alternating runs with no model vs an adapter that never returns,
// plus process footprint/RSS without and with the default model, and writes JSON to `out_path`.
run_keys_bench :: proc(
	dict_path: string,
	typing_path: string,
	model_dir: string,
	out_path: string,
	context_range: model.Context_Range = {},
) -> bool {
	ensure_self_test_app()

	sel_ok, bad_sel := imk.verify_controller_selectors()
	if !sel_ok {
		fmt.eprintf("eval:keys FAIL: selector verification failed at %s\n", bad_sel)
		return false
	}

	keys, kok := build_300_key_workload(typing_path)
	if !kok || len(keys) != BENCH_KEYS_PER_RUN {
		fmt.eprintf("eval:keys FAIL: could not build 300-key workload from %s\n", typing_path)
		return false
	}
	defer delete(keys)

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("eval:keys FAIL: failed to open dictionary %s (%v: %s)\n", dict_path, derr, dictfile.error_message(derr))
		return false
	}
	defer dictfile.close(&df)

	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("eval:keys FAIL: engine allocation failed")
		return false
	}
	defer free(eng)

	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("eval:keys FAIL: engine.init failed (%v)\n", eerr)
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	no_model_lats := make([dynamic]i64, 0, BENCH_KEYS_PER_RUN * BENCH_ALTERNATING_PAIRS)
	defer delete(no_model_lats)
	blocked_lats := make([dynamic]i64, 0, BENCH_KEYS_PER_RUN * BENCH_ALTERNATING_PAIRS)
	defer delete(blocked_lats)

	// Warmup alternating pair (unrecorded).
	warm_dict_text, _, _, warm_f0, w0_ok := run_300_keys_pass(eng, keys[:], false, &no_model_lats, false)
	if !w0_ok {
		fmt.eprintln("eval:keys FAIL: warmup no-model pass failed")
		return false
	}
	defer delete(warm_dict_text)

	warm_blk_text, warm_fin, warm_still_blk, warm_f1, w1_ok := run_300_keys_pass(eng, keys[:], true, &blocked_lats, false)
	if !w1_ok {
		fmt.eprintln("eval:keys FAIL: warmup blocked-model pass failed")
		return false
	}
	defer delete(warm_blk_text)

	total_path_ok_fails := warm_f0 + warm_f1
	all_finished_while_blocked := (warm_fin == BENCH_KEYS_PER_RUN && warm_still_blk)
	all_text_matched := (warm_blk_text == warm_dict_text && len(warm_dict_text) > 0)
	min_finished_while_blocked := warm_fin

	// Alternating measured runs (4 × 300 = 1,200 keys per mode, > 1,000 keys before footprint read).
	for pair in 0 ..< BENCH_ALTERNATING_PAIRS {
		_ = pair
		t_no, _, _, f_no, ok_no := run_300_keys_pass(eng, keys[:], false, &no_model_lats, true)
		if !ok_no {
			fmt.eprintln("eval:keys FAIL: no-model pass failed")
			return false
		}
		defer delete(t_no)

		t_blk, fin_blk, still_blk, f_blk, ok_blk := run_300_keys_pass(eng, keys[:], true, &blocked_lats, true)
		if !ok_blk {
			fmt.eprintln("eval:keys FAIL: blocked-model pass failed")
			return false
		}
		defer delete(t_blk)

		total_path_ok_fails += f_no + f_blk
		if fin_blk < min_finished_while_blocked {
			min_finished_while_blocked = fin_blk
		}
		if fin_blk != BENCH_KEYS_PER_RUN || !still_blk {
			all_finished_while_blocked = false
		}
		if t_blk != t_no || t_no != warm_dict_text {
			all_text_matched = false
		}
	}

	// Read process memory without real model loaded (after > 1,000 keys).
	mem_no_model := read_proc_metrics()
	no_model_fp_gate := mem_no_model.ok && mem_no_model.phys_footprint_bytes <= DICT_FOOTPRINT_GATE_BYTES
	no_model_fp_target := mem_no_model.ok && mem_no_model.phys_footprint_bytes <= DICT_FOOTPRINT_TARGET_BYTES

	// Read process memory and whole-request times (typed keys & pause) with real model loaded when `model_dir` is specified.
	// Per design 16 / P4, if `model_dir` is non-empty and loading or measuring fails, the gate fails.
	rm_bench := measure_footprint_with_real_model(eng, keys[:], model_dir, context_range)
	defer {
		delete(rm_bench.model_name)
		delete(rm_bench.backend)
	}
	mem_with_model := rm_bench.metrics
	with_model_measured := rm_bench.measured
	with_model_required := len(model_dir) > 0
	with_model_fp_gate := (!with_model_required) || (with_model_measured && mem_with_model.ok && mem_with_model.phys_footprint_bytes <= MODEL_FOOTPRINT_GATE_BYTES)
	with_model_fp_target := with_model_measured && mem_with_model.ok && mem_with_model.phys_footprint_bytes <= MODEL_FOOTPRINT_TARGET_BYTES

	no_p50, no_p95, no_p99, no_mean := percentiles_ms(no_model_lats[:])
	blk_p50, blk_p95, blk_p99, blk_mean := percentiles_ms(blocked_lats[:])
	p50_limit := max(1.25 * no_p50, no_p50 + 0.5)

	gate_no_p99 := no_p99 <= 16.0
	target_no_p99 := no_p99 <= 8.0
	gate_blk_p99 := blk_p99 <= 16.0
	target_blk_p99 := blk_p99 <= 8.0
	gate_blk_p50 := blk_p50 <= p50_limit
	gate_zero_path_ok := total_path_ok_fails == 0

	all_passed := gate_no_p99 &&
		gate_blk_p99 &&
		gate_blk_p50 &&
		all_finished_while_blocked &&
		all_text_matched &&
		gate_zero_path_ok &&
		no_model_fp_gate &&
		with_model_fp_gate

	// Write JSON output.
	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}

		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)

		fmt.sbprintln(&jb, "{")
		strings.write_string(&jb, "  \"dict_path\": ")
		write_json_escaped_string(&jb, dict_path)
		strings.write_string(&jb, ",\n  \"typing_path\": ")
		write_json_escaped_string(&jb, typing_path)
		strings.write_string(&jb, ",\n  \"model_dir\": ")
		write_json_escaped_string(&jb, model_dir)
		strings.write_string(&jb, ",\n")
		fmt.sbprintln(&jb, "  \"no_model\": {")
		fmt.sbprintf(&jb, "    \"keys_per_run\": %d,\n", BENCH_KEYS_PER_RUN)
		fmt.sbprintf(&jb, "    \"runs\": %d,\n", BENCH_ALTERNATING_PAIRS)
		fmt.sbprintf(&jb, "    \"keys_measured\": %d,\n", len(no_model_lats))
		fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", no_p50)
		fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", no_p95)
		fmt.sbprintf(&jb, "    \"p99_ms\": %.4f,\n", no_p99)
		fmt.sbprintf(&jb, "    \"mean_ms\": %.4f\n", no_mean)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"blocked_model\": {")
		fmt.sbprintf(&jb, "    \"keys_per_run\": %d,\n", BENCH_KEYS_PER_RUN)
		fmt.sbprintf(&jb, "    \"runs\": %d,\n", BENCH_ALTERNATING_PAIRS)
		fmt.sbprintf(&jb, "    \"keys_measured\": %d,\n", len(blocked_lats))
		fmt.sbprintf(&jb, "    \"min_keys_finished_while_blocked\": %d,\n", min_finished_while_blocked)
		fmt.sbprintf(&jb, "    \"all_300_finished_while_blocked\": %v,\n", all_finished_while_blocked)
		fmt.sbprintf(&jb, "    \"final_text_matches_dict\": %v,\n", all_text_matched)
		fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", blk_p50)
		fmt.sbprintf(&jb, "    \"p50_limit_ms\": %.4f,\n", p50_limit)
		fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", blk_p95)
		fmt.sbprintf(&jb, "    \"p99_ms\": %.4f,\n", blk_p99)
		fmt.sbprintf(&jb, "    \"mean_ms\": %.4f\n", blk_mean)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"memory_without_model\": {")
		fmt.sbprintf(&jb, "    \"available\": %v,\n", mem_no_model.ok)
		fmt.sbprintf(&jb, "    \"phys_footprint_bytes\": %d,\n", mem_no_model.phys_footprint_bytes)
		fmt.sbprintf(&jb, "    \"phys_footprint_mb\": %.2f,\n", f64(mem_no_model.phys_footprint_bytes) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintf(&jb, "    \"rss_bytes\": %d,\n", mem_no_model.rss_bytes)
		fmt.sbprintf(&jb, "    \"rss_mb\": %.2f\n", f64(mem_no_model.rss_bytes) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"memory_with_model\": {")
		fmt.sbprintf(&jb, "    \"available\": %v,\n", with_model_measured && mem_with_model.ok)
		fmt.sbprintf(&jb, "    \"phys_footprint_bytes\": %d,\n", mem_with_model.phys_footprint_bytes)
		fmt.sbprintf(&jb, "    \"phys_footprint_mb\": %.2f,\n", f64(mem_with_model.phys_footprint_bytes) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintf(&jb, "    \"peak_phys_footprint_bytes\": %d,\n", rm_bench.peak_phys_bytes)
		fmt.sbprintf(&jb, "    \"peak_phys_footprint_mb\": %.2f,\n", f64(rm_bench.peak_phys_bytes) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintf(&jb, "    \"rss_bytes\": %d,\n", mem_with_model.rss_bytes)
		fmt.sbprintf(&jb, "    \"rss_mb\": %.2f,\n", f64(mem_with_model.rss_bytes) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintf(&jb, "    \"peak_rss_bytes\": %d,\n", rm_bench.peak_rss_bytes)
		fmt.sbprintf(&jb, "    \"peak_rss_mb\": %.2f\n", f64(rm_bench.peak_rss_bytes) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"real_model_requests\": {")
		strings.write_string(&jb, "    \"model\": ")
		write_json_escaped_string(&jb, rm_bench.model_name)
		strings.write_string(&jb, ",\n    \"backend\": ")
		write_json_escaped_string(&jb, rm_bench.backend)
		strings.write_string(&jb, ",\n")
		fmt.sbprintf(&jb, "    \"live_requests\": %d,\n", rm_bench.live_reqs)
		fmt.sbprintf(&jb, "    \"live_p50_ms\": %.3f,\n", rm_bench.live_p50_ms)
		fmt.sbprintf(&jb, "    \"live_p95_ms\": %.3f,\n", rm_bench.live_p95_ms)
		fmt.sbprintf(&jb, "    \"live_p99_ms\": %.3f,\n", rm_bench.live_p99_ms)
		fmt.sbprintf(&jb, "    \"live_p50_target_20ms\": \"%s\",\n", "met" if (rm_bench.live_reqs > 0 && rm_bench.live_p50_ms <= 20.0) else "missed")
		fmt.sbprintf(&jb, "    \"live_p95_target_60ms\": \"%s\",\n", "met" if (rm_bench.live_reqs > 0 && rm_bench.live_p95_ms <= 60.0) else "missed")
		fmt.sbprintf(&jb, "    \"pause_requests\": %d,\n", rm_bench.pause_reqs)
		fmt.sbprintf(&jb, "    \"pause_p50_ms\": %.3f,\n", rm_bench.pause_p50_ms)
		fmt.sbprintf(&jb, "    \"pause_p95_ms\": %.3f,\n", rm_bench.pause_p95_ms)
		fmt.sbprintf(&jb, "    \"pause_p99_ms\": %.3f,\n", rm_bench.pause_p99_ms)
		fmt.sbprintf(&jb, "    \"pause_p50_target_50ms\": \"%s\",\n", "met" if (rm_bench.pause_reqs > 0 && rm_bench.pause_p50_ms <= 50.0) else "missed")
		fmt.sbprintf(&jb, "    \"pause_p95_target_150ms\": \"%s\"\n", "met" if (rm_bench.pause_reqs > 0 && rm_bench.pause_p95_ms <= 150.0) else "missed")
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"app_path_requests\": {")
		fmt.sbprintf(&jb, "    \"live_requests\": %d,\n", rm_bench.app_live_reqs)
		fmt.sbprintf(&jb, "    \"live_p50_ms\": %.3f,\n", rm_bench.app_live_p50_ms)
		fmt.sbprintf(&jb, "    \"live_p95_ms\": %.3f,\n", rm_bench.app_live_p95_ms)
		fmt.sbprintf(&jb, "    \"live_p99_ms\": %.3f,\n", rm_bench.app_live_p99_ms)
		fmt.sbprintf(&jb, "    \"live_p50_target_20ms\": \"%s\",\n", "met" if (rm_bench.app_live_reqs > 0 && rm_bench.app_live_p50_ms <= 20.0) else "missed")
		fmt.sbprintf(&jb, "    \"live_p95_target_60ms\": \"%s\",\n", "met" if (rm_bench.app_live_reqs > 0 && rm_bench.app_live_p95_ms <= 60.0) else "missed")
		fmt.sbprintf(&jb, "    \"pause_requests\": %d,\n", rm_bench.app_pause_reqs)
		fmt.sbprintf(&jb, "    \"pause_p50_ms\": %.3f,\n", rm_bench.app_pause_p50_ms)
		fmt.sbprintf(&jb, "    \"pause_p95_ms\": %.3f,\n", rm_bench.app_pause_p95_ms)
		fmt.sbprintf(&jb, "    \"pause_p99_ms\": %.3f,\n", rm_bench.app_pause_p99_ms)
		fmt.sbprintf(&jb, "    \"pause_p50_target_50ms\": \"%s\",\n", "met" if (rm_bench.app_pause_reqs > 0 && rm_bench.app_pause_p50_ms <= 50.0) else "missed")
		fmt.sbprintf(&jb, "    \"pause_p95_target_150ms\": \"%s\"\n", "met" if (rm_bench.app_pause_reqs > 0 && rm_bench.app_pause_p95_ms <= 150.0) else "missed")
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"load\": {")
		fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", mem_no_model.load_1m)
		fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", mem_no_model.load_5m)
		fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f\n", mem_no_model.load_15m)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintf(&jb, "  \"path_ok_failures\": %d,\n", total_path_ok_fails)
		fmt.sbprintln(&jb, "  \"gates\": {")
		fmt.sbprintf(&jb, "    \"no_model_p99_le_16ms\": %v,\n", gate_no_p99)
		fmt.sbprintf(&jb, "    \"no_model_p99_target_8ms\": \"%s\",\n", "met" if target_no_p99 else "missed")
		fmt.sbprintf(&jb, "    \"blocked_p99_le_16ms\": %v,\n", gate_blk_p99)
		fmt.sbprintf(&jb, "    \"blocked_p99_target_8ms\": \"%s\",\n", "met" if target_blk_p99 else "missed")
		fmt.sbprintf(&jb, "    \"blocked_p50_within_limit\": %v,\n", gate_blk_p50)
		fmt.sbprintf(&jb, "    \"all_300_finished_while_blocked\": %v,\n", all_finished_while_blocked)
		fmt.sbprintf(&jb, "    \"final_text_matches_dict\": %v,\n", all_text_matched)
		fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", gate_zero_path_ok)
		fmt.sbprintf(&jb, "    \"footprint_without_model_le_60mb\": %v,\n", no_model_fp_gate)
		fmt.sbprintf(&jb, "    \"footprint_without_model_target_40mb\": \"%s\",\n", "met" if no_model_fp_target else "missed")
		fmt.sbprintf(&jb, "    \"footprint_with_model_le_160mb\": %v,\n", with_model_fp_gate)
		fmt.sbprintf(&jb, "    \"footprint_with_model_target_110mb\": \"%s\",\n", ("met" if with_model_fp_target else "missed") if (with_model_measured && mem_with_model.ok) else "unavailable")
		fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_passed)
		fmt.sbprintln(&jb, "  }")
		fmt.sbprintln(&jb, "}")

		json_str := strings.to_string(jb)
		if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
			fmt.eprintf("eval:keys FAIL: could not write %s (%v)\n", out_path, werr)
			return false
		}
	}

	fmt.printf(
		"eval:keys %s: no_model(p50=%.4fms p99=%.4fms) blocked(p50=%.4fms<=%.4fms p99=%.4fms finished=%d/300 text_match=%v) path_ok_fail=%d footprint_no_model=%.2fMB(rss=%.2fMB) footprint_with_model=%.2fMB(peak=%.2fMB rss=%.2fMB) real_reqs(%s live=%.2f/%.2fms pause=%.2f/%.2fms) app_reqs(live=%.2f/%.2fms pause=%.2f/%.2fms) load=%.2f/%.2f/%.2f\n",
		"PASS" if all_passed else "FAIL",
		no_p50, no_p99,
		blk_p50, p50_limit, blk_p99,
		min_finished_while_blocked, all_text_matched,
		total_path_ok_fails,
		f64(mem_no_model.phys_footprint_bytes) / f64(DECIMAL_MB_BYTES),
		f64(mem_no_model.rss_bytes) / f64(DECIMAL_MB_BYTES),
		f64(mem_with_model.phys_footprint_bytes) / f64(DECIMAL_MB_BYTES),
		f64(rm_bench.peak_phys_bytes) / f64(DECIMAL_MB_BYTES),
		f64(mem_with_model.rss_bytes) / f64(DECIMAL_MB_BYTES),
		rm_bench.model_name,
		rm_bench.live_p50_ms, rm_bench.live_p95_ms,
		rm_bench.pause_p50_ms, rm_bench.pause_p95_ms,
		rm_bench.app_live_p50_ms, rm_bench.app_live_p95_ms,
		rm_bench.app_pause_p50_ms, rm_bench.app_pause_p95_ms,
		mem_no_model.load_1m, mem_no_model.load_5m, mem_no_model.load_15m,
	)
	return all_passed
}

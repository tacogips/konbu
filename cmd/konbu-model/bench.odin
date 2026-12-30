package konbu_model

// Family-agnostic whole-request benchmark (Design 8.6, M1, M3, M4).
// - Validates actual opened backend against requested backend on every open (M1).
// - Retains the original 27-request workload (`legacy_27`) AND adds the fixed
//   typing-replay workload from `eval/typing.tsv` (`typing_replay`) with real
//   first-round candidates, tries >= 24 deep and >= 91 nodes (M3).
// - Records prompt tokens, evaluated prompt rows, trie nodes and trie depth
//   alongside latency, runs backend variants in alternating order across
//   repetitions, and applies Design 8.6 decision rules to both workloads.

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

import "konbu:model"

DEFAULT_TYPING_WORKLOAD_PATH :: "models/bench_typing_workload.json"
MIN_TYPING_TRIE_DEPTH :: 24
MIN_TYPING_TRIE_NODES :: 91

Bench_Key :: struct {
	burst_idx:  int,
	left:       string,
	right:      string,
	reading:    string,
	candidates: [model.MAX_CANDIDATES]string,
	cand_count: int,
}

Bench_Workload :: struct {
	name:      string,
	keys:      []Bench_Key,
	owns_text: bool,
}

Bench_Stats :: struct {
	n:   int,
	p50: f64,
	p95: f64,
	min: f64,
	max: f64,
}

Int_Stats :: struct {
	n:   int,
	min: int,
	p50: int,
	p95: int,
	max: int,
}

Workload_Shape :: struct {
	requests:         int,
	prompt_tokens:    Int_Stats,
	eval_prompt_rows: Int_Stats,
	trie_nodes:       Int_Stats,
	trie_depth:       Int_Stats,
}

Backend_Report :: struct {
	name:                   string,
	weights_zero_copy:      bool,
	open_cbs:               u64,
	last_req_cbs:           u64,
	cold:                   Bench_Stats,
	warm:                   Bench_Stats,
	idle_2s:                Bench_Stats,
	idle_10s:               Bench_Stats,
	spacing_60ms:           Bench_Stats,
	spacing_120ms:          Bench_Stats,
	spacing_200ms:          Bench_Stats,
	cpu_energy_mj_per_1k:   f64,
	task_gpu_ms_per_1k:     f64,
	metal_cb_gpu_ms_per_1k: f64,
	phys_footprint_mb:      f64,
	resident_size_mb:       f64,
	total_cbs_120ms:        u64,
}

Decision_Result :: struct {
	winner:          string,
	keep_awake_ship: bool,
	reason:          string,
}

Workload_Report :: struct {
	name:          string,
	shape:         Workload_Shape,
	run_order:     [dynamic]string,
	backends:      [4]Backend_Report,
	backend_count: int,
	decision:      Decision_Result,
}

Bench_Workload_Mode :: enum {
	All,
	Legacy,
	Typing,
}

Bench_Config :: struct {
	dir:                  string,
	manifest_path:        string,
	out_json:             string,
	typing_workload_path: string,
	workload_mode:        Bench_Workload_Mode,
	alternating_reps:     int,
	sleep_scale:          f64, // 1.0 in real benchmarks; 0.0 in fast unit tests
	enforce_typing_shape: bool,
	include_plain:        bool, // false by default: only shipped backends (metal, metal+keep_awake, accelerate)
	open_opts:            Open_Backend_Options,
}

@(private = "file")
Backend_Base_Metrics :: struct {
	weights_zero_copy: bool,
	open_cbs:          u64,
	last_req_cbs:      u64,
	cold:              Bench_Stats,
	idle_2s:           Bench_Stats,
	idle_10s:          Bench_Stats,
}

@(private = "file")
Backend_Accum :: struct {
	warm:            [dynamic]f64,
	sp60:            [dynamic]f64,
	sp120:           [dynamic]f64,
	sp200:           [dynamic]f64,
	cpu_energy_nj:   u64,
	task_gpu_ns:     u64,
	metal_gpu_ns:    u64,
	total_cbs_120ms: u64,
	keys_120ms:      int,
	phys_foot_mb:    f64,
	res_size_mb:     f64,
}

@(private = "file")
destroy_backend_accum :: proc(a: ^Backend_Accum) {
	delete(a.warm)
	delete(a.sp60)
	delete(a.sp120)
	delete(a.sp200)
	a^ = {}
}

destroy_bench_workload :: proc(w: ^Bench_Workload, allocator := context.allocator) {
	if w.owns_text {
		for k in w.keys {
			delete(k.left, allocator)
			delete(k.right, allocator)
			delete(k.reading, allocator)
			for ci in 0 ..< k.cand_count {
				delete(k.candidates[ci], allocator)
			}
		}
	}
	delete(w.keys, allocator)
	w^ = {}
}

destroy_workload_report :: proc(r: ^Workload_Report) {
	delete(r.run_order)
	delete(r.decision.reason)
	r^ = {}
}

compute_stats :: proc(samples: []f64) -> Bench_Stats {
	if len(samples) == 0 {
		return Bench_Stats{}
	}
	tmp := make([]f64, len(samples))
	defer delete(tmp)
	copy(tmp, samples)
	slice.sort(tmp)
	n := len(tmp)
	p50_idx := (n - 1) / 2
	p95_idx := min(n - 1, (n * 95) / 100)
	return Bench_Stats{
		n   = n,
		p50 = tmp[p50_idx],
		p95 = tmp[p95_idx],
		min = tmp[0],
		max = tmp[n - 1],
	}
}

compute_int_stats :: proc(samples: []int) -> Int_Stats {
	if len(samples) == 0 {
		return Int_Stats{}
	}
	tmp := make([]int, len(samples))
	defer delete(tmp)
	copy(tmp, samples)
	slice.sort(tmp)
	n := len(tmp)
	p50_idx := (n - 1) / 2
	p95_idx := min(n - 1, (n * 95) / 100)
	return Int_Stats{
		n   = n,
		min = tmp[0],
		p50 = tmp[p50_idx],
		p95 = tmp[p95_idx],
		max = tmp[n - 1],
	}
}

// build_legacy_workload returns the original 27-request benchmark workload across 4 bursts.
build_legacy_workload :: proc(allocator := context.allocator) -> Bench_Workload {
	cands_hashi := [model.MAX_CANDIDATES]string{
		"橋を渡る", "端を渡る", "箸を渡る", "はしを渡る",
		"橋をわたる", "端をわたる", "箸をわたる", "はしをわたる",
		"橋を渡った", "端を渡った", "箸を渡った", "はしを渡った",
		"橋渡る", "端渡る", "箸渡る", "ハシヲワタル",
	}
	cands_kyoto := [model.MAX_CANDIDATES]string{
		"京都で働く", "今日とで働く", "教徒で働く", "きょうとで働く",
		"京都ではたらく", "今日とではたらく", "教徒ではたらく", "きょうとではたらく",
		"京都で働", "今日とで働", "教徒で働", "京都働く",
		"京都で働く。", "今日とで働く。", "京都デ働ク", "キョウトデハタラク",
	}
	cands_hikkoshi := [model.MAX_CANDIDATES]string{
		"引っ越しをする", "引越しをする", "引っ越をする", "引越をする",
		"ひっこしをする", "引っ越しする", "引越しする", "ひっこしする",
		"引っ越しをした", "引越しをした", "引越した", "引っ越した",
		"引っ越しを", "引越しを", "ヒッコシヲスル", "引っ越しを為る",
	}
	cands_teishutsu := [model.MAX_CANDIDATES]string{
		"提出する", "提出をする", "提出した", "提出し",
		"ていしゅつする", "提出スル", "提出為る", "呈出する",
		"低出する", "定出する", "提出す", "提出します",
		"提出して", "提出された", "提出される", "テイシュツスル",
	}

	keys := make([dynamic]Bench_Key, 0, 27, allocator)

	// Burst 0: short prompt (~7-14 tokens), no surrounding context.
	b0_readings := []string{"は", "はし", "はしを", "はしをわ", "はしをわた", "はしをわたる"}
	for r in b0_readings {
		append(&keys, Bench_Key{burst_idx = 0, left = "", right = "", reading = r, candidates = cands_hashi, cand_count = model.MAX_CANDIDATES})
	}

	// Burst 1: medium prompt (~20-30 tokens).
	b1_readings := []string{"きょ", "きょう", "きょうと", "きょうとで", "きょうとでは", "きょうとではた", "きょうとではたら", "きょうとではたらく"}
	for r in b1_readings {
		append(&keys, Bench_Key{
			burst_idx  = 1,
			left       = "川の近くまで歩いて",
			right      = "前に確認した。",
			reading    = r,
			candidates = cands_kyoto,
			cand_count = model.MAX_CANDIDATES,
		})
	}

	// Burst 2: medium-long prompt (~34-44 tokens).
	b2_readings := []string{"ひ", "ひっ", "ひっこ", "ひっこし", "ひっこしを", "ひっこしをす", "ひっこしをする"}
	for r in b2_readings {
		append(&keys, Bench_Key{
			burst_idx  = 2,
			left       = "来月から新しい職場で働くので早めに",
			right      = "つもりだがまだ準備中だ。",
			reading    = r,
			candidates = cands_hikkoshi,
			cand_count = model.MAX_CANDIDATES,
		})
	}

	// Burst 3: long prompt (~46-58 tokens).
	b3_readings := []string{"て", "てい", "ていしゅ", "ていしゅつ", "ていしゅつす", "ていしゅつする"}
	for r in b3_readings {
		append(&keys, Bench_Key{
			burst_idx  = 3,
			left       = "昨日の会議で決まった仕様書を全員に共有して今日までに必ず",
			right      = "予定なので確認をお願いします。",
			reading    = r,
			candidates = cands_teishutsu,
			cand_count = model.MAX_CANDIDATES,
		})
	}

	return Bench_Workload{
		name      = "legacy_27",
		keys      = keys[:],
		owns_text = false,
	}
}

// load_typing_workload loads the fixed typing-replay workload JSON generated from `eval/typing.tsv`.
load_typing_workload :: proc(path: string, allocator := context.allocator) -> (w: Bench_Workload, ok: bool) {
	data, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return {}, false
	}
	defer delete(data, allocator)

	val, jerr := json.parse(data, .JSON, true, allocator)
	if jerr != .None {
		return {}, false
	}
	defer json.destroy_value(val, allocator)

	root, is_root := val.(json.Object)
	if !is_root {
		return {}, false
	}
	reqs_v, has_reqs := root["requests"]
	reqs_arr, is_arr := reqs_v.(json.Array)
	if !has_reqs || !is_arr || len(reqs_arr) == 0 {
		return {}, false
	}

	keys := make([dynamic]Bench_Key, 0, len(reqs_arr), allocator)
	published := false
	defer if !published {
		tmp := Bench_Workload{keys = keys[:], owns_text = true}
		destroy_bench_workload(&tmp, allocator)
	}

	for item in reqs_arr {
		obj, is_obj := item.(json.Object)
		if !is_obj {
			return {}, false
		}
		burst_i, ok_b := obj["burst_idx"].(json.Integer)
		left_s, ok_l := obj["left"].(json.String)
		right_s, ok_r := obj["right"].(json.String)
		read_s, ok_rd := obj["reading"].(json.String)
		cands_v, has_c := obj["candidates"]
		cands_arr, is_carr := cands_v.(json.Array)
		if !ok_b || !ok_l || !ok_r || !ok_rd || !has_c || !is_carr {
			return {}, false
		}
		if len(cands_arr) == 0 || len(cands_arr) > model.MAX_CANDIDATES {
			return {}, false
		}

		bk := Bench_Key{
			burst_idx  = int(burst_i),
			left       = strings.clone(string(left_s), allocator),
			right      = strings.clone(string(right_s), allocator),
			reading    = strings.clone(string(read_s), allocator),
			cand_count = len(cands_arr),
		}
		cand_ok := true
		for citem, ci in cands_arr {
			cs, is_cs := citem.(json.String)
			if !is_cs {
				cand_ok = false
				break
			}
			bk.candidates[ci] = strings.clone(string(cs), allocator)
		}
		if !cand_ok {
			delete(bk.left, allocator)
			delete(bk.right, allocator)
			delete(bk.reading, allocator)
			for ci in 0 ..< bk.cand_count {
				if len(bk.candidates[ci]) > 0 {
					delete(bk.candidates[ci], allocator)
				}
			}
			return {}, false
		}
		append(&keys, bk)
	}

	published = true
	return Bench_Workload{
		name      = "typing_replay",
		keys      = keys[:],
		owns_text = true,
	}, true
}

// measure_workload_shape computes prompt tokens, evaluated prompt rows (via sequential
// prefix reuse), trie nodes, and trie depth for every key in `workload`.
measure_workload_shape :: proc(
	binding: ^Adapter_Binding,
	model_dir: string,
	workload: []Bench_Key,
) -> (
	shape: Workload_Shape,
	err_msg: string,
	ok: bool,
) {
	if binding == nil || binding.open_tokenizer == nil || binding.encode_request_shape == nil {
		return {}, strings.clone("adapter binding lacks tokenizer or shape encoder"), false
	}
	ts, terr, tok := binding.open_tokenizer(model_dir, context.allocator)
	if !tok {
		return {}, terr, false
	}
	delete(terr)
	defer if ts.close != nil {
		ts.close(&ts)
	}

	n := len(workload)
	pts := make([dynamic]int, 0, n)
	eval_rows := make([dynamic]int, 0, n)
	nodes := make([dynamic]int, 0, n)
	depths := make([dynamic]int, 0, n)
	defer {
		delete(pts)
		delete(eval_rows)
		delete(nodes)
		delete(depths)
	}

	prev_prompt: [512]u32
	prev_len := 0
	cur_prompt: [512]u32

	for &k, idx in workload {
		req := model.Request{
			left       = k.left,
			right      = k.right,
			reading    = k.reading,
			candidates = k.candidates[:k.cand_count],
		}
		rs, rok := binding.encode_request_shape(&ts, req, cur_prompt[:])
		if !rok || rs.prompt_tokens <= 0 || rs.prompt_tokens > len(cur_prompt) {
			return {}, fmt.aprintf("cannot encode workload key %d", idx), false
		}
		lcp := 0
		lim := min(prev_len, rs.prompt_tokens)
		for lcp < lim && prev_prompt[lcp] == cur_prompt[lcp] {
			lcp += 1
		}
		ev := rs.prompt_tokens - lcp
		if ev < 1 {
			ev = 1
		}
		copy(prev_prompt[:rs.prompt_tokens], cur_prompt[:rs.prompt_tokens])
		prev_len = rs.prompt_tokens

		append(&pts, rs.prompt_tokens)
		append(&eval_rows, ev)
		append(&nodes, rs.trie_nodes)
		append(&depths, rs.trie_depth)
	}

	return Workload_Shape{
		requests         = n,
		prompt_tokens    = compute_int_stats(pts[:]),
		eval_prompt_rows = compute_int_stats(eval_rows[:]),
		trie_nodes       = compute_int_stats(nodes[:]),
		trie_depth       = compute_int_stats(depths[:]),
	}, "", true
}

// build_alternating_order generates the alternating backend order across repetitions:
// even reps run forward, odd reps run in reverse to cancel shared-machine load drift.
build_alternating_order :: proc(
	backends: []Backend_Kind,
	reps: int,
	allocator := context.allocator,
) -> []Backend_Kind {
	n_reps := max(1, reps)
	out := make([dynamic]Backend_Kind, 0, len(backends) * n_reps, allocator)
	for rep in 0 ..< n_reps {
		if rep % 2 == 0 {
			for b in backends {
				append(&out, b)
			}
		} else {
			for i := len(backends) - 1; i >= 0; i -= 1 {
				append(&out, backends[i])
			}
		}
	}
	return out[:]
}

@(private = "file")
sleep_scaled :: proc(d: time.Duration, scale: f64) {
	if scale <= 0.0 || d <= 0 {
		return
	}
	ns := i64(f64(d) * scale)
	if ns > 0 {
		time.sleep(time.Duration(ns))
	}
}

@(private = "file")
sleep_until_spacing :: proc(start: time.Tick, spacing_ms: int, scale: f64) {
	if scale <= 0.0 {
		return
	}
	elapsed := time.tick_since(start)
	target := time.Duration(i64(f64(time.Duration(spacing_ms) * time.Millisecond) * scale))
	if elapsed < target {
		time.sleep(target - elapsed)
	}
}

@(private = "file")
run_one_score :: proc(ad: model.Adapter, h: model.Handle, k: ^Bench_Key) -> (ms: f64, ok: bool) {
	cancel: u32 = 0
	out: [model.MAX_CANDIDATES]model.Score
	req := model.Request{
		left       = k.left,
		right      = k.right,
		reading    = k.reading,
		candidates = k.candidates[:k.cand_count],
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(180 * time.Second)},
	}
	t0 := time.tick_now()
	st := ad.score(h, req, &cancel, out[:k.cand_count])
	dt := time.tick_since(t0)
	if st != .Done {
		return 0, false
	}
	return time.duration_milliseconds(dt), true
}

@(private = "file")
collect_burst_ends :: proc(workload: []Bench_Key, allocator := context.allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 4, allocator)
	if len(workload) == 0 {
		return out
	}
	burst_start := 0
	for i := 1; i <= len(workload); i += 1 {
		if i == len(workload) || workload[i].burst_idx != workload[burst_start].burst_idx {
			append(&out, i - 1)
			burst_start = i
		}
	}
	return out
}

@(private = "file")
collect_first_and_last :: proc(workload: []Bench_Key, allocator := context.allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 2, allocator)
	if len(workload) == 0 {
		return out
	}
	append(&out, 0)
	if len(workload) > 1 {
		append(&out, len(workload) - 1)
	}
	return out
}

@(private = "file")
collect_sampled_indices :: proc(workload: []Bench_Key, max_per_burst: int, allocator := context.allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(workload), allocator)
	if max_per_burst <= 0 {
		for i in 0 ..< len(workload) {
			append(&out, i)
		}
		return out
	}
	cur_burst := -999999
	taken_in_burst := 0
	for k, i in workload {
		if k.burst_idx != cur_burst {
			cur_burst = k.burst_idx
			taken_in_burst = 0
		}
		if taken_in_burst < max_per_burst {
			append(&out, i)
			taken_in_burst += 1
		}
	}
	return out
}

@(private = "file")
measure_backend_base :: proc(
	binding: ^Adapter_Binding,
	kind: Backend_Kind,
	model_dir: string,
	workload: []Bench_Key,
	cfg: Bench_Config,
) -> (
	base: Backend_Base_Metrics,
	err_msg: string,
	ok: bool,
) {
	is_metal := kind == .Metal || kind == .Metal_Keep_Awake
	is_slow_plain := binding.slow_plain_cpu && kind == .Plain

	// 1. Cold latency: first scored request immediately after open() on fresh handles.
	cold_n := 1 if is_slow_plain else 3
	cold_samples := make([dynamic]f64, 0, cold_n)
	defer delete(cold_samples)
	for c_i in 0 ..< cold_n {
		ad, h, oerr, ook := open_checked_backend(binding, kind, model_dir, cfg.open_opts)
		if !ook {
			return {}, oerr, false
		}
		delete(oerr)
		if c_i == 0 && is_metal {
			base.weights_zero_copy = binding_zero_copy(binding, h)
			base.open_cbs = binding_command_buffers(binding, h)
		}
		ms, sok := run_one_score(ad, h, &workload[(c_i * 6) % len(workload)])
		if c_i == 0 && is_metal {
			base.last_req_cbs = binding_last_command_buffers(binding, h)
		}
		ad.close(h)
		if !sok {
			return {}, fmt.aprintf("bench %s cold score failed", backend_kind_label(kind)), false
		}
		append(&cold_samples, ms)
	}
	base.cold = compute_stats(cold_samples[:])

	// Open one handle for idle wake-up checks (2 s and 10 s idle).
	ad, h, oerr, ook := open_checked_backend(binding, kind, model_dir, cfg.open_opts)
	if !ook {
		return {}, oerr, false
	}
	delete(oerr)
	defer ad.close(h)

	// 2. After 2 s idle.
	idle2_n := 1 if is_slow_plain else 2
	idle2_samples := make([dynamic]f64, 0, idle2_n)
	defer delete(idle2_samples)
	for s in 0 ..< idle2_n {
		if _, sok := run_one_score(ad, h, &workload[(s * 7) % len(workload)]); !sok {
			return {}, fmt.aprintf("bench %s idle_2s prime failed", backend_kind_label(kind)), false
		}
		sleep_scaled(2 * time.Second, cfg.sleep_scale)
		ms, sok := run_one_score(ad, h, &workload[(s * 7 + 1) % len(workload)])
		if !sok {
			return {}, fmt.aprintf("bench %s idle_2s score failed", backend_kind_label(kind)), false
		}
		append(&idle2_samples, ms)
	}
	base.idle_2s = compute_stats(idle2_samples[:])

	// 3. After 10 s idle.
	idle10_samples := make([dynamic]f64, 0, 1)
	defer delete(idle10_samples)
	if _, sok := run_one_score(ad, h, &workload[0]); !sok {
		return {}, fmt.aprintf("bench %s idle_10s prime failed", backend_kind_label(kind)), false
	}
	sleep_scaled(10 * time.Second, cfg.sleep_scale)
	ms10, sok10 := run_one_score(ad, h, &workload[min(1, len(workload) - 1)])
	if !sok10 {
		return {}, fmt.aprintf("bench %s idle_10s score failed", backend_kind_label(kind)), false
	}
	append(&idle10_samples, ms10)
	base.idle_10s = compute_stats(idle10_samples[:])

	return base, "", true
}

@(private = "file")
run_workload_backend_rep :: proc(
	binding: ^Adapter_Binding,
	kind: Backend_Kind,
	model_dir: string,
	workload: []Bench_Key,
	rep_idx: int,
	total_reps: int,
	cfg: Bench_Config,
	acc: ^Backend_Accum,
) -> (
	err_msg: string,
	ok: bool,
) {
	is_metal := kind == .Metal || kind == .Metal_Keep_Awake
	is_slow_plain := binding.slow_plain_cpu && kind == .Plain

	ad, h, oerr, ook := open_checked_backend(binding, kind, model_dir, cfg.open_opts)
	if !ook {
		return oerr, false
	}
	delete(oerr)
	defer ad.close(h)

	// Warmup before timing.
	n_warmup := 1 if is_slow_plain else min(2, len(workload))
	for i in 0 ..< n_warmup {
		if _, sok := run_one_score(ad, h, &workload[i]); !sok {
			return fmt.aprintf("bench %s warmup failed", backend_kind_label(kind)), false
		}
	}

	// Warm pass (all keys for decision backends; first + last burst key for slow plain reference).
	warm_indices := collect_first_and_last(workload) if is_slow_plain else collect_sampled_indices(workload, 0)
	defer delete(warm_indices)
	for idx in warm_indices {
		ms, sok := run_one_score(ad, h, &workload[idx])
		if !sok {
			return fmt.aprintf("bench %s warm failed", backend_kind_label(kind)), false
		}
		append(&acc.warm, ms)
	}

	// 60 ms spacing pass (once per workload on rep 0).
	if rep_idx == 0 {
		sp60_indices := collect_first_and_last(workload) if is_slow_plain else collect_sampled_indices(workload, 0)
		defer delete(sp60_indices)
		prev_burst := -1
		for idx in sp60_indices {
			if prev_burst >= 0 && workload[idx].burst_idx != prev_burst {
				sleep_scaled(500 * time.Millisecond, cfg.sleep_scale)
			}
			prev_burst = workload[idx].burst_idx
			t0 := time.tick_now()
			ms, sok := run_one_score(ad, h, &workload[idx])
			if !sok {
				return fmt.aprintf("bench %s 60ms failed", backend_kind_label(kind)), false
			}
			append(&acc.sp60, ms)
			sleep_until_spacing(t0, 60, cfg.sleep_scale)
		}
	}

	// 120 ms spacing pass WITH 2 s idle starts included (THE Design 8.6 decision run).
	// Decision backends run the FULL workload; slow plain reference samples the deepest burst-end
	// key of every burst across all 4 bursts to keep runtime bounded while capturing worst-case depth.
	sleep_scaled(2 * time.Second, cfg.sleep_scale)
	rs0 := sample_resources()
	gpu_ns0 := binding_gpu_ns(binding, h) if is_metal else u64(0)
	cbs0 := binding_command_buffers(binding, h) if is_metal else u64(0)

	sp120_indices := collect_burst_ends(workload) if is_slow_plain else collect_sampled_indices(workload, 0)
	defer delete(sp120_indices)
	prev_burst := -1
	for i in sp120_indices {
		if prev_burst >= 0 && workload[i].burst_idx != prev_burst {
			sleep_scaled(2 * time.Second, cfg.sleep_scale)
		}
		prev_burst = workload[i].burst_idx
		t0 := time.tick_now()
		ms, sok := run_one_score(ad, h, &workload[i])
		if !sok {
			return fmt.aprintf("bench %s 120ms failed", backend_kind_label(kind)), false
		}
		append(&acc.sp120, ms)
		acc.keys_120ms += 1
		sleep_until_spacing(t0, 120, cfg.sleep_scale)
	}
	if kind == .Metal_Keep_Awake {
		sleep_scaled(350 * time.Millisecond, cfg.sleep_scale)
	}

	rs1 := sample_resources()
	gpu_ns1 := binding_gpu_ns(binding, h) if is_metal else u64(0)
	cbs1 := binding_command_buffers(binding, h) if is_metal else u64(0)

	acc.total_cbs_120ms += cbs1 - cbs0
	if rs0.rusage_ok && rs1.rusage_ok && rs1.cpu_energy_nj >= rs0.cpu_energy_nj {
		acc.cpu_energy_nj += rs1.cpu_energy_nj - rs0.cpu_energy_nj
	}
	if rs0.task_power_ok && rs1.task_power_ok && rs1.task_gpu_util_ns >= rs0.task_gpu_util_ns {
		acc.task_gpu_ns += rs1.task_gpu_util_ns - rs0.task_gpu_util_ns
	}
	if is_metal && gpu_ns1 >= gpu_ns0 {
		acc.metal_gpu_ns += gpu_ns1 - gpu_ns0
	}
	if rs1.rusage_ok {
		acc.phys_foot_mb = max(acc.phys_foot_mb, f64(rs1.phys_footprint_bytes) / 1e6)
		acc.res_size_mb = max(acc.res_size_mb, f64(rs1.resident_size_bytes) / 1e6)
	}

	// 200 ms spacing pass (once per workload: last rep for decision backends, or rep 0 if 1 rep).
	if rep_idx == total_reps - 1 {
		sp200_limit := min(14, len(workload))
		sp200_slice := workload[:sp200_limit]
		sp200_indices := collect_sampled_indices(sp200_slice, 1 if is_slow_plain else 0)
		defer delete(sp200_indices)
		pb := -1
		for idx in sp200_indices {
			if pb >= 0 && sp200_slice[idx].burst_idx != pb {
				sleep_scaled(500 * time.Millisecond, cfg.sleep_scale)
			}
			pb = sp200_slice[idx].burst_idx
			t0 := time.tick_now()
			ms, sok := run_one_score(ad, h, &sp200_slice[idx])
			if !sok {
				return fmt.aprintf("bench %s 200ms failed", backend_kind_label(kind)), false
			}
			append(&acc.sp200, ms)
			sleep_until_spacing(t0, 200, cfg.sleep_scale)
		}
	}

	return "", true
}

// decide_design_8_6 applies the Design 8.6 decision rule:
// - Keep-awake ships only if it lowers 120 ms p95 by >= 20%.
// - Metal vs Accelerate: lower 120 ms p95 wins when difference >= 10%;
//   within 10%, lower energy wins.
decide_design_8_6 :: proc(
	metal_rep, ka_rep, acc_rep: Backend_Report,
	allocator := context.allocator,
) -> Decision_Result {
	ka_improves := ka_rep.spacing_120ms.p95 <= metal_rep.spacing_120ms.p95 * 0.80
	best_metal := ka_rep if ka_improves else metal_rep
	p95_metal := best_metal.spacing_120ms.p95
	p95_acc := acc_rep.spacing_120ms.p95
	diff_frac := math.abs(p95_metal - p95_acc) / max(1e-9, min(p95_metal, p95_acc))

	winner := "accelerate"
	reason := ""
	if diff_frac >= 0.10 {
		if p95_metal < p95_acc {
			winner = best_metal.name
			reason = fmt.aprintf(
				"120ms p95 %.3f ms < accelerate %.3f ms (diff %.1f%% >= 10%%)",
				p95_metal, p95_acc, diff_frac * 100.0,
				allocator = allocator,
			)
		} else {
			winner = "accelerate"
			reason = fmt.aprintf(
				"120ms p95 %.3f ms < %s %.3f ms (diff %.1f%% >= 10%%)",
				p95_acc, best_metal.name, p95_metal, diff_frac * 100.0,
				allocator = allocator,
			)
		}
	} else {
		if best_metal.cpu_energy_mj_per_1k < acc_rep.cpu_energy_mj_per_1k {
			winner = best_metal.name
		} else {
			winner = "accelerate"
		}
		reason = fmt.aprintf(
			"120ms p95 within 10%% (metal=%.3f ms vs acc=%.3f ms, diff=%.1f%%); decided by energy (metal=%.1f mJ/1k + GPU %.1f ms/1k vs acc=%.1f mJ/1k)",
			p95_metal, p95_acc, diff_frac * 100.0,
			best_metal.cpu_energy_mj_per_1k, best_metal.metal_cb_gpu_ms_per_1k, acc_rep.cpu_energy_mj_per_1k,
			allocator = allocator,
		)
	}
	return Decision_Result{
		winner          = winner,
		keep_awake_ship = ka_improves,
		reason          = reason,
	}
}

@(private = "file")
bench_workload_alternating :: proc(
	binding: ^Adapter_Binding,
	model_dir: string,
	w: Bench_Workload,
	base_metrics: [4]Backend_Base_Metrics,
	cfg: Bench_Config,
) -> (
	rep: Workload_Report,
	err_msg: string,
	ok: bool,
) {
	shape, serr, sok := measure_workload_shape(binding, model_dir, w.keys)
	if !sok {
		return {}, serr, false
	}
	delete(serr)

	if w.name == "typing_replay" && cfg.enforce_typing_shape {
		if shape.trie_depth.max < MIN_TYPING_TRIE_DEPTH || shape.trie_nodes.max < MIN_TYPING_TRIE_NODES {
			return {}, fmt.aprintf(
				"typing_replay workload too shallow: max_depth=%d (< %d) or max_nodes=%d (< %d)",
				shape.trie_depth.max, MIN_TYPING_TRIE_DEPTH, shape.trie_nodes.max, MIN_TYPING_TRIE_NODES,
			), false
		}
	}

	rep.name = w.name
	rep.shape = shape
	rep.run_order = make([dynamic]string, 0, 10)

	accums: [4]Backend_Accum
	defer for i in 0 ..< 4 {
		destroy_backend_accum(&accums[i])
	}

	reps := max(1, cfg.alternating_reps)
	decision_kinds := [3]Backend_Kind{.Metal, .Metal_Keep_Awake, .Accelerate}
	schedule := build_alternating_order(decision_kinds[:], reps)
	defer delete(schedule)

	rep_seen: [4]int
	for kind in schedule {
		idx := int(kind)
		r_i := rep_seen[idx]
		rep_seen[idx] += 1
		append(&rep.run_order, backend_kind_label(kind))
		fmt.printf("  [%s] rep %d/%d: %s...\n", w.name, r_i + 1, reps, backend_kind_label(kind))
		rerr, rok := run_workload_backend_rep(binding, kind, model_dir, w.keys, r_i, reps, cfg, &accums[idx])
		if !rok {
			destroy_workload_report(&rep)
			return {}, rerr, false
		}
		delete(rerr)
	}

	// Plain CPU reference pass is opt-in (--include-plain); not a Design 8.6 decision candidate.
	if cfg.include_plain {
		idx := int(Backend_Kind.Plain)
		append(&rep.run_order, backend_kind_label(.Plain))
		fmt.printf("  [%s] reference rep 1/1: plain...\n", w.name)
		rerr, rok := run_workload_backend_rep(binding, .Plain, model_dir, w.keys, 0, 1, cfg, &accums[idx])
		if !rok {
			destroy_workload_report(&rep)
			return {}, rerr, false
		}
		delete(rerr)
	}

	all_kinds := [4]Backend_Kind{.Metal, .Metal_Keep_Awake, .Accelerate, .Plain}
	rep.backend_count = 4 if cfg.include_plain else 3
	for kind, idx in all_kinds[:rep.backend_count] {
		a := &accums[idx]
		bm := base_metrics[idx]
		scale_1k := 1000.0 / f64(max(1, a.keys_120ms))
		rep.backends[idx] = Backend_Report{
			name                   = backend_kind_label(kind),
			weights_zero_copy      = bm.weights_zero_copy,
			open_cbs               = bm.open_cbs,
			last_req_cbs           = bm.last_req_cbs,
			cold                   = bm.cold,
			warm                   = compute_stats(a.warm[:]),
			idle_2s                = bm.idle_2s,
			idle_10s               = bm.idle_10s,
			spacing_60ms           = compute_stats(a.sp60[:]),
			spacing_120ms          = compute_stats(a.sp120[:]),
			spacing_200ms          = compute_stats(a.sp200[:]),
			cpu_energy_mj_per_1k   = (f64(a.cpu_energy_nj) / 1e6) * scale_1k,
			task_gpu_ms_per_1k     = (f64(a.task_gpu_ns) / 1e6) * scale_1k,
			metal_cb_gpu_ms_per_1k = (f64(a.metal_gpu_ns) / 1e6) * scale_1k,
			phys_footprint_mb      = a.phys_foot_mb,
			resident_size_mb       = a.res_size_mb,
			total_cbs_120ms        = a.total_cbs_120ms,
		}
	}

	rep.decision = decide_design_8_6(rep.backends[0], rep.backends[1], rep.backends[2])
	return rep, "", true
}

@(private = "file")
print_report_row :: proc(r: Backend_Report) {
	fmt.printf(
		"%-17s | cold=%5.2f | warm=%5.2f/%5.2f | idle2s=%5.2f | idle10s=%5.2f | 60ms=%5.2f/%5.2f | 120ms=%5.2f/%5.2f | 200ms=%5.2f/%5.2f | cpuE=%6.1f mJ/1k | taskGPU=%6.1f ms/1k (cbGPU=%6.1f ms/1k) | foot=%5.1f MB\n",
		r.name,
		r.cold.p50,
		r.warm.p50, r.warm.p95,
		r.idle_2s.p50,
		r.idle_10s.p50,
		r.spacing_60ms.p50, r.spacing_60ms.p95,
		r.spacing_120ms.p50, r.spacing_120ms.p95,
		r.spacing_200ms.p50, r.spacing_200ms.p95,
		r.cpu_energy_mj_per_1k,
		r.task_gpu_ms_per_1k,
		r.metal_cb_gpu_ms_per_1k,
		r.phys_footprint_mb,
	)
}

@(private = "file")
write_stats_json :: proc(b: ^strings.Builder, s: Bench_Stats) {
	fmt.sbprintf(b, `{{"n":%d,"p50_ms":%.4f,"p95_ms":%.4f,"min_ms":%.4f,"max_ms":%.4f}}`, s.n, s.p50, s.p95, s.min, s.max)
}

@(private = "file")
write_int_stats_json :: proc(b: ^strings.Builder, s: Int_Stats) {
	fmt.sbprintf(b, `{{"n":%d,"min":%d,"p50":%d,"p95":%d,"max":%d}}`, s.n, s.min, s.p50, s.p95, s.max)
}

@(private = "file")
write_backends_json :: proc(b: ^strings.Builder, backends: []Backend_Report) {
	strings.write_byte(b, '[')
	for r, idx in backends {
		if idx > 0 { strings.write_byte(b, ',') }
		fmt.sbprintf(
			b,
			`{{"name":"%s","weights_zero_copy":%v,"open_cbs":%d,"last_req_cbs":%d,"total_cbs_120ms":%d,`,
			r.name, r.weights_zero_copy, r.open_cbs, r.last_req_cbs, r.total_cbs_120ms,
		)
		strings.write_string(b, `"cold":`); write_stats_json(b, r.cold)
		strings.write_string(b, `,"warm":`); write_stats_json(b, r.warm)
		strings.write_string(b, `,"idle_2s":`); write_stats_json(b, r.idle_2s)
		strings.write_string(b, `,"idle_10s":`); write_stats_json(b, r.idle_10s)
		strings.write_string(b, `,"spacing_60ms":`); write_stats_json(b, r.spacing_60ms)
		strings.write_string(b, `,"spacing_120ms":`); write_stats_json(b, r.spacing_120ms)
		strings.write_string(b, `,"spacing_200ms":`); write_stats_json(b, r.spacing_200ms)
		fmt.sbprintf(
			b,
			`,"cpu_energy_mj_per_1k":%.3f,"task_gpu_ms_per_1k":%.3f,"metal_cb_gpu_ms_per_1k":%.3f,"phys_footprint_mb":%.3f,"resident_size_mb":%.3f}}`,
			r.cpu_energy_mj_per_1k, r.task_gpu_ms_per_1k, r.metal_cb_gpu_ms_per_1k, r.phys_footprint_mb, r.resident_size_mb,
		)
	}
	strings.write_byte(b, ']')
}

@(private = "file")
write_workload_report_json :: proc(b: ^strings.Builder, wr: ^Workload_Report) {
	fmt.sbprintf(b, `{{"name":"%s","requests":%d,`, wr.name, wr.shape.requests)
	strings.write_string(b, `"prompt_tokens":`); write_int_stats_json(b, wr.shape.prompt_tokens)
	strings.write_string(b, `,"eval_prompt_rows":`); write_int_stats_json(b, wr.shape.eval_prompt_rows)
	strings.write_string(b, `,"trie_nodes":`); write_int_stats_json(b, wr.shape.trie_nodes)
	strings.write_string(b, `,"trie_depth":`); write_int_stats_json(b, wr.shape.trie_depth)
	strings.write_string(b, `,"alternating_order":[`)
	for nm, i in wr.run_order {
		if i > 0 { strings.write_byte(b, ',') }
		fmt.sbprintf(b, `"%s"`, nm)
	}
	fmt.sbprintf(b, `],"winner":"%s","keep_awake_ship":%v,"backends":`, wr.decision.winner, wr.decision.keep_awake_ship)
	write_backends_json(b, wr.backends[:wr.backend_count])
	strings.write_byte(b, '}')
}

run_bench_with_bindings :: proc(
	bindings: []Adapter_Binding,
	model_name: string,
	cfg: Bench_Config,
) -> int {
	model_dir, _ := filepath.join({cfg.dir, model_name}, context.allocator)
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

	workloads := make([dynamic]Bench_Workload, 0, 2)
	defer {
		for &w in workloads {
			destroy_bench_workload(&w)
		}
		delete(workloads)
	}

	if cfg.workload_mode == .All || cfg.workload_mode == .Legacy {
		append(&workloads, build_legacy_workload())
	}
	if cfg.workload_mode == .All || cfg.workload_mode == .Typing {
		tw_path := cfg.typing_workload_path if len(cfg.typing_workload_path) > 0 else DEFAULT_TYPING_WORKLOAD_PATH
		tw, tw_ok := load_typing_workload(tw_path)
		if !tw_ok {
			fmt.eprintf("failed loading typing workload from %s\n", tw_path)
			return 1
		}
		append(&workloads, tw)
	}

	la_start := read_load_avg()
	fmt.printf("=== Whole-request typing benchmark: %s (adapter=%s) ===\n", model_name, binding.adapter)
	fmt.printf("Load average at start: %.2f %.2f %.2f\n", la_start[0], la_start[1], la_start[2])
	fmt.println("Note: GPU energy per process is not available without administrator rights; GPU time (TASK_POWER_INFO_V2.task_gpu_utilisation and Metal command-buffer GPU time) stands for it.")

	// Measure per-backend startup (cold) and idle wake-up (2 s, 10 s) once using the primary workload.
	// Only shipped backends (metal, metal+keep_awake, accelerate) run by default; plain CPU requires --include-plain.
	base_wl := workloads[len(workloads) - 1].keys
	all_kinds := [4]Backend_Kind{.Metal, .Metal_Keep_Awake, .Accelerate, .Plain}
	base_count := 4 if cfg.include_plain else 3
	base_metrics: [4]Backend_Base_Metrics
	for kind, idx in all_kinds[:base_count] {
		fmt.printf("Measuring cold/idle baseline for %s...\n", backend_kind_label(kind))
		bm, berr, bok := measure_backend_base(binding, kind, model_dir, base_wl, cfg)
		if !bok {
			fmt.eprintf("Benchmark failed on backend %s: %s\n", backend_kind_label(kind), berr)
			delete(berr)
			return 1
		}
		delete(berr)
		base_metrics[idx] = bm
	}

	w_reports := make([dynamic]Workload_Report, 0, len(workloads))
	defer {
		for &wr in w_reports {
			destroy_workload_report(&wr)
		}
		delete(w_reports)
	}

	for w in workloads {
		fmt.printf("\n--- Workload: %s (%d keys) ---\n", w.name, len(w.keys))
		wr, werr, wok := bench_workload_alternating(binding, model_dir, w, base_metrics, cfg)
		if !wok {
			fmt.eprintf("Benchmark workload %s failed: %s\n", w.name, werr)
			delete(werr)
			return 1
		}
		delete(werr)
		append(&w_reports, wr)
	}

	la_end := read_load_avg()
	for &wr in w_reports {
		fmt.printf(
			"\n[%s] shape: requests=%d | prompt_tokens=%d/%d/%d/%d | eval_prompt_rows=%d/%d/%d/%d | trie_nodes=%d/%d/%d/%d | trie_depth=%d/%d/%d/%d (min/p50/p95/max)\n",
			wr.name, wr.shape.requests,
			wr.shape.prompt_tokens.min, wr.shape.prompt_tokens.p50, wr.shape.prompt_tokens.p95, wr.shape.prompt_tokens.max,
			wr.shape.eval_prompt_rows.min, wr.shape.eval_prompt_rows.p50, wr.shape.eval_prompt_rows.p95, wr.shape.eval_prompt_rows.max,
			wr.shape.trie_nodes.min, wr.shape.trie_nodes.p50, wr.shape.trie_nodes.p95, wr.shape.trie_nodes.max,
			wr.shape.trie_depth.min, wr.shape.trie_depth.p50, wr.shape.trie_depth.p95, wr.shape.trie_depth.max,
		)
		ob := strings.builder_make(0, 128)
		for nm, oi in wr.run_order {
			if oi > 0 { strings.write_string(&ob, " -> ") }
			strings.write_string(&ob, nm)
		}
		fmt.printf("  alternating order: %s\n", strings.to_string(ob))
		strings.builder_destroy(&ob)
		for r in wr.backends[:wr.backend_count] {
			print_report_row(r)
		}
		fmt.printf(
			"  Metal zero-copy mmap: %v | CBs on open: %d | CBs per request: %d | CBs in 120ms run: metal=%d, metal+ka=%d\n",
			wr.backends[0].weights_zero_copy, wr.backends[0].open_cbs, wr.backends[0].last_req_cbs,
			wr.backends[0].total_cbs_120ms, wr.backends[1].total_cbs_120ms,
		)
		fmt.printf(
			"  Design 8.6 decision (%s): winner=%s | keep_awake_ship=%v | %s\n",
			wr.name, wr.decision.winner, wr.decision.keep_awake_ship, wr.decision.reason,
		)
	}
	fmt.printf("Load average at end: %.2f %.2f %.2f\n", la_end[0], la_end[1], la_end[2])

	out_json := cfg.out_json
	out_json_owned := ""
	if len(out_json) == 0 {
		out_json_owned = fmt.aprintf(".raven/bench/%s.json", model_name)
		out_json = out_json_owned
	}
	defer delete(out_json_owned)

	out_dir := filepath.dir(out_json)
	if len(out_dir) > 0 && out_dir != "." {
		_ = mkdir_p(out_dir)
	}

	// Primary report (typing_replay when present, else legacy_27) is promoted to top-level
	// for backwards compatibility while `workloads` holds every measured workload in full.
	primary := &w_reports[len(w_reports) - 1]

	jb := strings.builder_make(0, 8192)
	defer strings.builder_destroy(&jb)
	fmt.sbprintf(
		&jb,
		`{{"model":"%s","adapter":"%s","primary_workload":"%s","prompt_tokens_min":%d,"prompt_tokens_max":%d,"keys_per_pass":%d,`,
		model_name, binding.adapter, primary.name,
		primary.shape.prompt_tokens.min, primary.shape.prompt_tokens.max, primary.shape.requests,
	)
	fmt.sbprintf(
		&jb,
		`"load_start":[%.2f,%.2f,%.2f],"load_end":[%.2f,%.2f,%.2f],`,
		la_start[0], la_start[1], la_start[2], la_end[0], la_end[1], la_end[2],
	)
	fmt.sbprintf(&jb, `"winner":"%s","keep_awake_ship":%v,"include_plain":%v,"backends":`, primary.decision.winner, primary.decision.keep_awake_ship, cfg.include_plain)
	write_backends_json(&jb, primary.backends[:primary.backend_count])
	strings.write_string(&jb, `,"workloads":[`)
	for &wr, idx in w_reports {
		if idx > 0 { strings.write_byte(&jb, ',') }
		write_workload_report_json(&jb, &wr)
	}
	strings.write_string(&jb, "]}\n")

	if os.write_entire_file(out_json, transmute([]u8)strings.to_string(jb)) != nil {
		fmt.eprintf("failed writing bench report to %s\n", out_json)
		return 1
	}
	fmt.printf("Wrote benchmark report to %s\n", out_json)
	return 0
}

cmd_bench :: proc(args: []string) -> int {
	if len(args) < 1 {
		fmt.eprintln("usage: konbu-model bench NAME|all [--dir DIR] [--manifest PATH] [--out JSON_PATH] [--workload all|legacy|typing] [--typing-workload PATH] [--reps N] [--include-plain]")
		return 2
	}
	target := args[0]
	cfg := Bench_Config{
		dir                  = ".raven/models",
		manifest_path        = "models/models.json",
		typing_workload_path = DEFAULT_TYPING_WORKLOAD_PATH,
		workload_mode        = .All,
		alternating_reps     = 2,
		sleep_scale          = 1.0,
		enforce_typing_shape = true,
		include_plain        = false,
	}
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--dir":
			if i + 1 >= len(args) { return 2 }
			i += 1
			cfg.dir = args[i]
		case "--manifest":
			if i + 1 >= len(args) { return 2 }
			i += 1
			cfg.manifest_path = args[i]
		case "--out":
			if i + 1 >= len(args) { return 2 }
			i += 1
			cfg.out_json = args[i]
		case "--workload":
			if i + 1 >= len(args) { return 2 }
			i += 1
			switch args[i] {
			case "all":    cfg.workload_mode = .All
			case "legacy": cfg.workload_mode = .Legacy
			case "typing": cfg.workload_mode = .Typing
			case:
				fmt.eprintf("unknown workload %q\n", args[i])
				return 2
			}
		case "--typing-workload":
			if i + 1 >= len(args) { return 2 }
			i += 1
			cfg.typing_workload_path = args[i]
		case "--reps":
			if i + 1 >= len(args) { return 2 }
			i += 1
			v, ok := strconv.parse_int(args[i])
			if !ok || v <= 0 { return 2 }
			cfg.alternating_reps = v
		case "--include-plain":
			cfg.include_plain = true
		case:
			fmt.eprintf("unknown flag: %s\n", args[i])
			return 2
		}
	}

	names, ok := resolve_target_models(target, cfg.manifest_path)
	if !ok {
		fmt.eprintf("cannot resolve models from %s\n", cfg.manifest_path)
		return 1
	}
	defer destroy_string_slice(names)

	if target == "all" && len(cfg.out_json) > 0 && len(names) > 1 {
		fmt.eprintln("--out cannot be used with `bench all` (default writes .raven/bench/<model>.json)")
		return 2
	}

	bindings := default_adapters()
	for nm in names {
		rc := run_bench_with_bindings(bindings, nm, cfg)
		if rc != 0 {
			return rc
		}
	}
	return 0
}

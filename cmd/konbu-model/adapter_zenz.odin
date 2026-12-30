package konbu_model

// CLI binding for the zenz-hc4 model family.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:sync"
import "core:time"

import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/zenz"
import zenz_metal "konbu:model/zenz/metal"

@(private = "file")
Zenz_Parity_State :: struct {
	allocator: runtime.Allocator,
	use_metal: bool,
	ad:        model.Adapter,
	handle:    model.Handle,
	wtok:      zenz.Mapped_F16_Weights,
	has_wtok:  bool,
}

@(private = "file")
Zenz_Tok_State :: struct {
	allocator: runtime.Allocator,
	w:         zenz.Mapped_Weights,
}

@(private = "file")
zenz_open_backend :: proc(
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options,
	allocator: runtime.Allocator,
) -> (
	ad: model.Adapter,
	h: model.Handle,
	err: model.Error,
) {
	switch kind {
	case .Metal:
		ad = zenz_metal.adapter()
		h, err = zenz_metal.open_with_options(
			model_dir,
			zenz_metal.Open_Options{
				simulate_missing_device = opts.simulate_missing_device,
				simulate_pipeline_fail  = opts.simulate_pipeline_fail,
				enable_keep_awake       = false,
			},
			allocator,
		)
	case .Metal_Keep_Awake:
		ad = zenz_metal.adapter()
		h, err = zenz_metal.open_with_options(
			model_dir,
			zenz_metal.Open_Options{
				simulate_missing_device = opts.simulate_missing_device,
				simulate_pipeline_fail  = opts.simulate_pipeline_fail,
				enable_keep_awake       = true,
			},
			allocator,
		)
	case .Accelerate:
		ad = zenz.accelerate_adapter()
		h, err = ad.open(model_dir, allocator)
	case .Plain:
		ad = zenz.plain_adapter()
		h, err = ad.open(model_dir, allocator)
	}
	return
}

@(private = "file")
zenz_parity_forward :: proc(s: ^Parity_Session, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if s == nil || s.userdata == nil {
		return false
	}
	st := (^Zenz_Parity_State)(s.userdata)
	if st.use_metal {
		return zenz_metal.forward_raw_tokens(st.handle, tokens, reuse_cache, out_logits)
	}
	return zenz.forward_raw_tokens((^zenz.Engine)(st.handle), tokens, reuse_cache, out_logits)
}

@(private = "file")
zenz_parity_close :: proc(s: ^Parity_Session) {
	if s == nil || s.userdata == nil {
		return
	}
	st := (^Zenz_Parity_State)(s.userdata)
	al := st.allocator
	if st.has_wtok {
		zenz.close_f16_weights(&st.wtok)
	}
	if st.handle != nil {
		st.ad.close(st.handle)
	}
	free(st, al)
	s^ = {}
}

@(private = "file")
zenz_open_parity :: proc(
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options,
	allocator: runtime.Allocator,
) -> (
	sess: Parity_Session,
	err_msg: string,
	ok: bool,
) {
	st, aerr := new(Zenz_Parity_State, allocator)
	if aerr != nil || st == nil {
		return {}, fmt.aprintf("allocate zenz parity state failed: %v", aerr, allocator = allocator), false
	}
	st.allocator = allocator
	st.use_metal = (kind == .Metal || kind == .Metal_Keep_Awake)

	published := false
	defer if !published {
		if st.has_wtok {
			zenz.close_f16_weights(&st.wtok)
		}
		if st.handle != nil {
			st.ad.close(st.handle)
		}
		free(st, allocator)
	}

	ad, h, err := zenz_open_backend(kind, model_dir, opts, allocator)
	if err != .None || h == nil {
		return {}, fmt.aprintf("open zenz %s failed: %v", backend_kind_label(kind), err, allocator = allocator), false
	}
	st.ad = ad
	st.handle = h

	actual_backend := ad.info(h).backend
	if st.use_metal {
		wtok, werr := zenz.open_f16_weights(model_dir, allocator)
		if werr != .None {
			return {}, fmt.aprintf("open zenz f16 weights for tokenizer failed: %v", werr, allocator = allocator), false
		}
		st.wtok = wtok
		st.has_wtok = true
		published = true
		return Parity_Session{
			userdata    = rawptr(st),
			tok         = &st.wtok.tok,
			vocab_size  = int(st.wtok.config.vocab_size),
			backend     = actual_backend,
			forward_raw = zenz_parity_forward,
			close       = zenz_parity_close,
		}, "", true
	}

	eng := (^zenz.Engine)(h)
	published = true
	return Parity_Session{
		userdata    = rawptr(st),
		tok         = &eng.w.tok,
		vocab_size  = int(eng.w.config.vocab_size),
		backend     = actual_backend,
		forward_raw = zenz_parity_forward,
		close       = zenz_parity_close,
	}, "", true
}

@(private = "file")
zenz_tok_close :: proc(s: ^Tokenizer_Session) {
	if s == nil || s.userdata == nil {
		return
	}
	st := (^Zenz_Tok_State)(s.userdata)
	al := st.allocator
	zenz.close_weights(&st.w)
	free(st, al)
	s^ = {}
}

@(private = "file")
zenz_open_tokenizer :: proc(
	model_dir: string,
	allocator: runtime.Allocator,
) -> (
	sess: Tokenizer_Session,
	err_msg: string,
	ok: bool,
) {
	st, aerr := new(Zenz_Tok_State, allocator)
	if aerr != nil || st == nil {
		return {}, fmt.aprintf("allocate zenz tokenizer state failed: %v", aerr, allocator = allocator), false
	}
	st.allocator = allocator
	w, werr := zenz.open_weights(model_dir, allocator)
	if werr != .None {
		free(st, allocator)
		return {}, fmt.aprintf("open zenz weights failed: %v", werr, allocator = allocator), false
	}
	st.w = w
	return Tokenizer_Session{
		userdata = rawptr(st),
		tok      = &st.w.tok,
		max_seq  = int(st.w.config.max_seq),
		close    = zenz_tok_close,
	}, "", true
}

@(private = "file")
zenz_encode_request_shape :: proc(
	ts: ^Tokenizer_Session,
	req: model.Request,
	prompt_out: []u32,
) -> (
	shape: Request_Shape,
	ok: bool,
) {
	if ts == nil || ts.tok == nil || len(req.candidates) == 0 || len(req.candidates) > model.MAX_CANDIDATES {
		return {}, false
	}
	cands: [model.MAX_CANDIDATES]zenz.Candidate_Tokens
	max_c := 0
	for cand, ci in req.candidates {
		n, cok := zenz.encode_candidate(ts.tok, cand, cands[ci].ids[:], cands[ci].byte_offs[:])
		if !cok {
			return {}, false
		}
		cands[ci].count = n
		if n > max_c {
			max_c = n
		}
	}
	n_prompt, pok := zenz.build_prompt_tokens(ts.tok, req.left, req.right, req.reading, max_c, ts.max_seq, prompt_out)
	if !pok {
		return {}, false
	}
	nodes := make([dynamic]zenz.Trie_Node, 0, 128)
	defer delete(nodes)
	depth := zenz.build_candidate_trie(cands[:len(req.candidates)], &nodes)
	return Request_Shape{
		prompt_tokens = n_prompt,
		trie_nodes    = len(nodes),
		trie_depth    = depth,
	}, true
}

@(private = "file")
zenz_extra_conformance :: proc(binding: ^Adapter_Binding, valid_dir: string, iters: int) -> bool {
	// 1. Test cancel within one trie level on real weights (S07).
	ad, ha, err_msg, ok := open_checked_backend(binding, .Accelerate, valid_dir)
	defer delete(err_msg)
	if !ok {
		fmt.eprintf("open accelerate failed: %s\n", err_msg)
		return false
	}
	defer ad.close(ha)

	eng := (^zenz.Engine)(ha)
	cancel: u32 = 0
	cancel_hook :: proc(level: int, userdata: rawptr) {
		if level == 0 {
			c := (^u32)(userdata)
			sync.atomic_store_explicit(c, 1, .Release)
		}
	}
	eng.on_trie_level = cancel_hook
	eng.on_trie_level_data = &cancel

	cancel_req := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうとではたらく",
		candidates = []string{"京都で働くことになりました", "今日とで働くことになりました"},
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	out_c: [2]model.Score
	st_c := ad.score(ha, cancel_req, &cancel, out_c[:])
	eng.on_trie_level = nil
	if st_c != .Cancelled || eng.last_trie_levels_run != 1 {
		fmt.eprintf("FAIL cancel-within-one-level: status=%v levels=%d\n", st_c, eng.last_trie_levels_run)
		return false
	}
	fmt.println("PASS cancel returns within one trie level (levels=1)")

	// 2. Measure Accelerate 16-candidate p50 wall time <= 20 ms (S07).
	cands_16 := [model.MAX_CANDIDATES]string{
		"橋を渡る", "端を渡る", "箸を渡る", "はしを渡る",
		"橋をわたる", "端をわたる", "箸をわたる", "はしをわたる",
		"橋を渡った", "端を渡った", "箸を渡った", "はしを渡った",
		"橋渡る", "端渡る", "箸渡る", "ハシヲワタル",
	}
	readings := [4]string{"はしをわ", "はしをわた", "はしをわたる", "はしをわた"}
	sync.atomic_store_explicit(&cancel, 0, .Release)
	bench_req := model.Request{
		left       = "川の近くまで歩いて",
		right      = "前に一度立ち止まった。",
		reading    = "はしをわたる",
		candidates = cands_16[:],
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(30 * time.Second)},
	}
	out_acc: [model.MAX_CANDIDATES]model.Score
	times_ms := make([]f64, iters)
	defer delete(times_ms)
	for w in 0 ..< 3 {
		bench_req.reading = readings[w % len(readings)]
		bench_req.deadline = time.Tick{_nsec = time.tick_now()._nsec + i64(30 * time.Second)}
		_ = ad.score(ha, bench_req, &cancel, out_acc[:])
	}
	for it in 0 ..< iters {
		bench_req.reading = readings[it % len(readings)]
		bench_req.deadline = time.Tick{_nsec = time.tick_now()._nsec + i64(30 * time.Second)}
		t0 := time.tick_now()
		st_b := ad.score(ha, bench_req, &cancel, out_acc[:])
		dt := time.tick_since(t0)
		if st_b != .Done {
			fmt.eprintf("FAIL bench iter %d: %v\n", it, st_b)
			return false
		}
		times_ms[it] = time.duration_milliseconds(dt)
	}
	slice.sort(times_ms)
	p50 := times_ms[iters / 2]
	p95 := times_ms[(iters * 95) / 100]
	la := read_load_avg()
	fmt.printf(
		"16-candidate Accelerate wall time (%d iters): p50=%.3f ms, p95=%.3f ms, min=%.3f ms, max=%.3f ms (loadavg=%.2f %.2f %.2f)\n",
		iters, p50, p95, times_ms[0], times_ms[iters - 1], la[0], la[1], la[2],
	)
	if p50 > 20.0 {
		fmt.eprintf("FAIL 16-candidate Accelerate p50 %.3f ms > 20.0 ms\n", p50)
		return false
	}
	fmt.println("PASS 16-candidate Accelerate p50 <= 20 ms")
	return true
}

zenz_binding :: proc() -> Adapter_Binding {
	return Adapter_Binding{
		adapter                      = zenz.ADAPTER_NAME,
		convert                      = model_fetch.convert_zenz,
		slow_plain_cpu               = false,
		open_backend                 = zenz_open_backend,
		open_parity                  = zenz_open_parity,
		open_tokenizer               = zenz_open_tokenizer,
		encode_request_shape         = zenz_encode_request_shape,
		weights_zero_copy            = zenz_metal.weights_are_zero_copy,
		command_buffers_submitted    = zenz_metal.command_buffers_submitted,
		last_request_command_buffers = zenz_metal.last_request_command_buffers,
		total_gpu_ns                 = zenz_metal.total_gpu_ns,
		extra_conformance            = zenz_extra_conformance,
	}
}

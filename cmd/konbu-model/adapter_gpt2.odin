package konbu_model

// CLI binding for the gpt2 model family (genmai-90M and genmai-310M).

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:sync"
import "core:time"

import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import gpt2_metal "konbu:model/gpt2/metal"

@(private = "file")
Gpt2_Parity_State :: struct {
	allocator: runtime.Allocator,
	use_metal: bool,
	ad:        model.Adapter,
	handle:    model.Handle,
	wtok:      gpt2.Mapped_Weights,
	has_wtok:  bool,
}

@(private = "file")
Gpt2_Tok_State :: struct {
	allocator: runtime.Allocator,
	w:         gpt2.Mapped_Weights,
}

@(private = "file")
gpt2_open_backend :: proc(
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
		ad = gpt2_metal.adapter()
		h, err = gpt2_metal.open_with_options(
			model_dir,
			gpt2_metal.Open_Options{
				simulate_missing_device = opts.simulate_missing_device,
				simulate_pipeline_fail  = opts.simulate_pipeline_fail,
				enable_keep_awake       = false,
			},
			allocator,
		)
	case .Metal_Keep_Awake:
		ad = gpt2_metal.adapter()
		h, err = gpt2_metal.open_with_options(
			model_dir,
			gpt2_metal.Open_Options{
				simulate_missing_device = opts.simulate_missing_device,
				simulate_pipeline_fail  = opts.simulate_pipeline_fail,
				enable_keep_awake       = true,
			},
			allocator,
		)
	case .Accelerate:
		ad = gpt2.accelerate_adapter()
		h, err = ad.open(model_dir, allocator)
	case .Plain:
		ad = gpt2.plain_adapter()
		h, err = ad.open(model_dir, allocator)
	}
	return
}

@(private = "file")
gpt2_parity_forward :: proc(s: ^Parity_Session, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if s == nil || s.userdata == nil {
		return false
	}
	st := (^Gpt2_Parity_State)(s.userdata)
	if st.use_metal {
		return gpt2_metal.forward_raw_tokens(st.handle, tokens, reuse_cache, out_logits)
	}
	return gpt2.forward_raw_tokens((^gpt2.Engine)(st.handle), tokens, reuse_cache, out_logits)
}

@(private = "file")
gpt2_parity_close :: proc(s: ^Parity_Session) {
	if s == nil || s.userdata == nil {
		return
	}
	st := (^Gpt2_Parity_State)(s.userdata)
	al := st.allocator
	if st.has_wtok {
		gpt2.close_weights(&st.wtok)
	}
	if st.handle != nil {
		st.ad.close(st.handle)
	}
	free(st, al)
	s^ = {}
}

@(private = "file")
gpt2_open_parity :: proc(
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options,
	allocator: runtime.Allocator,
) -> (
	sess: Parity_Session,
	err_msg: string,
	ok: bool,
) {
	st, aerr := new(Gpt2_Parity_State, allocator)
	if aerr != nil || st == nil {
		return {}, fmt.aprintf("allocate gpt2 parity state failed: %v", aerr, allocator = allocator), false
	}
	st.allocator = allocator
	st.use_metal = (kind == .Metal || kind == .Metal_Keep_Awake)

	published := false
	defer if !published {
		if st.has_wtok {
			gpt2.close_weights(&st.wtok)
		}
		if st.handle != nil {
			st.ad.close(st.handle)
		}
		free(st, allocator)
	}

	ad, h, err := gpt2_open_backend(kind, model_dir, opts, allocator)
	if err != .None || h == nil {
		return {}, fmt.aprintf("open gpt2 %s failed: %v", backend_kind_label(kind), err, allocator = allocator), false
	}
	st.ad = ad
	st.handle = h

	actual_backend := ad.info(h).backend
	if st.use_metal {
		wtok, werr := gpt2.open_weights(model_dir, allocator)
		if werr != .None {
			return {}, fmt.aprintf("open gpt2 weights for tokenizer failed: %v", werr, allocator = allocator), false
		}
		st.wtok = wtok
		st.has_wtok = true
		published = true
		return Parity_Session{
			userdata    = rawptr(st),
			tok         = &st.wtok.tok,
			vocab_size  = int(st.wtok.config.vocab_size),
			backend     = actual_backend,
			forward_raw = gpt2_parity_forward,
			close       = gpt2_parity_close,
		}, "", true
	}

	eng := (^gpt2.Engine)(h)
	published = true
	return Parity_Session{
		userdata    = rawptr(st),
		tok         = &eng.w.tok,
		vocab_size  = int(eng.w.config.vocab_size),
		backend     = actual_backend,
		forward_raw = gpt2_parity_forward,
		close       = gpt2_parity_close,
	}, "", true
}

@(private = "file")
gpt2_tok_close :: proc(s: ^Tokenizer_Session) {
	if s == nil || s.userdata == nil {
		return
	}
	st := (^Gpt2_Tok_State)(s.userdata)
	al := st.allocator
	gpt2.close_weights(&st.w)
	free(st, al)
	s^ = {}
}

@(private = "file")
gpt2_open_tokenizer :: proc(
	model_dir: string,
	allocator: runtime.Allocator,
) -> (
	sess: Tokenizer_Session,
	err_msg: string,
	ok: bool,
) {
	st, aerr := new(Gpt2_Tok_State, allocator)
	if aerr != nil || st == nil {
		return {}, fmt.aprintf("allocate gpt2 tokenizer state failed: %v", aerr, allocator = allocator), false
	}
	st.allocator = allocator
	w, werr := gpt2.open_weights(model_dir, allocator)
	if werr != .None {
		free(st, allocator)
		return {}, fmt.aprintf("open gpt2 weights failed: %v", werr, allocator = allocator), false
	}
	st.w = w
	return Tokenizer_Session{
		userdata = rawptr(st),
		tok      = &st.w.tok,
		max_seq  = int(st.w.config.max_seq),
		close    = gpt2_tok_close,
	}, "", true
}

@(private = "file")
gpt2_encode_request_shape :: proc(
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
	cands: [model.MAX_CANDIDATES]gpt2.Candidate_Tokens
	max_c := 0
	for cand, ci in req.candidates {
		n, cok := gpt2.encode_candidate(ts.tok, cand, cands[ci].ids[:], cands[ci].byte_offs[:])
		if !cok {
			return {}, false
		}
		cands[ci].count = n
		if n > max_c {
			max_c = n
		}
	}
	max_prompt := min(gpt2.MAX_ACTIVE_PROMPT, ts.max_seq)
	n_prompt, pok := gpt2.build_kkc_prompt(ts.tok, req.left, req.reading, max_c, max_prompt, ts.max_seq, prompt_out)
	if !pok {
		return {}, false
	}
	nodes, nerr := make([dynamic]gpt2.Trie_Node, 0, 128)
	if nerr != nil {
		return {}, false
	}
	defer delete(nodes)
	depth, trie_ok := gpt2.build_candidate_trie(cands[:len(req.candidates)], &nodes, true)
	if !trie_ok {
		return {}, false
	}
	return Request_Shape{
		prompt_tokens = n_prompt,
		trie_nodes    = len(nodes),
		trie_depth    = depth,
	}, true
}

@(private = "file")
gpt2_extra_conformance :: proc(binding: ^Adapter_Binding, valid_dir: string, iters: int) -> bool {
	_ = iters
	acc_ad, ha, ea_msg, oka := open_checked_backend(binding, .Accelerate, valid_dir)
	defer delete(ea_msg)
	if !oka {
		fmt.eprintf("FAIL gpt2 extra conformance accelerate open: %s\n", ea_msg)
		return false
	}
	defer acc_ad.close(ha)

	if !acc_ad.info(ha).supports_right_context {
		fmt.eprintln("FAIL gpt2 accelerate does not declare supports_right_context")
		return false
	}
	if acc_ad.generate == nil {
		fmt.eprintln("FAIL gpt2 accelerate missing generate proc")
		return false
	}

	cancel: u32 = 0
	// 1. Verify right-context scoring changes scores meaningfully vs empty right context.
	cands_r := []string{"橋", "箸", "端"}
	req_no_r := model.Request{
		left       = "",
		right      = "",
		reading    = "はし",
		candidates = cands_r,
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(60 * time.Second)},
	}
	req_with_r := model.Request{
		left       = "",
		right      = "を渡る。",
		reading    = "はし",
		candidates = cands_r,
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(60 * time.Second)},
	}
	sc_no_r: [3]model.Score
	sc_with_r: [3]model.Score
	if acc_ad.score(ha, req_no_r, &cancel, sc_no_r[:]) != .Done {
		fmt.eprintln("FAIL gpt2 accelerate empty-right score")
		return false
	}
	if acc_ad.score(ha, req_with_r, &cancel, sc_with_r[:]) != .Done {
		fmt.eprintln("FAIL gpt2 accelerate with-right score")
		return false
	}
	if math.abs(sc_with_r[0].log_prob - sc_no_r[0].log_prob) < 1e-3 {
		fmt.eprintf("FAIL gpt2 right-context did not affect score: no_r=%f with_r=%f\n", sc_no_r[0].log_prob, sc_with_r[0].log_prob)
		return false
	}
	if !(sc_with_r[0].log_prob > sc_with_r[1].log_prob && sc_with_r[0].log_prob > sc_with_r[2].log_prob) {
		fmt.eprintf("FAIL gpt2 right-context ranking for 橋を渡る: %f, %f, %f\n", sc_with_r[0].log_prob, sc_with_r[1].log_prob, sc_with_r[2].log_prob)
		return false
	}

	// 2. Verify 5-beam generation on CPU Accelerate and cancellation handling.
	gen_req := model.Generate_Request{
		left           = "来月から",
		reading        = "きょうとではたらく",
		num_beams      = model.MAX_BEAMS,
		max_new_tokens = 24,
		deadline       = time.Tick{_nsec = time.tick_now()._nsec + i64(60 * time.Second)},
	}
	acc_beams: [model.MAX_BEAMS]model.Generated_Candidate
	n_acc, st_acc := acc_ad.generate(ha, gen_req, &cancel, acc_beams[:], context.allocator)
	defer model.free_generated_candidates(acc_beams[:n_acc], context.allocator)
	if st_acc != .Done || n_acc == 0 {
		fmt.eprintf("FAIL gpt2 accelerate generate: status=%v count=%d\n", st_acc, n_acc)
		return false
	}

	sync.atomic_store_explicit(&cancel, 1, .Release)
	cancel_beams: [model.MAX_BEAMS]model.Generated_Candidate
	n_can, st_can := acc_ad.generate(ha, gen_req, &cancel, cancel_beams[:], context.allocator)
	model.free_generated_candidates(cancel_beams[:n_can], context.allocator)
	sync.atomic_store_explicit(&cancel, 0, .Release)
	if st_can != .Cancelled {
		fmt.eprintf("FAIL gpt2 generate cancel expected Cancelled, got %v\n", st_can)
		return false
	}

	// 3. On macOS, verify Metal vs CPU Accelerate agreement on right-context scoring AND 5-beam generation.
	when ODIN_OS == .Darwin {
		mtl_ad, hm, em_msg, okm := open_checked_backend(binding, .Metal, valid_dir)
		defer delete(em_msg)
		if !okm {
			fmt.eprintf("FAIL gpt2 extra conformance metal open: %s\n", em_msg)
			return false
		}
		defer mtl_ad.close(hm)

		if !mtl_ad.info(hm).supports_right_context || mtl_ad.generate == nil {
			fmt.eprintln("FAIL gpt2 metal missing right-context or generate support")
			return false
		}
		sc_mtl_r: [3]model.Score
		req_with_r.deadline = time.Tick{_nsec = time.tick_now()._nsec + i64(60 * time.Second)}
		if mtl_ad.score(hm, req_with_r, &cancel, sc_mtl_r[:]) != .Done {
			fmt.eprintln("FAIL gpt2 metal with-right score")
			return false
		}
		max_r_diff := f32(0)
		for i in 0 ..< 3 {
			d := math.abs(sc_mtl_r[i].log_prob - sc_with_r[i].log_prob)
			if math.is_nan(d) || d > max_r_diff {
				max_r_diff = d
			}
		}
		if math.is_nan(max_r_diff) || max_r_diff > 1e-3 {
			fmt.eprintf("FAIL gpt2 metal vs accelerate right-context diff %.6e > 1e-3\n", max_r_diff)
			return false
		}

		mtl_beams: [model.MAX_BEAMS]model.Generated_Candidate
		gen_req.deadline = time.Tick{_nsec = time.tick_now()._nsec + i64(60 * time.Second)}
		n_mtl, st_mtl := mtl_ad.generate(hm, gen_req, &cancel, mtl_beams[:], context.allocator)
		defer model.free_generated_candidates(mtl_beams[:n_mtl], context.allocator)
		if st_mtl != .Done || n_mtl != n_acc {
			fmt.eprintf("FAIL gpt2 metal generate: status=%v count=%d (cpu=%d)\n", st_mtl, n_mtl, n_acc)
			return false
		}
		max_g_diff := f32(0)
		for i in 0 ..< n_acc {
			if mtl_beams[i].surface != acc_beams[i].surface {
				fmt.eprintf("FAIL gpt2 metal vs cpu beam[%d] surface mismatch: %q vs %q\n", i, mtl_beams[i].surface, acc_beams[i].surface)
				return false
			}
			d := math.abs(mtl_beams[i].log_prob - acc_beams[i].log_prob)
			if math.is_nan(d) || d > max_g_diff {
				max_g_diff = d
			}
		}
		if math.is_nan(max_g_diff) || max_g_diff > 1e-3 {
			fmt.eprintf("FAIL gpt2 metal vs cpu beam log_prob diff %.6e > 1e-3\n", max_g_diff)
			return false
		}
		fmt.printf(
			"PASS gpt2 right-context & 5-beam parity (right_diff=%.6e, beams=%d, top1=%q, beam_diff=%.6e)\n",
			max_r_diff, n_mtl, mtl_beams[0].surface, max_g_diff,
		)
	}
	return true
}

gpt2_binding :: proc() -> Adapter_Binding {
	return Adapter_Binding{
		adapter                      = gpt2.ADAPTER_NAME,
		convert                      = model_fetch.convert_gpt2,
		slow_plain_cpu               = true,
		max_score_command_buffers    = 2,
		open_backend                 = gpt2_open_backend,
		open_parity                  = gpt2_open_parity,
		open_tokenizer               = gpt2_open_tokenizer,
		encode_request_shape         = gpt2_encode_request_shape,
		weights_zero_copy            = gpt2_metal.weights_are_zero_copy,
		command_buffers_submitted    = gpt2_metal.command_buffers_submitted,
		last_request_command_buffers = gpt2_metal.last_request_command_buffers,
		total_gpu_ns                 = gpt2_metal.total_gpu_ns,
		extra_conformance            = gpt2_extra_conformance,
	}
}

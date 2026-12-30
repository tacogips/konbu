package konbu_model

// CLI binding for the rwkv7 model family.

import "base:runtime"
import "core:fmt"

import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/rwkv"
import rwkv_metal "konbu:model/rwkv/metal"

@(private = "file")
Rwkv_Parity_State :: struct {
	allocator: runtime.Allocator,
	use_metal: bool,
	ad:        model.Adapter,
	handle:    model.Handle,
	wtok:      rwkv.Mapped_Weights,
	has_wtok:  bool,
}

@(private = "file")
Rwkv_Tok_State :: struct {
	allocator: runtime.Allocator,
	w:         rwkv.Mapped_Weights,
}

@(private = "file")
rwkv_open_backend :: proc(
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
		ad = rwkv_metal.adapter()
		h, err = rwkv_metal.open_with_options(
			model_dir,
			rwkv_metal.Open_Options{
				simulate_missing_device = opts.simulate_missing_device,
				simulate_pipeline_fail  = opts.simulate_pipeline_fail,
				enable_keep_awake       = false,
			},
			allocator,
		)
	case .Metal_Keep_Awake:
		ad = rwkv_metal.adapter()
		h, err = rwkv_metal.open_with_options(
			model_dir,
			rwkv_metal.Open_Options{
				simulate_missing_device = opts.simulate_missing_device,
				simulate_pipeline_fail  = opts.simulate_pipeline_fail,
				enable_keep_awake       = true,
			},
			allocator,
		)
	case .Accelerate:
		ad = rwkv.accelerate_adapter()
		h, err = ad.open(model_dir, allocator)
	case .Plain:
		ad = rwkv.plain_adapter()
		h, err = ad.open(model_dir, allocator)
	}
	return
}

@(private = "file")
rwkv_parity_forward :: proc(s: ^Parity_Session, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if s == nil || s.userdata == nil {
		return false
	}
	st := (^Rwkv_Parity_State)(s.userdata)
	if st.use_metal {
		return rwkv_metal.forward_raw_tokens(st.handle, tokens, reuse_cache, out_logits)
	}
	return rwkv.forward_raw_tokens((^rwkv.Engine)(st.handle), tokens, reuse_cache, out_logits)
}

@(private = "file")
rwkv_parity_close :: proc(s: ^Parity_Session) {
	if s == nil || s.userdata == nil {
		return
	}
	st := (^Rwkv_Parity_State)(s.userdata)
	al := st.allocator
	if st.has_wtok {
		rwkv.close_weights(&st.wtok)
	}
	if st.handle != nil {
		st.ad.close(st.handle)
	}
	free(st, al)
	s^ = {}
}

@(private = "file")
rwkv_open_parity :: proc(
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options,
	allocator: runtime.Allocator,
) -> (
	sess: Parity_Session,
	err_msg: string,
	ok: bool,
) {
	st, aerr := new(Rwkv_Parity_State, allocator)
	if aerr != nil || st == nil {
		return {}, fmt.aprintf("allocate rwkv parity state failed: %v", aerr, allocator = allocator), false
	}
	st.allocator = allocator
	st.use_metal = (kind == .Metal || kind == .Metal_Keep_Awake)

	published := false
	defer if !published {
		if st.has_wtok {
			rwkv.close_weights(&st.wtok)
		}
		if st.handle != nil {
			st.ad.close(st.handle)
		}
		free(st, allocator)
	}

	ad, h, err := rwkv_open_backend(kind, model_dir, opts, allocator)
	if err != .None || h == nil {
		return {}, fmt.aprintf("open rwkv %s failed: %v", backend_kind_label(kind), err, allocator = allocator), false
	}
	st.ad = ad
	st.handle = h

	actual_backend := ad.info(h).backend
	if st.use_metal {
		wtok, werr := rwkv.open_weights(model_dir, allocator)
		if werr != .None {
			return {}, fmt.aprintf("open rwkv weights for tokenizer failed: %v", werr, allocator = allocator), false
		}
		st.wtok = wtok
		st.has_wtok = true
		published = true
		return Parity_Session{
			userdata    = rawptr(st),
			tok         = &st.wtok.tok,
			vocab_size  = int(st.wtok.config.vocab_size),
			backend     = actual_backend,
			forward_raw = rwkv_parity_forward,
			close       = rwkv_parity_close,
		}, "", true
	}

	eng := (^rwkv.Engine)(h)
	published = true
	return Parity_Session{
		userdata    = rawptr(st),
		tok         = &eng.w.tok,
		vocab_size  = int(eng.w.config.vocab_size),
		backend     = actual_backend,
		forward_raw = rwkv_parity_forward,
		close       = rwkv_parity_close,
	}, "", true
}

@(private = "file")
rwkv_tok_close :: proc(s: ^Tokenizer_Session) {
	if s == nil || s.userdata == nil {
		return
	}
	st := (^Rwkv_Tok_State)(s.userdata)
	al := st.allocator
	rwkv.close_weights(&st.w)
	free(st, al)
	s^ = {}
}

@(private = "file")
rwkv_open_tokenizer :: proc(
	model_dir: string,
	allocator: runtime.Allocator,
) -> (
	sess: Tokenizer_Session,
	err_msg: string,
	ok: bool,
) {
	st, aerr := new(Rwkv_Tok_State, allocator)
	if aerr != nil || st == nil {
		return {}, fmt.aprintf("allocate rwkv tokenizer state failed: %v", aerr, allocator = allocator), false
	}
	st.allocator = allocator
	w, werr := rwkv.open_weights(model_dir, allocator)
	if werr != .None {
		free(st, allocator)
		return {}, fmt.aprintf("open rwkv weights failed: %v", werr, allocator = allocator), false
	}
	st.w = w
	return Tokenizer_Session{
		userdata = rawptr(st),
		tok      = &st.w.tok,
		max_seq  = int(st.w.config.max_seq),
		close    = rwkv_tok_close,
	}, "", true
}

@(private = "file")
rwkv_encode_request_shape :: proc(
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
	cands: [model.MAX_CANDIDATES]rwkv.Candidate_Tokens
	max_c := 0
	for cand, ci in req.candidates {
		n, cok := rwkv.encode_candidate(ts.tok, cand, cands[ci].ids[:], cands[ci].byte_offs[:])
		if !cok {
			return {}, false
		}
		cands[ci].count = n
		if n > max_c {
			max_c = n
		}
	}
	lay, pok := rwkv.build_prompt_tokens(ts.tok, req.left, req.right, req.reading, max_c, ts.max_seq, prompt_out)
	if !pok {
		return {}, false
	}
	nodes := make([dynamic]rwkv.Trie_Node, 0, 128)
	defer delete(nodes)
	depth := rwkv.build_candidate_trie(cands[:len(req.candidates)], &nodes)
	return Request_Shape{
		prompt_tokens = lay.total,
		trie_nodes    = len(nodes),
		trie_depth    = depth,
	}, true
}

rwkv_binding :: proc() -> Adapter_Binding {
	return Adapter_Binding{
		adapter                      = rwkv.ADAPTER_NAME,
		convert                      = model_fetch.convert_rwkv,
		slow_plain_cpu               = true,
		open_backend                 = rwkv_open_backend,
		open_parity                  = rwkv_open_parity,
		open_tokenizer               = rwkv_open_tokenizer,
		encode_request_shape         = rwkv_encode_request_shape,
		weights_zero_copy            = rwkv_metal.weights_are_zero_copy,
		command_buffers_submitted    = rwkv_metal.command_buffers_submitted,
		last_request_command_buffers = rwkv_metal.last_request_command_buffers,
		total_gpu_ns                 = rwkv_metal.total_gpu_ns,
		extra_conformance            = nil,
	}
}

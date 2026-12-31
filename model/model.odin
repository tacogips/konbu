package model

import "base:runtime"
import "core:math"
import "core:time"

MAX_CANDIDATES         :: 16
MAX_PREDICT_CANDIDATES :: 24
MAX_CONTINUE_TOKENS    :: 24
MAX_BEAMS              :: 5
MAX_TRACE_PASSES       :: 64

Trace_Stage :: enum u8 {
	None,
	Score_R1,
	Score_R2,
	Score_Beam,
	Generate,
}

Trace_Pass_Kind :: enum u8 {
	Unknown,
	GPT2_KKC,
	GPT2_Self_LM,
	GPT2_Beam_Prompt,
	GPT2_Beam_Decode,
}

Pass_Trace :: struct {
	model_name:     [40]u8,
	model_name_len: u8,
	stage:          Trace_Stage,
	kind:           Trace_Pass_Kind,
	wall_ns:        i64,
	gpu_wait_ns:    i64,
	gpu_exec_ns:    i64,
	cbs:            u32,
	b_prompt:       u32,
	n_nodes:        u32,
	n_cands:        u32,
}

// Per-request model pass and GPU wait trace. Passed as nil when tracing is disabled.
Trace :: struct {
	current_stage:  Trace_Stage,
	passes:         [MAX_TRACE_PASSES]Pass_Trace,
	pass_count:     int,
	dropped_passes: u32,
	total_gpu_wait: i64,
	total_gpu_exec: i64,
	total_gpu_cbs:  u32,
}

trace_record_pass :: proc(
	t: ^Trace,
	model_name: string,
	kind: Trace_Pass_Kind,
	wall_ns: i64,
	gpu_wait_ns: i64,
	gpu_exec_ns: i64,
	cbs: u32,
	b_prompt: u32,
	n_nodes: u32,
	n_cands: u32,
) {
	if t == nil {
		return
	}
	w_ns := max(i64(0), wall_ns)
	gw_ns := max(i64(0), gpu_wait_ns)
	ge_ns := max(i64(0), gpu_exec_ns)
	t.total_gpu_wait += gw_ns
	t.total_gpu_exec += ge_ns
	t.total_gpu_cbs += cbs
	if t.pass_count >= MAX_TRACE_PASSES {
		t.dropped_passes += 1
		return
	}
	pt := Pass_Trace{
		stage       = t.current_stage,
		kind        = kind,
		wall_ns     = w_ns,
		gpu_wait_ns = gw_ns,
		gpu_exec_ns = ge_ns,
		cbs         = cbs,
		b_prompt    = b_prompt,
		n_nodes     = n_nodes,
		n_cands     = n_cands,
	}
	n := min(len(model_name), len(pt.model_name))
	if n > 0 {
		copy(pt.model_name[:n], transmute([]u8)model_name[:n])
		pt.model_name_len = u8(n)
	}
	t.passes[t.pass_count] = pt
	t.pass_count += 1
}

pass_trace_model_name :: proc(p: ^Pass_Trace) -> string {
	if p == nil {
		return ""
	}
	return string(p.model_name[:p.model_name_len])
}

trace_stage_name :: proc(s: Trace_Stage) -> string {
	switch s {
	case .None:       return "none"
	case .Score_R1:   return "r1"
	case .Score_R2:   return "r2"
	case .Score_Beam: return "beam_score"
	case .Generate:   return "gen"
	}
	return "none"
}

trace_pass_kind_name :: proc(k: Trace_Pass_Kind) -> string {
	switch k {
	case .Unknown:          return "unknown"
	case .GPT2_KKC:         return "kkc"
	case .GPT2_Self_LM:     return "self_lm"
	case .GPT2_Beam_Prompt: return "beam_prompt"
	case .GPT2_Beam_Decode: return "beam_decode"
	}
	return "unknown"
}

Status :: enum u8 {
	Invalid,
	Done,
	Cancelled,
	Deadline,
	Failed,
}

Error :: enum u8 {
	None,
	Not_Found,
	Bad_Format,
	Wrong_Model,
	Memory,
	Device,
}

Info :: struct {
	name:                   string,
	max_tokens:             int,
	weights_bytes:          i64,
	backend:                string,
	rank_deadline_ms:       u16,
	supports_right_context: bool,
}

Request :: struct {
	left:                   string,
	right:                  string,
	reading:                string,
	candidates:             []string,
	deadline:               time.Tick,
	trace:                  ^Trace,
	// Caller opt-in: allow skipping a constant-offset single-survivor Self-LM pass
	// when no cross-call score comparison (e.g., Round 2 or beam rescoring) can follow.
	// Defaults to false so Adapter.score keeps one consistent scale across calls.
	allow_self_lm_skip:     bool,
	// Caller opt-in: run ONLY the Self-LM pass (skipping KKC scoring and KKC pruning)
	// and report `kkc_log_prob = 0, has_kkc_log_prob = true` so `log_prob - kkc_log_prob`
	// yields exact unpruned Self-LM scores for every candidate in a single pass.
	self_lm_only:           bool,
	// Optional precomputed KKC log-probabilities from a preceding `generate` call for the
	// exact same prompt (len == len(candidates), finite <= 0). When present and the cached
	// KKC prompt tokens match exactly, adapters may skip the redundant KKC forward pass and
	// run only Self-LM / right-context scoring on the exact same score scale.
	known_kkc_log_probs:    []f32,
	// Context range controlling how much left/right text is retained and whether right stops at sentence end.
	context_range:          Context_Range,
	// Minimum token room reserved for reading + candidates when trimming long context across keystrokes
	// in a composition so the cached prompt prefix stays stable (0 = use current request's length only).
	context_reserve_tokens: u16,
}

Score :: struct {
	log_prob:         f32,
	kkc_log_prob:     f32,
	diverge_at:       i32, // -1: agreed; otherwise byte offset in candidate
	wanted:           [8]u8,
	wanted_len:       u8,
	has_kkc_log_prob: bool,
}

Generate_Request :: struct {
	left:                   string,
	right:                  string,
	reading:                string,
	num_beams:              int,
	max_new_tokens:         int,
	deadline:               time.Tick,
	trace:                  ^Trace,
	// Optional lattice-top surface used as an exact speculative decoding draft hint
	// (never alters the mathematical beam search output).
	draft_surface:          string,
	context_range:          Context_Range,
	context_reserve_tokens: u16,
}

Generated_Candidate :: struct {
	surface:             string,
	log_prob:            f32,
	// True iff `encode_candidate(surface)` reproduces the exact generated token sequence
	// whose KKC log-probability is `log_prob`, allowing `Request.known_kkc_log_probs` reuse.
	exact_canonical_kkc: bool,
}

free_generated_candidates :: proc(cands: []Generated_Candidate, allocator := context.allocator) {
	for &c in cands {
		if c.surface != "" {
			delete(c.surface, allocator)
			c.surface = ""
		}
	}
}

// Self-LM candidate scoring request for word prediction (up to MAX_PREDICT_CANDIDATES = 24).
// Scores each candidate under causal P_LM(cand | left) and P_LM(right | left, cand) without
// conditioning on a truncated KKC reading.
LM_Request :: struct {
	left:                   string,
	right:                  string,
	candidates:             []string,
	deadline:               time.Tick,
	trace:                  ^Trace,
	context_range:          Context_Range,
	context_reserve_tokens: u16,
}

LM_Score :: struct {
	cand_log_prob:  f32, // log P_LM(cand | left), finite <= 0
	right_log_prob: f32, // log P_LM(right | left, cand), finite <= 0 (0 when no right context scored)
	token_count:    u16, // candidate BPE token count
	right_tokens:   u16, // uniform right-context BPE token count scored for every candidate
}

// Causal LM continuation request from `left` (used for high-certainty endings and continuation eval).
Continue_Request :: struct {
	left:          string,
	max_tokens:    int, // clamped to 1..MAX_CONTINUE_TOKENS
	stop_at_punct: bool,
	deadline:      time.Tick,
	trace:         ^Trace,
	context_range: Context_Range,
}

Continue_Token :: struct {
	piece:    [16]u8,
	len:      u8,
	log_prob: f32, // log P_LM(token | left + previous tokens), finite <= 0
}

Continue_Result :: struct {
	tokens:      [MAX_CONTINUE_TOKENS]Continue_Token,
	token_count: int,
	text:        string, // owned by caller; free via `free_continue_result`
	total_lp:    f32,
	stopped_eos: bool,
}

free_continue_result :: proc(res: ^Continue_Result, allocator := context.allocator) {
	if res == nil {
		return
	}
	if res.text != "" {
		delete(res.text, allocator)
		res.text = ""
	}
	res.token_count = 0
	res.total_lp = 0
	res.stopped_eos = false
}

Handle :: distinct rawptr

Adapter :: struct {
	name:             string,
	rank_deadline_ms: u16,
	open:             proc(dir: string, allocator: runtime.Allocator) -> (Handle, Error),
	close:            proc(h: Handle),
	info:             proc(h: Handle) -> Info,
	score:            proc(h: Handle, r: Request, cancel: ^u32, out: []Score) -> Status,
	// fits checks whether `r` (including its reading, context trimming, and every candidate)
	// fits within the open model's exact token budget using its compiled tokenizer, without
	// running inference, mutating cached state, or submitting GPU work.
	fits:             proc(h: Handle, r: Request) -> bool,
	// Optional beam candidate generator; nil when unsupported.
	// Populates up to len(out) caller-owned surfaces allocated with `allocator`.
	generate:         proc(h: Handle, r: Generate_Request, cancel: ^u32, out: []Generated_Candidate, allocator: runtime.Allocator) -> (int, Status),
	// Optional Self-LM candidate scorer for word prediction (up to MAX_PREDICT_CANDIDATES = 24); nil when unsupported.
	score_lm:         proc(h: Handle, r: LM_Request, cancel: ^u32, out: []LM_Score) -> Status,
	// Optional causal LM continuation generator from `left`; nil when unsupported.
	continue_lm:      proc(h: Handle, r: Continue_Request, cancel: ^u32, out: ^Continue_Result, allocator: runtime.Allocator) -> Status,
}

// quantize converts a log-probability into round(lp * 500) as i32.
// NaN, infinity, positive values, or values that overflow i32 return (0, false).
quantize :: proc(lp: f32) -> (i32, bool) {
	if math.is_nan(lp) || math.is_inf(lp, 0) || lp > 0 {
		return 0, false
	}
	scaled := math.round(f64(lp) * 500.0)
	if scaled < f64(min(i32)) || scaled > f64(max(i32)) {
		return 0, false
	}
	return i32(scaled), true
}

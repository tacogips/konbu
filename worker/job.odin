package worker

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import "konbu:core/request"
import "konbu:model"

// Error reports failures in worker creation, job allocation, or reload setup.
Error :: enum u8 {
	None,
	Memory,
	Thread,
	Invalid_Arg,
}

// Result_Status classifies the outcome of a completed or dropped scoring request.
// Zero is not success.
Result_Status :: enum u8 {
	Invalid,
	Scores,
	Stale,
	Cancelled,
	Deadline,
	Too_Long,
	Failed,
}

// Job_Meta identifies the owner of a request strictly by session id and generation
// (plus rank round or check batch), never by a controller pointer (design 9.2).
Job_Meta :: struct {
	session_id:      u64,
	gen:             u32,
	round:           u8,
	batch:           u16,
	allow_generate:  bool,
	live:            bool,
	has_constraints: bool,
	num_beams:       u8,
}

// Self-contained non-pointer prediction scoring parameters passed to the worker thread
// so optional high-certainty hiragana particle/ending continuation can run in the same job.
Predict_Job_Config :: struct {
	allow_ending:        bool,
	ending_min_prob:     f32,
	ending_max_tokens:   u8,
	lm_left_weight:      f32,
	lm_right_weight:     f32,
	length_norm_alpha:   f32,
	other_prior_score:   f32,
	certainty_threshold: f32,
	base_scores:         [model.MAX_PREDICT_CANDIDATES]f32,
	is_english:          [model.MAX_PREDICT_CANDIDATES]bool,
}

// Job owns deep copies of all strings and candidate slices for one scoring request,
// plus its pre-reserved Result storage so an accepted job can always be delivered
// without further allocation (design 9.2).
// Main allocates it, the slot owns it while waiting, the worker owns it while running,
// and Result returns it for main to free via `free_result`.
// Each Job is freed via `free_job` exactly once.
Job :: struct {
	allocator:              runtime.Allocator,
	ticket:                 u32,
	kind:                   request.Kind,
	meta:                   Job_Meta,
	left:                   string,
	right:                  string,
	reading:                string,
	candidates:             []string,
	deadline:               time.Tick,
	allow_self_lm_skip:     bool,
	self_lm_only:           bool,
	is_predict:             bool,
	predict_cfg:            Predict_Job_Config,
	context_range:          model.Context_Range,
	context_reserve_tokens: u16,
	_result:                ^Result,
}

// Delivery_Gate holds the shared protocol snapshot used to re-check queued results on the
// main thread just before delivery (design 9.1, 9.2). Ref-counted independently of Worker
// so queued main-queue callbacks never dereference a destroyed Worker.
@(private)
Delivery_Gate :: struct {
	allocator: runtime.Allocator,
	refs:      u32,
	mu:        sync.Mutex,
	slots:     request.Slots,
}

@(private)
make_delivery_gate :: proc(initial_slots: request.Slots, allocator: runtime.Allocator) -> (^Delivery_Gate, Error) {
	g, err := new(Delivery_Gate, allocator)
	if err != nil {
		return nil, .Memory
	}
	g.allocator = allocator
	sync.atomic_store_explicit(&g.refs, 1, .Release)
	g.slots = initial_slots
	return g, .None
}

@(private)
gate_retain :: proc(g: ^Delivery_Gate) -> ^Delivery_Gate {
	if g == nil {
		return nil
	}
	sync.atomic_add_explicit(&g.refs, 1, .Acq_Rel)
	return g
}

@(private)
gate_release :: proc(g: ^Delivery_Gate) {
	if g == nil {
		return
	}
	prev := sync.atomic_sub_explicit(&g.refs, 1, .Acq_Rel)
	if prev == 1 {
		alloc := g.allocator
		free(g, alloc)
	}
}

// Result carries the outcome of a scoring request back to the main thread.
// Ownership of `res` (including `res.job`) belongs to the recipient, which must
// call `free_result(res)` exactly once.
Result :: struct {
	ticket:          u32,
	kind:            request.Kind,
	meta:            Job_Meta,
	model_version:   u32,
	delivery:        request.Delivery,
	status:          Result_Status,
	scores:                  [model.MAX_CANDIDATES]model.Score,
	score_count:             int,
	is_predict:              bool,
	lm_scores:               [model.MAX_PREDICT_CANDIDATES]model.LM_Score,
	lm_score_count:          int,
	predict_ending_buf:      [32]u8,
	predict_ending_len:      u8,
	predict_ending_cand_idx: i8,
	generated:               [model.MAX_BEAMS]model.Generated_Candidate,
	generated_scores: [model.MAX_BEAMS]model.Score,
	generated_count:  int,
	generated_scored: bool,
	generated_status: model.Status,
	job:              ^Job,
	_allocator:      runtime.Allocator,
	_on_result:      Result_Proc,
	_sink_ctx:       rawptr,
	_gate:           ^Delivery_Gate,
	_user_on_result: Result_Proc,
}

// Result_Proc handles one delivered Result on the main thread / main queue.
// `sink_ctx` is the worker-lifetime result sink (e.g. session table), never a
// per-request controller pointer. The callback must call `free_result(res)` once.
Result_Proc :: proc(res: ^Result, sink_ctx: rawptr)

// Handoff_Proc schedules `on_result(res, sink_ctx)` onto the target thread/queue.
// When unset in Options, defaults to `dispatch_to_main_queue`.
Handoff_Proc :: proc(res: ^Result, on_result: Result_Proc, sink_ctx: rawptr)

// make_job deep-copies a borrowed model.Request into an owned heap Job.
// The returned Job is owned by the caller until passed to `free_job`.
make_job :: proc(
	kind: request.Kind,
	meta: Job_Meta,
	req: model.Request,
	allocator := context.allocator,
) -> (job: ^Job, err: Error) {
	if kind == .None || len(req.candidates) > model.MAX_CANDIDATES {
		return nil, .Invalid_Arg
	}
	building, alloc_err := new(Job, allocator)
	if alloc_err != nil {
		return nil, .Memory
	}
	building.allocator = allocator
	building.kind = kind
	building.meta = meta
	building.deadline = req.deadline
	building.allow_self_lm_skip = req.allow_self_lm_skip
	building.self_lm_only = req.self_lm_only
	building.context_range = req.context_range
	building.context_reserve_tokens = req.context_reserve_tokens

	published := false
	defer if !published {
		free_job(building)
	}

	res, res_err := new(Result, allocator)
	if res_err != nil {
		return nil, .Memory
	}
	res._allocator = allocator
	building._result = res

	if len(req.left) > 0 {
		s, cerr := strings.clone(req.left, allocator)
		if cerr != nil {
			return nil, .Memory
		}
		building.left = s
	}
	if len(req.right) > 0 {
		s, cerr := strings.clone(req.right, allocator)
		if cerr != nil {
			return nil, .Memory
		}
		building.right = s
	}
	if len(req.reading) > 0 {
		s, cerr := strings.clone(req.reading, allocator)
		if cerr != nil {
			return nil, .Memory
		}
		building.reading = s
	}
	if len(req.candidates) > 0 {
		cands, cerr := make([]string, len(req.candidates), allocator)
		if cerr != nil {
			return nil, .Memory
		}
		building.candidates = cands
		for cand, i in req.candidates {
			if len(cand) > 0 {
				s, scerr := strings.clone(cand, allocator)
				if scerr != nil {
					return nil, .Memory
				}
				building.candidates[i] = s
			}
		}
	}

	published = true
	return building, .None
}

// make_predict_job deep-copies a borrowed model.LM_Request (up to MAX_PREDICT_CANDIDATES = 24)
// into an owned heap Job for word prediction scoring on the resident worker thread.
make_predict_job :: proc(
	meta: Job_Meta,
	req: model.LM_Request,
	cfg: Predict_Job_Config,
	allocator := context.allocator,
) -> (job: ^Job, err: Error) {
	if len(req.candidates) == 0 || len(req.candidates) > model.MAX_PREDICT_CANDIDATES {
		return nil, .Invalid_Arg
	}
	building, alloc_err := new(Job, allocator)
	if alloc_err != nil {
		return nil, .Memory
	}
	building.allocator = allocator
	building.kind = .Rank
	building.meta = meta
	building.deadline = req.deadline
	building.is_predict = true
	building.predict_cfg = cfg
	building.context_range = req.context_range
	building.context_reserve_tokens = req.context_reserve_tokens

	published := false
	defer if !published {
		free_job(building)
	}

	res, res_err := new(Result, allocator)
	if res_err != nil {
		return nil, .Memory
	}
	res._allocator = allocator
	building._result = res

	if len(req.left) > 0 {
		s, cerr := strings.clone(req.left, allocator)
		if cerr != nil {
			return nil, .Memory
		}
		building.left = s
	}
	if len(req.right) > 0 {
		s, cerr := strings.clone(req.right, allocator)
		if cerr != nil {
			return nil, .Memory
		}
		building.right = s
	}
	cands, cerr := make([]string, len(req.candidates), allocator)
	if cerr != nil {
		return nil, .Memory
	}
	building.candidates = cands
	for cand, i in req.candidates {
		if len(cand) > 0 {
			s, scerr := strings.clone(cand, allocator)
			if scerr != nil {
				return nil, .Memory
			}
			building.candidates[i] = s
		}
	}

	published = true
	return building, .None
}

// free_job releases a Job and all strings it owns. Safe on nil or partially initialized Jobs.
free_job :: proc(job: ^Job) {
	if job == nil {
		return
	}
	alloc := job.allocator
	if job._result != nil {
		res := job._result
		job._result = nil
		free(res, res._allocator)
	}
	if len(job.left) > 0 {
		delete(job.left, alloc)
	}
	if len(job.right) > 0 {
		delete(job.right, alloc)
	}
	if len(job.reading) > 0 {
		delete(job.reading, alloc)
	}
	if job.candidates != nil {
		for cand in job.candidates {
			if len(cand) > 0 {
				delete(cand, alloc)
			}
		}
		delete(job.candidates, alloc)
	}
	free(job, alloc)
}

// free_result releases a Result and its attached Job. Safe on nil.
free_result :: proc(res: ^Result) {
	if res == nil {
		return
	}
	alloc := res._allocator
	if res.generated_count > 0 {
		n := min(res.generated_count, model.MAX_BEAMS)
		model.free_generated_candidates(res.generated[:n], alloc)
		res.generated_count = 0
	}
	if res._gate != nil {
		g := res._gate
		res._gate = nil
		gate_release(g)
	}
	if res.job != nil {
		free_job(res.job)
		res.job = nil
	}
	free(res, alloc)
}

// result_scores returns the valid score slice borrowed from `res` (empty unless `res.delivery == .Scores`).
// Valid until `free_result(res)` is called.
result_scores :: proc(res: ^Result) -> []model.Score {
	if res == nil || res.score_count <= 0 || res.score_count > model.MAX_CANDIDATES {
		return nil
	}
	return res.scores[:res.score_count]
}

// result_lm_scores returns the Self-LM prediction score slice borrowed from `res`
// (empty unless `res.is_predict && res.delivery == .Scores`). Valid until `free_result(res)`.
result_lm_scores :: proc(res: ^Result) -> []model.LM_Score {
	if res == nil || !res.is_predict || res.lm_score_count <= 0 || res.lm_score_count > model.MAX_PREDICT_CANDIDATES {
		return nil
	}
	return res.lm_scores[:res.lm_score_count]
}

// result_predict_ending returns the optional high-certainty hiragana particle/ending attached
// to `cand_idx` during a prediction job, or ("", -1) if none. Valid until `free_result(res)`.
result_predict_ending :: proc(res: ^Result) -> (ending: string, cand_idx: int) {
	if res == nil || !res.is_predict || res.predict_ending_len == 0 || res.predict_ending_cand_idx < 0 {
		return "", -1
	}
	n := min(int(res.predict_ending_len), len(res.predict_ending_buf))
	return string(res.predict_ending_buf[:n]), int(res.predict_ending_cand_idx)
}

// result_generated returns generated candidates borrowed from `res` (empty unless `res.delivery == .Scores`).
// Valid until `free_result(res)` is called.
result_generated :: proc(res: ^Result) -> []model.Generated_Candidate {
	if res == nil || res.generated_count <= 0 || res.generated_count > model.MAX_BEAMS {
		return nil
	}
	return res.generated[:res.generated_count]
}

// result_generated_scores returns model scores 1-to-1 with `result_generated(res)` when
// verified generated candidates were scored on the worker thread (empty otherwise).
result_generated_scores :: proc(res: ^Result) -> []model.Score {
	if res == nil || !res.generated_scored || res.generated_count <= 0 || res.generated_count > model.MAX_BEAMS {
		return nil
	}
	return res.generated_scores[:res.generated_count]
}

// prepare_result populates the Result pre-reserved inside `job` and transfers ownership
// of both `res` and `job` to the returned `^Result`. Never allocates.
@(private)
prepare_result :: proc(
	job: ^Job,
	delivery: request.Delivery,
	status: Result_Status,
	scores: []model.Score,
	model_version: u32 = 0,
) -> ^Result {
	if job == nil || job._result == nil {
		return nil
	}
	res := job._result
	job._result = nil
	alloc := res._allocator
	res^ = Result{
		ticket                  = job.ticket,
		kind                    = job.kind,
		meta                    = job.meta,
		model_version           = model_version,
		delivery                = delivery,
		status                  = status,
		is_predict              = job.is_predict,
		predict_ending_cand_idx = -1,
		job                     = job,
		_allocator              = alloc,
	}
	if delivery == .Scores && len(scores) > 0 {
		n := min(len(scores), model.MAX_CANDIDATES)
		copy(res.scores[:n], scores[:n])
		res.score_count = n
	}
	return res
}

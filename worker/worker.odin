package worker

import "base:runtime"
import "core:math"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/request"
import "konbu:model"

DEFAULT_RANK_DEADLINE_MS :: u16(60)
CHECK_BATCH_DEADLINE_MS  :: u16(500)

// Model_Config selects an adapter and its model directory.
// Leaving `adapter.open == nil` represents model "none" (close active adapter and enter Off).
// `rank_deadline_ms` optionally overrides `adapter.rank_deadline_ms` when non-zero.
Model_Config :: struct {
	adapter:          model.Adapter,
	dir:              string,
	rank_deadline_ms: u16,
}

// Generate_Gate_Decision is returned by `Generate_Gate_Proc` after Pass-1 scoring
// to decide whether candidate generation runs, how many beams to decode, and which
// speculative draft surface to hint (delegating to `core/rank` via the host).
Generate_Gate_Decision :: struct {
	run:           bool,
	num_beams:     int,
	draft_surface: string, // borrowed from `candidates` or empty
}

// Generate_Gate_Proc decides whether a completed Pass-1 Rank job should proceed to
// `core/request.begin_generate` + `adapter.generate`. Must be pure / thread-safe.
Generate_Gate_Proc :: proc(
	user: rawptr,
	meta: Job_Meta,
	candidates: []string,
	scores: []model.Score,
	deadline: time.Tick,
	has_generator: bool,
) -> Generate_Gate_Decision

// Verify_Generated_Proc filters generated candidates (deduplicating against Pass-1
// candidates and verifying readings via `engine.verify_reading`), writing surviving
// indices into `out_indices` and returning the kept count. Must be thread-safe.
Verify_Generated_Proc :: proc(
	user: rawptr,
	reading: string,
	existing_surfaces: []string,
	gen_cands: []model.Generated_Candidate,
	out_indices: []int,
) -> int

// Options configures a Worker created by `start`.
Options :: struct {
	initial:              Model_Config,
	on_result:            Result_Proc,
	sink_ctx:             rawptr, // worker-lifetime handler context (never a controller pointer)
	handoff:              Handoff_Proc,
	generate_gate:        Generate_Gate_Proc,
	generate_gate_ctx:    rawptr,
	verify_generated:     Verify_Generated_Proc,
	verify_generated_ctx: rawptr,
	allocator:            runtime.Allocator,
}

// Snapshot is a race-free value copy of the worker's protocol state and loaded model info.
Snapshot :: struct {
	model_state:      request.Model,
	want:             u32,
	have:             u32,
	fails:            u8,
	waiting:          u32,
	running:          u32,
	latest:           u32,
	stopping:         bool,
	last_open_error:       model.Error,
	rank_deadline_ms:      u16,
	want_rank_deadline_ms: u16,
	max_tokens:            int,
	weights_bytes:    i64,
	model_name_buf:   [64]u8,
	model_name_len:   int,
	backend_buf:      [32]u8,
	backend_len:      int,
}

// snapshot_model_name returns the model name slice borrowed from `s`.
snapshot_model_name :: proc(s: ^Snapshot) -> string {
	if s == nil || s.model_name_len <= 0 {
		return ""
	}
	n := min(s.model_name_len, len(s.model_name_buf))
	return string(s.model_name_buf[:n])
}

// snapshot_backend returns the backend name slice borrowed from `s`.
snapshot_backend :: proc(s: ^Snapshot) -> string {
	if s == nil || s.backend_len <= 0 {
		return ""
	}
	n := min(s.backend_len, len(s.backend_buf))
	return string(s.backend_buf[:n])
}

@(private = "file")
desired_rank_deadline_ms :: proc(cfg: Model_Config) -> u16 {
	if cfg.adapter.open == nil {
		return 0
	}
	if cfg.rank_deadline_ms != 0 {
		return cfg.rank_deadline_ms
	}
	return cfg.adapter.rank_deadline_ms
}

@(private = "file")
Open_Spec :: struct {
	allocator:                runtime.Allocator,
	adapter:                  model.Adapter,
	dir:                      string,
	expected_rank_deadline_ms: u16,
}

@(private = "file")
make_open_spec :: proc(cfg: Model_Config, allocator: runtime.Allocator) -> (^Open_Spec, Error) {
	spec, err := new(Open_Spec, allocator)
	if err != nil {
		return nil, .Memory
	}
	spec.allocator = allocator
	spec.adapter = cfg.adapter
	spec.expected_rank_deadline_ms = desired_rank_deadline_ms(cfg)
	if len(cfg.dir) > 0 {
		dir_copy, cerr := strings.clone(cfg.dir, allocator)
		if cerr != nil {
			free(spec, allocator)
			return nil, .Memory
		}
		spec.dir = dir_copy
	}
	return spec, .None
}

@(private = "file")
free_open_spec :: proc(spec: ^Open_Spec) {
	if spec == nil {
		return
	}
	alloc := spec.allocator
	if len(spec.dir) > 0 {
		delete(spec.dir, alloc)
	}
	free(spec, alloc)
}

@(private)
Thread_Spawner :: proc(w: ^Worker) -> ^thread.Thread

// Worker owns one resident model thread over core/request.Slots (design 9).
// Always heap-allocated via `start` so its address never moves while the worker thread runs.
Worker :: struct {
	// Immutable after start; read-only until destroy after thread join.
	allocator:            runtime.Allocator,
	on_result:            Result_Proc,
	sink_ctx:             rawptr,
	handoff:              Handoff_Proc,
	generate_gate:        Generate_Gate_Proc,
	generate_gate_ctx:    rawptr,
	verify_generated:     Verify_Generated_Proc,
	verify_generated_ctx: rawptr,
	gate:                 ^Delivery_Gate,

	// Main-thread owned handle; joined and cleared in `stop`.
	th: ^thread.Thread,

	// Separate atomic cancellation flag read by adapter.score with acquire order (design 9.2).
	// Updated with release order under `mu` whenever a transition sets `slots.cancel` or `take` clears it.
	cancel: u32,

	// Mutex-protected protocol and hand-off state.
	mu:                sync.Mutex,
	cond:              sync.Cond,
	state_cond:        sync.Cond,
	slots:             request.Slots,
	next_ticket:       u32,
	waiting_job:       ^Job,
	want_spec:         ^Open_Spec,
	stopped_jobs:      [2]^Job,
	stopped_job_count: int,
	last_open_error:   model.Error,
	info_name_buf:     [64]u8,
	info_name_len:     int,
	info_backend_buf:  [32]u8,
	info_backend_len:  int,
	info_max_tokens:       int,
	info_weights_bytes:    i64,
	info_rank_deadline_ms: u16,
	want_rank_deadline_ms: u16,

	// Worker-thread-only state; never accessed by the calling thread while running.
	active_adapter: model.Adapter,
	active_handle:  model.Handle,
	active_info:    model.Info,
}

@(private = "file")
default_thread_spawner :: proc(w: ^Worker) -> ^thread.Thread {
	// lifetime: `w` is heap-allocated and joined in `stop` before `destroy` frees it.
	th := thread.create_and_start_with_poly_data(w, worker_main)
	if th == nil {
		return nil
	}
	return th
}

// start allocates a Worker and launches its resident thread.
// If `opts.initial.adapter.open != nil`, the worker opens that model on its own thread
// as its first task without blocking `start`.
start :: proc(opts: Options) -> (w: ^Worker, err: Error) {
	return start_with_spawner(opts, default_thread_spawner)
}

@(private)
start_with_spawner :: proc(opts: Options, spawner: Thread_Spawner) -> (w: ^Worker, err: Error) {
	if spawner == nil {
		return nil, .Invalid_Arg
	}
	alloc := opts.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	building, alloc_err := new(Worker, alloc)
	if alloc_err != nil {
		return nil, .Memory
	}
	building.allocator = alloc
	building.on_result = opts.on_result
	building.sink_ctx = opts.sink_ctx
	building.handoff = opts.handoff if opts.handoff != nil else dispatch_to_main_queue
	building.generate_gate = opts.generate_gate
	building.generate_gate_ctx = opts.generate_gate_ctx
	building.verify_generated = opts.verify_generated
	building.verify_generated_ctx = opts.verify_generated_ctx

	published := false
	defer if !published {
		gate_release(building.gate)
		building.gate = nil
		free_open_spec(building.want_spec)
		building.want_spec = nil
		free(building, alloc)
	}

	if opts.initial.adapter.open != nil {
		spec, spec_err := make_open_spec(opts.initial, alloc)
		if spec_err != .None {
			return nil, spec_err
		}
		building.want_spec = spec
		building.want_rank_deadline_ms = spec.expected_rank_deadline_ms
		building.slots = request.Slots{
			model = .Loading,
			want  = 1,
			have  = 0,
		}
	} else {
		building.want_rank_deadline_ms = 0
		building.slots = request.Slots{
			model = .Off,
			want  = 0,
			have  = 0,
		}
	}

	gate, gate_err := make_delivery_gate(building.slots, alloc)
	if gate_err != .None {
		return nil, gate_err
	}
	building.gate = gate

	th := spawner(building)
	if th == nil {
		return nil, .Thread
	}
	building.th = th
	published = true
	return building, .None
}

// publish copies `req` into an owned Job and publishes it to the worker slot.
// Never blocks on model loading or inference. Replaces any waiting job (freeing it)
// and marks a running job for cancellation. Returns (0, false) if refused or on OOM.
publish :: proc(
	w: ^Worker,
	kind: request.Kind,
	meta: Job_Meta,
	req: model.Request,
) -> (ticket: u32, ok: bool) {
	if w == nil || kind == .None || len(req.candidates) > model.MAX_CANDIDATES {
		return 0, false
	}

	// Copy request data outside the mutex so allocation never happens under the lock (design 9.2).
	job, job_err := make_job(kind, meta, req, w.allocator)
	if job_err != .None {
		return 0, false
	}

	replaced_job: ^Job = nil
	queued := false
	assigned_ticket: u32 = 0

	sync.mutex_lock(&w.mu)
	if w.next_ticket < max(u32) {
		cand_ticket := w.next_ticket + 1
		pub := request.publish(&w.slots, cand_ticket, kind)
		if pub.outcome == .Queued {
			w.next_ticket = cand_ticket
			assigned_ticket = cand_ticket
			job.ticket = cand_ticket
			if pub.replaced != 0 {
				replaced_job = w.waiting_job
			}
			w.waiting_job = job
			if w.slots.cancel {
				sync.atomic_store_explicit(&w.cancel, 1, .Release)
			}
			sync_gate_locked(w)
			queued = true
		}
	}
	sync.mutex_unlock(&w.mu)

	if !queued {
		free_job(job)
		return 0, false
	}

	if replaced_job != nil {
		free_job(replaced_job)
	}
	sync.cond_signal(&w.cond)
	return assigned_ticket, true
}

// publish_predict copies `req` (up to MAX_PREDICT_CANDIDATES = 24) into an owned Job and publishes
// it to the worker slot under `.Rank` (same single-slot cancellation/freshness protocol as `publish`).
// Never blocks on model loading or inference. Returns (0, false) if refused or on OOM.
publish_predict :: proc(
	w: ^Worker,
	meta: Job_Meta,
	req: model.LM_Request,
	cfg: Predict_Job_Config,
) -> (ticket: u32, ok: bool) {
	if w == nil || len(req.candidates) == 0 || len(req.candidates) > model.MAX_PREDICT_CANDIDATES {
		return 0, false
	}

	job, job_err := make_predict_job(meta, req, cfg, w.allocator)
	if job_err != .None {
		return 0, false
	}

	replaced_job: ^Job = nil
	queued := false
	assigned_ticket: u32 = 0

	sync.mutex_lock(&w.mu)
	if w.next_ticket < max(u32) {
		cand_ticket := w.next_ticket + 1
		pub := request.publish(&w.slots, cand_ticket, .Rank)
		if pub.outcome == .Queued {
			w.next_ticket = cand_ticket
			assigned_ticket = cand_ticket
			job.ticket = cand_ticket
			if pub.replaced != 0 {
				replaced_job = w.waiting_job
			}
			w.waiting_job = job
			if w.slots.cancel {
				sync.atomic_store_explicit(&w.cancel, 1, .Release)
			}
			sync_gate_locked(w)
			queued = true
		}
	}
	sync.mutex_unlock(&w.mu)

	if !queued {
		free_job(job)
		return 0, false
	}

	if replaced_job != nil {
		free_job(replaced_job)
	}
	sync.cond_signal(&w.cond)
	return assigned_ticket, true
}

// invalidate cancels a specific live ticket (waiting or latest running).
// Returns immediately without waiting for the worker thread.
invalidate :: proc(w: ^Worker, ticket: u32) -> bool {
	if w == nil || ticket == 0 {
		return false
	}
	inv_job: ^Job = nil

	sync.mutex_lock(&w.mu)
	was_waiting := w.slots.waiting == ticket
	ok := request.invalidate(&w.slots, ticket)
	if ok && was_waiting {
		inv_job = w.waiting_job
		w.waiting_job = nil
	}
	if w.slots.cancel {
		sync.atomic_store_explicit(&w.cancel, 1, .Release)
	}
	sync_gate_locked(w)
	sync.mutex_unlock(&w.mu)

	if inv_job != nil {
		free_job(inv_job)
	}
	return ok
}

// reload schedules a model configuration change on the worker thread and returns at once,
// even while a request runs or another model is opening (design 9.1).
// Any waiting request dropped by reload is delivered immediately on the calling thread as Cancelled.
reload :: proc(w: ^Worker, cfg: Model_Config) -> Error {
	if w == nil {
		return .Invalid_Arg
	}
	spec, spec_err := make_open_spec(cfg, w.allocator)
	if spec_err != .None {
		return spec_err
	}

	old_spec: ^Open_Spec = nil
	dropped_job: ^Job = nil
	accepted := false

	sync.mutex_lock(&w.mu)
	if !w.slots.stopping && w.slots.want < request.MAX_WANT {
		old_spec = w.want_spec
		w.want_spec = spec
		w.want_rank_deadline_ms = spec.expected_rank_deadline_ms
		dropped_ticket := request.reload(&w.slots)
		if dropped_ticket != 0 {
			dropped_job = w.waiting_job
			w.waiting_job = nil
		}
		if w.slots.cancel {
			sync.atomic_store_explicit(&w.cancel, 1, .Release)
		}
		sync_gate_locked(w)
		accepted = true
	}
	sync.mutex_unlock(&w.mu)

	if !accepted {
		free_open_spec(spec)
		return .None
	}

	free_open_spec(old_spec)
	sync.cond_signal(&w.cond)

	if dropped_job != nil {
		res := prepare_result(dropped_job, .Status, .Cancelled, nil)
		if res == nil {
			free_job(dropped_job)
		} else if w.on_result != nil {
			w.on_result(res, w.sink_ctx)
		} else {
			free_result(res)
		}
	}
	return .None
}

// stop shuts down the worker in design 9.2 order: stop transition, wake, join,
// close active adapter (on worker before exit), free slots and dropped jobs.
// Safe to call multiple times or on nil.
stop :: proc(w: ^Worker) {
	if w == nil {
		return
	}
	dropped_job: ^Job = nil

	sync.mutex_lock(&w.mu)
	dropped_ticket := request.stop(&w.slots)
	if dropped_ticket != 0 {
		dropped_job = w.waiting_job
		w.waiting_job = nil
	}
	if w.slots.cancel {
		sync.atomic_store_explicit(&w.cancel, 1, .Release)
	}
	sync_gate_locked(w)
	sync.cond_broadcast(&w.state_cond)
	sync.mutex_unlock(&w.mu)

	if dropped_job != nil {
		free_job(dropped_job)
	}

	sync.cond_broadcast(&w.cond)
	if w.th != nil {
		thread.destroy(w.th)
		w.th = nil
	}

	// Worker thread has exited; release any remaining jobs and unconsumed open spec.
	for i in 0 ..< w.stopped_job_count {
		free_job(w.stopped_jobs[i])
		w.stopped_jobs[i] = nil
	}
	w.stopped_job_count = 0
	if w.waiting_job != nil {
		free_job(w.waiting_job)
		w.waiting_job = nil
	}
	free_open_spec(w.want_spec)
	w.want_spec = nil
}

// destroy stops the worker thread and frees the Worker struct. Safe on nil.
destroy :: proc(w: ^Worker) {
	if w == nil {
		return
	}
	stop(w)
	gate_release(w.gate)
	w.gate = nil
	alloc := w.allocator
	free(w, alloc)
}

// snapshot returns a consistent value copy of the worker's state and loaded model info.
snapshot :: proc(w: ^Worker) -> Snapshot {
	if w == nil {
		return Snapshot{}
	}
	sync.mutex_lock(&w.mu)
	s := make_snapshot_locked(w)
	sync.mutex_unlock(&w.mu)
	return s
}

// rank_deadline_ms returns the active request rank deadline (design 8.2, 9.1):
// while a model change or initial open is in progress, it returns the desired
// model's budget immediately; once Ready, it returns the loaded adapter's budget.
rank_deadline_ms :: proc(w: ^Worker) -> u16 {
	if w == nil {
		return DEFAULT_RANK_DEADLINE_MS
	}
	sync.mutex_lock(&w.mu)
	ms: u16 = 0
	if w.slots.model == .Loading || w.slots.want != w.slots.have {
		ms = w.want_rank_deadline_ms
	} else if w.slots.model == .Ready {
		ms = w.info_rank_deadline_ms if w.info_rank_deadline_ms != 0 else w.want_rank_deadline_ms
	}
	sync.mutex_unlock(&w.mu)
	if ms == 0 {
		return DEFAULT_RANK_DEADLINE_MS
	}
	return ms
}

// wait_for_have waits until `slots.have >= version` or `slots.stopping` or `timeout` elapses.
// Returns the resulting snapshot and true if the condition was reached before timeout.
wait_for_have :: proc(w: ^Worker, version: u32, timeout: time.Duration) -> (Snapshot, bool) {
	if w == nil {
		return Snapshot{}, false
	}
	deadline := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&w.mu)
	defer sync.mutex_unlock(&w.mu)

	for w.slots.have < version && !w.slots.stopping {
		rem := time.tick_diff(time.tick_now(), deadline)
		if rem <= 0 {
			return make_snapshot_locked(w), false
		}
		_ = sync.cond_wait_with_timeout(&w.state_cond, &w.mu, rem)
	}
	return make_snapshot_locked(w), w.slots.have >= version
}

@(private = "file")
make_snapshot_locked :: proc(w: ^Worker) -> Snapshot {
	s := Snapshot{
		model_state      = w.slots.model,
		want             = w.slots.want,
		have             = w.slots.have,
		fails            = w.slots.fails,
		waiting          = w.slots.waiting,
		running          = w.slots.running,
		latest           = w.slots.latest,
		stopping         = w.slots.stopping,
		last_open_error       = w.last_open_error,
		rank_deadline_ms      = w.info_rank_deadline_ms,
		want_rank_deadline_ms = w.want_rank_deadline_ms,
		max_tokens            = w.info_max_tokens,
		weights_bytes    = w.info_weights_bytes,
		model_name_len   = w.info_name_len,
		backend_len      = w.info_backend_len,
	}
	if s.model_name_len > 0 {
		copy(s.model_name_buf[:s.model_name_len], w.info_name_buf[:s.model_name_len])
	}
	if s.backend_len > 0 {
		copy(s.backend_buf[:s.backend_len], w.info_backend_buf[:s.backend_len])
	}
	return s
}

@(private = "file")
store_info_locked :: proc(w: ^Worker, info: model.Info) {
	w.info_max_tokens = info.max_tokens
	w.info_weights_bytes = info.weights_bytes
	w.info_rank_deadline_ms = info.rank_deadline_ms

	n_name := min(len(info.name), len(w.info_name_buf))
	w.info_name_len = n_name
	if n_name > 0 {
		copy(w.info_name_buf[:n_name], transmute([]u8)info.name[:n_name])
	}
	n_back := min(len(info.backend), len(w.info_backend_buf))
	w.info_backend_len = n_back
	if n_back > 0 {
		copy(w.info_backend_buf[:n_back], transmute([]u8)info.backend[:n_back])
	}
}

@(private = "file")
clear_info_locked :: proc(w: ^Worker) {
	w.info_max_tokens = 0
	w.info_weights_bytes = 0
	w.info_rank_deadline_ms = 0
	w.info_name_len = 0
	w.info_backend_len = 0
}

@(private = "file")
record_stopped_job_locked :: proc(w: ^Worker, job: ^Job) {
	if job == nil {
		return
	}
	if w.stopped_job_count < len(w.stopped_jobs) {
		w.stopped_jobs[w.stopped_job_count] = job
		w.stopped_job_count += 1
	}
}

@(private = "file")
close_active_adapter :: proc(w: ^Worker) {
	if w.active_handle != nil {
		if w.active_adapter.close != nil {
			w.active_adapter.close(w.active_handle)
		}
		w.active_handle = nil
		w.active_adapter = {}
		w.active_info = {}
	}
}

@(private = "file")
deadline_passed :: proc(deadline: time.Tick) -> bool {
	if deadline._nsec == 0 {
		return false
	}
	return time.tick_diff(time.tick_now(), deadline) <= 0
}

@(private = "file")
sync_gate_locked :: proc(w: ^Worker) {
	if w == nil || w.gate == nil {
		return
	}
	sync.mutex_lock(&w.gate.mu)
	w.gate.slots = w.slots
	sync.mutex_unlock(&w.gate.mu)
}

@(private = "file")
gated_on_result :: proc(res: ^Result, sink_ctx: rawptr) {
	if res == nil {
		return
	}
	gate := res._gate
	res._gate = nil
	user_cb := res._user_on_result
	res._user_on_result = nil

	if gate != nil {
		sync.mutex_lock(&gate.mu)
		slots := gate.slots
		sync.mutex_unlock(&gate.mu)
		gate_release(gate)

		if slots.stopping {
			free_result(res)
			return
		}

		expired := res.job != nil && deadline_passed(res.job.deadline)
		final_del := request.deliver(&slots, res.ticket, res.model_version, res.delivery, expired)
		switch final_del {
		case .Drop:
			res.delivery = .Drop
			res.status = .Stale
			res.score_count = 0
			res.lm_score_count = 0
			res.predict_ending_len = 0
			res.predict_ending_cand_idx = -1
			if res.generated_count > 0 {
				n := min(res.generated_count, model.MAX_BEAMS)
				model.free_generated_candidates(res.generated[:n], res._allocator)
				res.generated_count = 0
			}
			res.generated_scored = false
		case .Status:
			res.delivery = .Status
			res.score_count = 0
			res.lm_score_count = 0
			res.predict_ending_len = 0
			res.predict_ending_cand_idx = -1
			if res.generated_count > 0 {
				n := min(res.generated_count, model.MAX_BEAMS)
				model.free_generated_candidates(res.generated[:n], res._allocator)
				res.generated_count = 0
			}
			res.generated_scored = false
			obsolete_model := (slots.model != .Ready || slots.have != slots.want || res.model_version != slots.want)
			if res.status == .Scores {
				res.status = .Cancelled if obsolete_model else .Deadline
			} else if res.status == .Too_Long && obsolete_model {
				res.status = .Cancelled
			}
		case .Scores:
			// Still valid at the main-thread delivery boundary.
		}
	}

	if user_cb != nil {
		user_cb(res, sink_ctx)
	} else {
		free_result(res)
	}
}

@(private = "file")
deliver_result :: proc(w: ^Worker, res: ^Result) {
	if res == nil {
		return
	}
	if w.on_result == nil {
		free_result(res)
		return
	}
	res._gate = gate_retain(w.gate)
	res._user_on_result = w.on_result
	w.handoff(res, gated_on_result, w.sink_ctx)
}

@(private = "file")
handle_open :: proc(w: ^Worker, open_ver: u32, spec: ^Open_Spec) {
	// Always close the old adapter BEFORE opening the new one so two models
	// are never resident in memory simultaneously (design 9.1).
	close_active_adapter(w)

	is_none := spec == nil || spec.adapter.open == nil
	open_ok := false
	open_err := model.Error.None
	new_info := model.Info{}

	if !is_none {
		h, err := spec.adapter.open(spec.dir, w.allocator)
		open_err = err
		if err == .None && h != nil {
			if spec.adapter.info != nil {
				new_info = spec.adapter.info(h)
			}
			if spec.expected_rank_deadline_ms != 0 && new_info.rank_deadline_ms != spec.expected_rank_deadline_ms {
				if spec.adapter.close != nil {
					spec.adapter.close(h)
				}
				open_ok = false
				open_err = .Wrong_Model
				new_info = {}
			} else {
				open_ok = true
				w.active_handle = h
				w.active_adapter = spec.adapter
				w.active_info = new_info
			}
		}
	}
	free_open_spec(spec)

	dropped_job: ^Job = nil
	is_stopping := false

	sync.mutex_lock(&w.mu)
	dropped_ticket := request.opened(&w.slots, open_ver, open_ok)
	w.last_open_error = open_err
	if open_ok && w.slots.model == .Ready {
		store_info_locked(w, new_info)
	} else {
		clear_info_locked(w)
	}
	if dropped_ticket != 0 {
		dropped_job = w.waiting_job
		w.waiting_job = nil
	}
	is_stopping = w.slots.stopping
	if is_stopping && dropped_job != nil {
		record_stopped_job_locked(w, dropped_job)
	}
	sync_gate_locked(w)
	sync.cond_broadcast(&w.state_cond)
	sync.mutex_unlock(&w.mu)

	if !is_stopping && dropped_job != nil {
		st: Result_Status = .Cancelled if is_none else .Failed
		res := prepare_result(dropped_job, .Status, st, nil, open_ver)
		if res == nil {
			free_job(dropped_job)
		} else {
			deliver_result(w, res)
		}
	}
}

@(private = "file")
is_hiragana_ending_piece :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for r in s {
		if !((r >= 0x3041 && r <= 0x3096) || r == 0x30FC) {
			return false
		}
	}
	return true
}

@(private = "file")
handle_predict_score :: proc(w: ^Worker, run_job: ^Job, run_ver: u32) {
	lm_out: [model.MAX_PREDICT_CANDIDATES]model.LM_Score
	n_cands := len(run_job.candidates) if run_job != nil else 0
	mstatus: model.Status = .Failed
	ending_buf: [32]u8
	ending_len := 0
	ending_cand_idx := -1

	if run_job != nil && n_cands > 0 && n_cands <= model.MAX_PREDICT_CANDIDATES {
		if sync.atomic_load_explicit(&w.cancel, .Acquire) != 0 {
			mstatus = .Cancelled
		} else if deadline_passed(run_job.deadline) {
			mstatus = .Deadline
		} else if w.active_handle == nil || w.active_adapter.score_lm == nil {
			mstatus = .Cancelled
		} else {
			lreq := model.LM_Request{
				left                   = run_job.left,
				right                  = run_job.right,
				candidates             = run_job.candidates,
				deadline               = run_job.deadline,
				context_range          = run_job.context_range,
				context_reserve_tokens = run_job.context_reserve_tokens,
			}
			mstatus = w.active_adapter.score_lm(w.active_handle, lreq, &w.cancel, lm_out[:n_cands])
		}
	}

	if mstatus == .Invalid {
		mstatus = .Failed
	} else if mstatus == .Done {
		if deadline_passed(run_job.deadline) {
			mstatus = .Deadline
		} else {
			for i in 0 ..< n_cands {
				if math.is_nan(lm_out[i].cand_log_prob) || math.is_inf(lm_out[i].cand_log_prob, 0) || lm_out[i].cand_log_prob > 0 ||
				   math.is_nan(lm_out[i].right_log_prob) || math.is_inf(lm_out[i].right_log_prob, 0) || lm_out[i].right_log_prob > 0 {
					mstatus = .Failed
					break
				}
			}
		}
	}

	// Optional high-certainty hiragana particle/ending attachment when top-1 passes threshold and right is empty.
	cfg := run_job.predict_cfg
	if mstatus == .Done && cfg.allow_ending && len(run_job.right) == 0 &&
	   w.active_adapter.continue_lm != nil && w.active_handle != nil &&
	   sync.atomic_load_explicit(&w.cancel, .Acquire) == 0 && !deadline_passed(run_job.deadline) {
		scores: [model.MAX_PREDICT_CANDIDATES]f32
		best_idx := 0
		max_s := f32(0)
		for i in 0 ..< n_cands {
			left_lp := lm_out[i].cand_log_prob
			if cfg.length_norm_alpha > 0 && lm_out[i].token_count > 1 {
				left_lp /= f32(math.pow(f64(lm_out[i].token_count), f64(cfg.length_norm_alpha)))
			}
			sc := cfg.base_scores[i] + cfg.lm_left_weight * left_lp + cfg.lm_right_weight * lm_out[i].right_log_prob
			scores[i] = sc
			if i == 0 || sc > scores[best_idx] {
				best_idx = i
			}
			if i == 0 || sc > max_s {
				max_s = sc
			}
		}
		has_other := !math.is_nan(cfg.other_prior_score) && !math.is_inf(cfg.other_prior_score, 0)
		if has_other && cfg.other_prior_score > max_s {
			max_s = cfg.other_prior_score
		}
		denom := f64(0)
		if has_other {
			denom += math.exp(f64(cfg.other_prior_score - max_s))
		}
		for i in 0 ..< n_cands {
			denom += math.exp(f64(scores[i] - max_s))
		}
		top1_cert := f32(0)
		if denom > 0 && !math.is_nan(denom) && !math.is_inf(denom, 0) {
			top1_cert = f32(clamp(math.exp(f64(scores[best_idx] - max_s)) / denom, 0.0, 1.0))
		}
		if top1_cert >= cfg.certainty_threshold && !cfg.is_english[best_idx] {
			ext_left_buf: [1024]u8
			l_tail := run_job.left
			if len(l_tail) > 700 {
				cut := len(l_tail) - 700
				for cut < len(l_tail) && (l_tail[cut] & 0xC0) == 0x80 {
					cut += 1
				}
				l_tail = l_tail[cut:]
			}
			top_surf := run_job.candidates[best_idx]
			if len(l_tail) + len(top_surf) <= len(ext_left_buf) {
				copy(ext_left_buf[:len(l_tail)], transmute([]u8)l_tail)
				copy(ext_left_buf[len(l_tail) : len(l_tail) + len(top_surf)], transmute([]u8)top_surf)
				ext_left := string(ext_left_buf[:len(l_tail) + len(top_surf)])

				max_t := clamp(int(cfg.ending_max_tokens) if cfg.ending_max_tokens > 0 else 2, 1, 4)
				cres: model.Continue_Result
				cst := w.active_adapter.continue_lm(w.active_handle, model.Continue_Request{
					left          = ext_left,
					max_tokens    = max_t,
					stop_at_punct = true,
					deadline      = run_job.deadline,
					context_range = run_job.context_range,
				}, &w.cancel, &cres, w.allocator)
				defer model.free_continue_result(&cres, w.allocator)

				if cst == .Done && cres.token_count > 0 && !deadline_passed(run_job.deadline) {
					min_lp := f32(math.ln(f64(clamp(cfg.ending_min_prob, 0.01, 0.999))))
					runes_added := 0
					for ti in 0 ..< cres.token_count {
						tk := cres.tokens[ti]
						if tk.log_prob < min_lp || tk.len == 0 {
							break
						}
						piece := string(tk.piece[:tk.len])
						if !is_hiragana_ending_piece(piece) {
							break
						}
						rc := utf8.rune_count_in_string(piece)
						if runes_added + rc > 3 || ending_len + len(piece) > len(ending_buf) {
							break
						}
						copy(ending_buf[ending_len : ending_len + len(piece)], transmute([]u8)piece)
						ending_len += len(piece)
						runes_added += rc
					}
					if ending_len > 0 {
						ending_cand_idx = best_idx
					}
				}
			}
		}
	}

	fs: request.Finish_Status
	switch mstatus {
	case .Done:
		fs = .Done
	case .Cancelled:
		fs = .Cancelled
	case .Deadline:
		fs = .Deadline
	case .Failed, .Invalid:
		fs = .Failed
	}

	dropped_job: ^Job = nil
	is_stopping := false

	sync.mutex_lock(&w.mu)
	fin := request.finish(&w.slots, fs)
	if fin.dropped != 0 {
		dropped_job = w.waiting_job
		w.waiting_job = nil
	}
	is_stopping = w.slots.stopping
	if is_stopping {
		record_stopped_job_locked(w, run_job)
		record_stopped_job_locked(w, dropped_job)
	}
	sync_gate_locked(w)
	sync.cond_broadcast(&w.state_cond)
	sync.mutex_unlock(&w.mu)

	if is_stopping {
		return
	}

	res_status: Result_Status
	switch fin.delivery {
	case .Scores:
		res_status = .Scores
	case .Drop:
		res_status = .Stale
	case .Status:
		switch mstatus {
		case .Deadline:
			res_status = .Deadline
		case .Failed, .Invalid:
			res_status = .Failed
		case .Cancelled, .Done:
			res_status = .Cancelled
		}
	}

	res := prepare_result(run_job, fin.delivery, res_status, nil, run_ver)
	if res == nil {
		free_job(run_job)
	} else {
		if fin.delivery == .Scores && n_cands > 0 {
			copy(res.lm_scores[:n_cands], lm_out[:n_cands])
			res.lm_score_count = n_cands
			if ending_len > 0 && ending_cand_idx >= 0 {
				copy(res.predict_ending_buf[:ending_len], ending_buf[:ending_len])
				res.predict_ending_len = u8(ending_len)
				res.predict_ending_cand_idx = i8(ending_cand_idx)
			}
		}
		deliver_result(w, res)
	}

	if dropped_job != nil {
		dres := prepare_result(dropped_job, .Status, .Failed, nil, run_ver)
		if dres == nil {
			free_job(dropped_job)
		} else {
			deliver_result(w, dres)
		}
	}
}

@(private = "file")
handle_score :: proc(w: ^Worker, run_job: ^Job, run_ver: u32) {
	if run_job != nil && run_job.is_predict {
		handle_predict_score(w, run_job, run_ver)
		return
	}
	raw_scores: [model.MAX_CANDIDATES]model.Score
	gen_buf: [model.MAX_BEAMS]model.Generated_Candidate
	gen_scores: [model.MAX_BEAMS]model.Score
	gen_count := 0
	gen_scored := false
	gen_status: model.Status = .Invalid
	gen_owned := true
	defer if gen_owned && gen_count > 0 {
		model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
	}
	n_cands := 0
	mstatus: model.Status = .Failed
	too_long := false

	if run_job != nil {
		n_cands = len(run_job.candidates)
		if sync.atomic_load_explicit(&w.cancel, .Acquire) != 0 {
			mstatus = .Cancelled
		} else if deadline_passed(run_job.deadline) {
			mstatus = .Deadline
		} else if w.active_handle == nil || w.active_adapter.score == nil {
			mstatus = .Failed
		} else {
			mreq := model.Request{
				left                   = run_job.left,
				right                  = run_job.right,
				reading                = run_job.reading,
				candidates             = run_job.candidates,
				deadline               = run_job.deadline,
				allow_self_lm_skip     = run_job.allow_self_lm_skip,
				self_lm_only           = run_job.self_lm_only,
				context_range          = run_job.context_range,
				context_reserve_tokens = run_job.context_reserve_tokens,
			}
			// LM1: Check exact tokenizer budget before calling score. Oversized inputs
			// are reported as .Too_Long and never count toward the three-failure rule.
			if w.active_adapter.fits != nil && !w.active_adapter.fits(w.active_handle, mreq) {
				too_long = true
				mstatus = .Cancelled
			} else {
				mstatus = w.active_adapter.score(
					w.active_handle,
					mreq,
					&w.cancel,
					raw_scores[:n_cands],
				)
			}
		}
	}

	// Enforce deadline and quantization validity on returned scores (design 6, 9.2).
	if mstatus == .Invalid {
		mstatus = .Failed
	} else if mstatus == .Done {
		if run_job != nil && deadline_passed(run_job.deadline) {
			mstatus = .Deadline
		} else {
			for i in 0 ..< n_cands {
				if _, ok := model.quantize(raw_scores[i].log_prob); !ok {
					mstatus = .Failed
					break
				}
			}
		}
	}

	// Optional score-then-generate phase on the same running Rank ticket (guarded by
	// the host's `core/rank` gate and `core/request.begin_generate`).
	if mstatus == .Done && run_job != nil && run_job.kind == .Rank && run_job.meta.allow_generate && w.active_adapter.generate != nil {
		gdec: Generate_Gate_Decision
		if w.generate_gate != nil {
			gdec = w.generate_gate(
				w.generate_gate_ctx,
				run_job.meta,
				run_job.candidates,
				raw_scores[:n_cands],
				run_job.deadline,
				w.active_adapter.generate != nil,
			)
		} else {
			nbeams := int(run_job.meta.num_beams)
			if nbeams <= 0 || nbeams > model.MAX_BEAMS {
				nbeams = model.MAX_BEAMS
			}
			gdec = Generate_Gate_Decision{run = true, num_beams = nbeams}
		}

		if gdec.run {
			sync.mutex_lock(&w.mu)
			can_gen := request.begin_generate(&w.slots)
			sync_gate_locked(w)
			sync.mutex_unlock(&w.mu)

			if can_gen {
				if sync.atomic_load_explicit(&w.cancel, .Acquire) != 0 {
					gen_status = .Cancelled
					mstatus = .Cancelled
				} else if deadline_passed(run_job.deadline) {
					gen_status = .Deadline
					mstatus = .Deadline
				} else {
					nbeams := gdec.num_beams
					if nbeams <= 0 || nbeams > model.MAX_BEAMS {
						nbeams = model.MAX_BEAMS
					}
					greq := model.Generate_Request{
						left                   = run_job.left,
						right                  = run_job.right,
						reading                = run_job.reading,
						num_beams              = nbeams,
						deadline               = run_job.deadline,
						draft_surface          = gdec.draft_surface,
						context_range          = run_job.context_range,
						context_reserve_tokens = run_job.context_reserve_tokens,
					}
					gn, gst := w.active_adapter.generate(
						w.active_handle,
						greq,
						&w.cancel,
						gen_buf[:nbeams],
						w.allocator,
					)
					if gn < 0 {
						gn = 0
					} else if gn > nbeams {
						gn = nbeams
					}
					gen_count = gn
					if gst == .Done && deadline_passed(run_job.deadline) {
						gst = .Deadline
					}
					gen_status = gst
					if gst != .Done {
						if gen_count > 0 {
							model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
							gen_count = 0
						}
						mstatus = .Failed if gst == .Invalid else gst
					} else if gen_count > 0 && w.verify_generated != nil {
						if sync.atomic_load_explicit(&w.cancel, .Acquire) != 0 {
							model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
							gen_count = 0
							gen_status = .Cancelled
							mstatus = .Cancelled
						} else if deadline_passed(run_job.deadline) {
							model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
							gen_count = 0
							gen_status = .Deadline
							mstatus = .Deadline
						} else {
							keep_idx: [model.MAX_BEAMS]int
							kept_n := w.verify_generated(
								w.verify_generated_ctx,
								run_job.reading,
								run_job.candidates,
								gen_buf[:gen_count],
								keep_idx[:],
							)
							kept_buf: [model.MAX_BEAMS]model.Generated_Candidate
							novel_surfs: [model.MAX_BEAMS]string
							novel_kkc: [model.MAX_BEAMS]f32
							all_canonical_kkc := true
							novel_n := 0
							for ki in 0 ..< min(kept_n, model.MAX_BEAMS) {
								gi := keep_idx[ki]
								if gi < 0 || gi >= gen_count || len(gen_buf[gi].surface) == 0 {
									continue
								}
								kept_buf[novel_n] = gen_buf[gi]
								gen_buf[gi] = {}
								novel_surfs[novel_n] = kept_buf[novel_n].surface
								novel_kkc[novel_n] = kept_buf[novel_n].log_prob
								if !kept_buf[novel_n].exact_canonical_kkc {
									all_canonical_kkc = false
								}
								novel_n += 1
							}
							// Free any dropped/unverified generated surfaces immediately.
							model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
							for ni in 0 ..< novel_n {
								gen_buf[ni] = kept_buf[ni]
							}
							gen_count = novel_n

							if novel_n > 0 {
								if sync.atomic_load_explicit(&w.cancel, .Acquire) != 0 {
									model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
									gen_count = 0
									gen_status = .Cancelled
									mstatus = .Cancelled
								} else if deadline_passed(run_job.deadline) {
									model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
									gen_count = 0
									gen_status = .Deadline
									mstatus = .Deadline
								} else {
									req_b := model.Request{
										left                   = run_job.left,
										right                  = run_job.right,
										reading                = run_job.reading,
										candidates             = novel_surfs[:novel_n],
										deadline               = run_job.deadline,
										known_kkc_log_probs    = novel_kkc[:novel_n] if all_canonical_kkc else nil,
										context_range          = run_job.context_range,
										context_reserve_tokens = run_job.context_reserve_tokens,
									}
									st_b := w.active_adapter.score(
										w.active_handle,
										req_b,
										&w.cancel,
										gen_scores[:novel_n],
									)
									if st_b == .Invalid {
										st_b = .Failed
									} else if st_b == .Done {
										if deadline_passed(run_job.deadline) {
											st_b = .Deadline
										} else {
											for bi in 0 ..< novel_n {
												if _, ok := model.quantize(gen_scores[bi].log_prob); !ok {
													st_b = .Failed
													break
												}
											}
										}
									}
									gen_status = st_b
									if st_b == .Done {
										gen_scored = true
									} else {
										model.free_generated_candidates(gen_buf[:gen_count], w.allocator)
										gen_count = 0
										mstatus = st_b
									}
								}
							}
						}
					}
				}
			} else if sync.atomic_load_explicit(&w.cancel, .Acquire) != 0 {
				mstatus = .Cancelled
			}
		}
	}

	fs: request.Finish_Status
	switch mstatus {
	case .Done:
		fs = .Done
	case .Cancelled:
		fs = .Cancelled
	case .Deadline:
		fs = .Deadline
	case .Failed, .Invalid:
		fs = .Failed
	}

	dropped_job: ^Job = nil
	is_stopping := false
	reloaded := false

	sync.mutex_lock(&w.mu)
	fin := request.finish(&w.slots, fs)
	reloaded = (w.slots.have != w.slots.want || w.slots.model != .Ready)
	if fin.dropped != 0 {
		dropped_job = w.waiting_job
		w.waiting_job = nil
	}
	is_stopping = w.slots.stopping
	if is_stopping {
		record_stopped_job_locked(w, run_job)
		record_stopped_job_locked(w, dropped_job)
	}
	sync_gate_locked(w)
	sync.cond_broadcast(&w.state_cond)
	sync.mutex_unlock(&w.mu)

	if is_stopping {
		return
	}

	res_status: Result_Status
	scores_slice: []model.Score = nil
	switch fin.delivery {
	case .Scores:
		res_status = .Scores
		scores_slice = raw_scores[:n_cands]
	case .Drop:
		res_status = .Stale
	case .Status:
		if too_long && !reloaded {
			res_status = .Too_Long
		} else {
			switch mstatus {
			case .Deadline:
				res_status = .Deadline
			case .Failed, .Invalid:
				res_status = .Failed
			case .Cancelled, .Done:
				res_status = .Cancelled
			}
		}
	}

	res := prepare_result(run_job, fin.delivery, res_status, scores_slice, run_ver)
	if res == nil {
		free_job(run_job)
	} else {
		res.generated_status = gen_status
		if fin.delivery == .Scores && gen_count > 0 {
			for gi in 0 ..< gen_count {
				res.generated[gi] = gen_buf[gi]
				gen_buf[gi] = {}
				if gen_scored {
					res.generated_scores[gi] = gen_scores[gi]
				}
			}
			res.generated_count = gen_count
			res.generated_scored = gen_scored
			gen_owned = false
		}
		deliver_result(w, res)
	}

	if dropped_job != nil {
		dres := prepare_result(dropped_job, .Status, .Failed, nil, run_ver)
		if dres == nil {
			free_job(dropped_job)
		} else {
			deliver_result(w, dres)
		}
	}
}

@(private = "file")
worker_main :: proc(w: ^Worker) {
	for {
		sync.mutex_lock(&w.mu)
		task: request.Task
		open_ver: u32 = 0
		open_spec: ^Open_Spec = nil
		run_job: ^Job = nil
		run_ver: u32 = 0

		for {
			task = request.take(&w.slots)
			switch task {
			case .Wait:
				sync.cond_wait(&w.cond, &w.mu)
			case .Stop:
				// handled after unlocking
			case .Open:
				open_ver = w.slots.want
				open_spec = w.want_spec
				w.want_spec = nil
			case .Score:
				run_job = w.waiting_job
				w.waiting_job = nil
				run_ver = w.slots.have
				sync.atomic_store_explicit(&w.cancel, 0, .Release)
				sync_gate_locked(w)
			}
			if task != .Wait {
				break
			}
		}
		sync.mutex_unlock(&w.mu)

		switch task {
		case .Wait:
			continue
		case .Stop:
			close_active_adapter(w)
			sync.mutex_lock(&w.mu)
			sync.cond_broadcast(&w.state_cond)
			sync.mutex_unlock(&w.mu)
			return
		case .Open:
			handle_open(w, open_ver, open_spec)
		case .Score:
			handle_score(w, run_job, run_ver)
		}
	}
}

#+test
package worker

import "base:runtime"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "konbu:core/request"
import "konbu:model"

// ---------------------------------------------------------------------------
// Test Result Collector (thread-safe handoff for deterministic unit tests)
// ---------------------------------------------------------------------------

@(private = "file")
Recorded_Result :: struct {
	ticket:          u32,
	kind:            request.Kind,
	meta:            Job_Meta,
	delivery:        request.Delivery,
	status:          Result_Status,
	score_count:     int,
	first_log_prob:  f32,
	delivered_main:  bool,
}

@(private = "file")
Result_Collector :: struct {
	mu:      sync.Mutex,
	cond:    sync.Cond,
	items:   [dynamic]Recorded_Result,
	freed:   int,
}

@(private = "file")
collector_init :: proc(c: ^Result_Collector, allocator := context.allocator) {
	c.items = make([dynamic]Recorded_Result, 0, 16, allocator)
}

@(private = "file")
collector_destroy :: proc(c: ^Result_Collector) {
	delete(c.items)
}

@(private = "file")
collector_on_result :: proc(res: ^Result, sink_ctx: rawptr) {
	col := (^Result_Collector)(sink_ctx)
	rec := Recorded_Result{
		ticket      = res.ticket,
		kind        = res.kind,
		meta        = res.meta,
		delivery    = res.delivery,
		status      = res.status,
		score_count = res.score_count,
	}
	if res.score_count > 0 {
		rec.first_log_prob = res.scores[0].log_prob
	}
	free_result(res)

	sync.mutex_lock(&col.mu)
	append(&col.items, rec)
	col.freed += 1
	sync.cond_broadcast(&col.cond)
	sync.mutex_unlock(&col.mu)
}

// Direct synchronous handoff used by tests that do not pump a CFRunLoop.
@(private = "file")
direct_handoff :: proc(res: ^Result, on_result: Result_Proc, sink_ctx: rawptr) {
	if on_result != nil {
		on_result(res, sink_ctx)
	} else {
		free_result(res)
	}
}

@(private = "file")
collector_wait_count :: proc(col: ^Result_Collector, want: int, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&col.mu)
	defer sync.mutex_unlock(&col.mu)
	for len(col.items) < want {
		rem := time.tick_diff(time.tick_now(), deadline)
		if rem <= 0 {
			return false
		}
		_ = sync.cond_wait_with_timeout(&col.cond, &col.mu, rem)
	}
	return true
}

@(private = "file")
collector_get :: proc(col: ^Result_Collector, idx: int) -> (Recorded_Result, bool) {
	sync.mutex_lock(&col.mu)
	defer sync.mutex_unlock(&col.mu)
	if idx < 0 || idx >= len(col.items) {
		return Recorded_Result{}, false
	}
	return col.items[idx], true
}

@(private = "file")
collector_len :: proc(col: ^Result_Collector) -> int {
	sync.mutex_lock(&col.mu)
	defer sync.mutex_unlock(&col.mu)
	return len(col.items)
}

// ---------------------------------------------------------------------------
// Controlled Fake Adapter (supports slow open, blocking score, event log,
// failure injection, thread-ID recording, and zero GPU work verification)
// ---------------------------------------------------------------------------

@(private = "file")
Adapter_Event_Kind :: enum u8 {
	Open_Start,
	Open_Done,
	Score_Start,
	Score_Done,
	Close,
}

@(private = "file")
Adapter_Event :: struct {
	kind: Adapter_Event_Kind,
	id:   u32,
	tid:  int,
}

@(private = "file")
Event_Log :: struct {
	mu:     sync.Mutex,
	events: [dynamic]Adapter_Event,
}

@(private = "file")
event_log_push :: proc(log: ^Event_Log, kind: Adapter_Event_Kind, id: u32) {
	if log == nil {
		return
	}
	sync.mutex_lock(&log.mu)
	append(&log.events, Adapter_Event{kind = kind, id = id, tid = sync.current_thread_id()})
	sync.mutex_unlock(&log.mu)
}

@(private)
Mock_Mode :: enum u8 {
	Normal,
	Return_Failed,
	Return_Invalid,
	Return_NaN,
	Return_Positive,
	Ignore_Cancel_Until_Release,
	Block_Then_Failed,
	Wait_Cancel_Or_Release,
	Sleep_Before_Done,
}

@(private)
Mock_Control :: struct {
	id:                  u32,
	log:                 ^Event_Log,
	rank_deadline_ms:    u16,

	// Open control
	open_fail:           model.Error,
	open_sleep:          time.Duration,
	open_gate:           bool, // if true, block in open until open_released

	// Score control
	mu:                  sync.Mutex,
	cond:                sync.Cond,
	open_entered:        bool,
	open_released:       bool,
	score_entered:       bool,
	score_released:      bool,
	score_calls:         int,
	open_calls:          int,
	close_calls:         int,
	open_tid:            int,
	score_tid:           int,
	close_tid:           int,
	saw_cancel_in_score: bool,
	mode:                Mock_Mode,
	score_sleep:         time.Duration,

	// Optional delegated real fake adapter
	delegate_real_fake:  bool,
}

@(private = "file")
Mock_Handle :: struct {
	allocator:    runtime.Allocator,
	ctrl:         ^Mock_Control,
	inner_handle: model.Handle,
}

// Package-level registry mapping string dir keys ("ctrl:0", ...) to Mock_Control pointers
// so Model_Config.dir selects the per-test controller with zero global cross-talk.
@(private = "file")
Mock_Registry :: struct {
	mu:    sync.Mutex,
	slots: [32]^Mock_Control,
}

@(private = "file")
g_mock_reg: Mock_Registry

@(private)
mock_register :: proc(ctrl: ^Mock_Control) -> (key: string, slot: int) {
	keys := [32]string{
		"mock:00", "mock:01", "mock:02", "mock:03",
		"mock:04", "mock:05", "mock:06", "mock:07",
		"mock:08", "mock:09", "mock:10", "mock:11",
		"mock:12", "mock:13", "mock:14", "mock:15",
		"mock:16", "mock:17", "mock:18", "mock:19",
		"mock:20", "mock:21", "mock:22", "mock:23",
		"mock:24", "mock:25", "mock:26", "mock:27",
		"mock:28", "mock:29", "mock:30", "mock:31",
	}
	sync.mutex_lock(&g_mock_reg.mu)
	for i in 0 ..< len(g_mock_reg.slots) {
		if g_mock_reg.slots[i] == nil {
			g_mock_reg.slots[i] = ctrl
			sync.mutex_unlock(&g_mock_reg.mu)
			return keys[i], i
		}
	}
	sync.mutex_unlock(&g_mock_reg.mu)
	panic("mock registry full")
}

@(private)
mock_unregister :: proc(slot: int) {
	sync.mutex_lock(&g_mock_reg.mu)
	g_mock_reg.slots[slot] = nil
	sync.mutex_unlock(&g_mock_reg.mu)
}

@(private = "file")
mock_lookup :: proc(dir: string) -> ^Mock_Control {
	if len(dir) < 7 || dir[:5] != "mock:" {
		return nil
	}
	d0 := int(dir[5] - '0')
	d1 := int(dir[6] - '0')
	idx := d0 * 10 + d1
	if idx < 0 || idx >= len(g_mock_reg.slots) {
		return nil
	}
	sync.mutex_lock(&g_mock_reg.mu)
	ctrl := g_mock_reg.slots[idx]
	sync.mutex_unlock(&g_mock_reg.mu)
	return ctrl
}

@(private = "file")
mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	ctrl := mock_lookup(dir)
	if ctrl == nil {
		return nil, .Not_Found
	}
	tid := sync.current_thread_id()
	event_log_push(ctrl.log, .Open_Start, ctrl.id)

	sync.mutex_lock(&ctrl.mu)
	ctrl.open_calls += 1
	ctrl.open_tid = tid
	ctrl.open_entered = true
	sync.cond_broadcast(&ctrl.cond)
	if ctrl.open_gate {
		for !ctrl.open_released {
			sync.cond_wait(&ctrl.cond, &ctrl.mu)
		}
	}
	fail_err := ctrl.open_fail
	sleep_dur := ctrl.open_sleep
	delegate := ctrl.delegate_real_fake
	sync.mutex_unlock(&ctrl.mu)

	if sleep_dur > 0 {
		time.sleep(sleep_dur)
	}
	if fail_err != .None {
		event_log_push(ctrl.log, .Open_Done, ctrl.id)
		return nil, fail_err
	}

	inner: model.Handle = nil
	if delegate {
		// dir format: "mock:XX|<real_dir>"
		if len(dir) > 8 && dir[7] == '|' {
			real_dir := dir[8:]
			fa := model.fake_adapter()
			ih, ierr := fa.open(real_dir, allocator)
			if ierr != .None {
				event_log_push(ctrl.log, .Open_Done, ctrl.id)
				return nil, ierr
			}
			inner = ih
		}
	}

	h, aerr := new(Mock_Handle, allocator)
	if aerr != nil {
		if inner != nil {
			model.fake_adapter().close(inner)
		}
		return nil, .Memory
	}
	h.allocator = allocator
	h.ctrl = ctrl
	h.inner_handle = inner
	event_log_push(ctrl.log, .Open_Done, ctrl.id)
	return model.Handle(h), .None
}

@(private = "file")
mock_close :: proc(handle: model.Handle) {
	if handle == nil {
		return
	}
	h := (^Mock_Handle)(handle)
	ctrl := h.ctrl
	if h.inner_handle != nil {
		model.fake_adapter().close(h.inner_handle)
		h.inner_handle = nil
	}
	tid := sync.current_thread_id()
	event_log_push(ctrl.log, .Close, ctrl.id)
	sync.mutex_lock(&ctrl.mu)
	ctrl.close_calls += 1
	ctrl.close_tid = tid
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)

	alloc := h.allocator
	free(h, alloc)
}

@(private = "file")
mock_info :: proc(handle: model.Handle) -> model.Info {
	if handle == nil {
		return model.Info{}
	}
	h := (^Mock_Handle)(handle)
	if h.inner_handle != nil {
		return model.fake_adapter().info(h.inner_handle)
	}
	dl := h.ctrl.rank_deadline_ms
	if dl == 0 {
		dl = 60
	}
	return model.Info{
		name             = "mock-model",
		max_tokens       = 256,
		weights_bytes    = 40,
		backend          = "mock-cpu",
		rank_deadline_ms = dl,
	}
}

@(private = "file")
mock_score :: proc(handle: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	if handle == nil {
		return .Failed
	}
	h := (^Mock_Handle)(handle)
	ctrl := h.ctrl
	tid := sync.current_thread_id()
	event_log_push(ctrl.log, .Score_Start, ctrl.id)

	sync.mutex_lock(&ctrl.mu)
	ctrl.score_calls += 1
	ctrl.score_tid = tid
	ctrl.score_entered = true
	mode := ctrl.mode
	sleep_dur := ctrl.score_sleep
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)

	defer event_log_push(ctrl.log, .Score_Done, ctrl.id)

	switch mode {
	case .Normal:
		if h.inner_handle != nil {
			return model.fake_adapter().score(h.inner_handle, r, cancel, out)
		}
		for _, i in r.candidates {
			out[i] = model.Score{
				log_prob   = -1.0 - f32(i) * 0.25,
				diverge_at = -1,
			}
		}
		return .Done

	case .Return_Failed:
		return .Failed

	case .Return_Invalid:
		return .Invalid

	case .Return_NaN:
		for _, i in r.candidates {
			out[i] = model.Score{log_prob = f32(math.nan_f32()), diverge_at = -1}
		}
		return .Done

	case .Return_Positive:
		for _, i in r.candidates {
			out[i] = model.Score{log_prob = 0.5, diverge_at = -1}
		}
		return .Done

	case .Ignore_Cancel_Until_Release:
		// Never returns until the test explicitly releases `score_released`.
		sync.mutex_lock(&ctrl.mu)
		for !ctrl.score_released {
			sync.cond_wait(&ctrl.cond, &ctrl.mu)
		}
		sync.mutex_unlock(&ctrl.mu)
		if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
			sync.mutex_lock(&ctrl.mu)
			ctrl.saw_cancel_in_score = true
			sync.mutex_unlock(&ctrl.mu)
		}
		for _, i in r.candidates {
			out[i] = model.Score{log_prob = -2.0, diverge_at = -1}
		}
		return .Done

	case .Block_Then_Failed:
		sync.mutex_lock(&ctrl.mu)
		for !ctrl.score_released {
			sync.cond_wait(&ctrl.cond, &ctrl.mu)
		}
		sync.mutex_unlock(&ctrl.mu)
		return .Failed

	case .Wait_Cancel_Or_Release:
		for {
			if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
				sync.mutex_lock(&ctrl.mu)
				ctrl.saw_cancel_in_score = true
				sync.mutex_unlock(&ctrl.mu)
				return .Cancelled
			}
			sync.mutex_lock(&ctrl.mu)
			rel := ctrl.score_released
			if !rel {
				_ = sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, 2 * time.Millisecond)
			}
			sync.mutex_unlock(&ctrl.mu)
			if rel {
				for _, i in r.candidates {
					out[i] = model.Score{log_prob = -1.5, diverge_at = -1}
				}
				return .Done
			}
		}

	case .Sleep_Before_Done:
		if sleep_dur > 0 {
			time.sleep(sleep_dur)
		}
		for _, i in r.candidates {
			out[i] = model.Score{log_prob = -1.25, diverge_at = -1}
		}
		return .Done
	}
	return .Failed
}

@(private)
mock_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name  = "mock",
		open  = mock_open,
		close = mock_close,
		info  = mock_info,
		score = mock_score,
	}
}

@(private = "file")
ctrl_wait_open_entered :: proc(ctrl: ^Mock_Control, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&ctrl.mu)
	defer sync.mutex_unlock(&ctrl.mu)
	for !ctrl.open_entered {
		rem := time.tick_diff(time.tick_now(), deadline)
		if rem <= 0 {
			return false
		}
		_ = sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, rem)
	}
	return true
}

@(private = "file")
ctrl_release_open :: proc(ctrl: ^Mock_Control) {
	sync.mutex_lock(&ctrl.mu)
	ctrl.open_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
}

@(private = "file")
ctrl_wait_score_entered :: proc(ctrl: ^Mock_Control, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&ctrl.mu)
	defer sync.mutex_unlock(&ctrl.mu)
	for !ctrl.score_entered {
		rem := time.tick_diff(time.tick_now(), deadline)
		if rem <= 0 {
			return false
		}
		_ = sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, rem)
	}
	return true
}

@(private = "file")
ctrl_release_score :: proc(ctrl: ^Mock_Control) {
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
}

@(private = "file")
ctrl_set_mode :: proc(ctrl: ^Mock_Control, mode: Mock_Mode) {
	sync.mutex_lock(&ctrl.mu)
	ctrl.mode = mode
	ctrl.score_entered = false
	ctrl.score_released = false
	sync.mutex_unlock(&ctrl.mu)
}

// ---------------------------------------------------------------------------
// Failure-injecting allocator for OOM tests
// ---------------------------------------------------------------------------

@(private = "file")
Fail_Allocator :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
}

@(private = "file")
fail_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := (^Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := f.count
		f.count += 1
		if idx == f.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

// ---------------------------------------------------------------------------
// Test 1: Worker opens real fake_adapter on its own thread with no GPU work
// ---------------------------------------------------------------------------

@(test)
test_open_on_worker_thread_with_fake_adapter :: proc(t: ^testing.T) {
	tmp_dir, mk_err := os.make_directory_temp("", "konbu-worker-*", context.allocator)
	if !testing.expect(t, mk_err == nil) {
		return
	}
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	weights_path, join_err := filepath.join({tmp_dir, "konbu.weights"}, context.allocator)
	if !testing.expect(t, join_err == nil) {
		return
	}
	defer delete(weights_path)
	if !testing.expect(t, model.write_fake_weights(weights_path, model.FAKE_ADAPTER_NAME)) {
		return
	}

	ctrl := Mock_Control{id = 1, delegate_real_fake = true}
	key, slot := mock_register(&ctrl)
	defer mock_unregister(slot)

	// Build "mock:XX|<tmp_dir>"
	dir_buf := make([]u8, len(key) + 1 + len(tmp_dir))
	defer delete(dir_buf)
	copy(dir_buf[:len(key)], key)
	dir_buf[len(key)] = '|'
	copy(dir_buf[len(key) + 1:], tmp_dir)
	dir_str := string(dir_buf)

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	caller_tid := sync.current_thread_id()
	w, err := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = dir_str},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer destroy(w)

	snap, ok := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok)
	testing.expect_value(t, snap.model_state, request.Model.Ready)
	testing.expect_value(t, snap.last_open_error, model.Error.None)
	testing.expect_value(t, snapshot_model_name(&snap), "fake-model")
	testing.expect_value(t, snapshot_backend(&snap), "fake")
	testing.expect_value(t, rank_deadline_ms(w), u16(60))

	// Opened on worker thread, not caller thread, with zero score/GPU work during open.
	sync.mutex_lock(&ctrl.mu)
	open_tid := ctrl.open_tid
	open_calls := ctrl.open_calls
	score_calls_after_open := ctrl.score_calls
	sync.mutex_unlock(&ctrl.mu)
	testing.expect_value(t, open_calls, 1)
	testing.expect_value(t, score_calls_after_open, 0)
	testing.expect(t, open_tid != 0 && open_tid != caller_tid)

	// Score a Rank request through the real fake adapter.
	cands := []string{"漢字", "感じ", "幹事"}
	ticket, pub_ok := publish(w, .Rank, Job_Meta{session_id = 42, gen = 7, round = 1}, model.Request{
		left       = "これは",
		right      = "です",
		reading    = "かんじ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, pub_ok)
	testing.expect_value(t, ticket, u32(1))

	testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
	rec, got := collector_get(&col, 0)
	testing.expect(t, got)
	testing.expect_value(t, rec.ticket, u32(1))
	testing.expect_value(t, rec.kind, request.Kind.Rank)
	testing.expect_value(t, rec.meta, Job_Meta{session_id = 42, gen = 7, round = 1, batch = 0})
	testing.expect_value(t, rec.delivery, request.Delivery.Scores)
	testing.expect_value(t, rec.status, Result_Status.Scores)
	testing.expect_value(t, rec.score_count, 3)
	testing.expect(t, rec.first_log_prob < 0)

	stop(w)
	sync.mutex_lock(&ctrl.mu)
	score_tid := ctrl.score_tid
	close_tid := ctrl.close_tid
	close_calls := ctrl.close_calls
	sync.mutex_unlock(&ctrl.mu)
	testing.expect_value(t, score_tid, open_tid)
	testing.expect_value(t, close_tid, open_tid)
	testing.expect_value(t, close_calls, 1)
}

// ---------------------------------------------------------------------------
// Test 2: Reload while opening and while running; old adapter closed BEFORE new opens
// ---------------------------------------------------------------------------

@(test)
test_reload_while_opening_and_running_closes_old_first :: proc(t: ^testing.T) {
	log: Event_Log
	log.events = make([dynamic]Adapter_Event, 0, 32)
	defer delete(log.events)

	ctrl_a := Mock_Control{id = 1, log = &log, open_gate = true}
	ctrl_b := Mock_Control{id = 2, log = &log, mode = .Wait_Cancel_Or_Release}
	ctrl_c := Mock_Control{id = 3, log = &log, rank_deadline_ms = 200}

	key_a, slot_a := mock_register(&ctrl_a)
	defer mock_unregister(slot_a)
	key_b, slot_b := mock_register(&ctrl_b)
	defer mock_unregister(slot_b)
	key_c, slot_c := mock_register(&ctrl_c)
	defer mock_unregister(slot_c)

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, err := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = key_a},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer destroy(w)

	// Wait until adapter A is blocked inside slow open.
	testing.expect(t, ctrl_wait_open_entered(&ctrl_a, 2 * time.Second))

	// Publish a request while Loading.
	cands := []string{"東京", "特許"}
	t1, ok1 := publish(w, .Rank, Job_Meta{session_id = 10, gen = 1, round = 1}, model.Request{
		reading    = "とうきょう",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, ok1)
	testing.expect_value(t, t1, u32(1))

	// Reload to B while A is still blocked in open: must return at once and
	// report dropped waiting ticket 1 as Cancelled immediately on the calling thread.
	t0 := time.tick_now()
	rerr := reload(w, Model_Config{adapter = mock_adapter(), dir = key_b})
	elapsed := time.tick_since(t0)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, elapsed < 100 * time.Millisecond)

	// Dropped waiting ticket 1 already delivered as Cancelled before A's open even finishes.
	testing.expect_value(t, collector_len(&col), 1)
	rec0, got0 := collector_get(&col, 0)
	testing.expect(t, got0)
	testing.expect_value(t, rec0.ticket, t1)
	testing.expect_value(t, rec0.delivery, request.Delivery.Status)
	testing.expect_value(t, rec0.status, Result_Status.Cancelled)
	testing.expect_value(t, rec0.score_count, 0)

	// Now release A's open; worker must close A before opening B.
	ctrl_release_open(&ctrl_a)
	snap_b, ok_b := wait_for_have(w, 2, 2 * time.Second)
	testing.expect(t, ok_b)
	testing.expect_value(t, snap_b.model_state, request.Model.Ready)

	// Publish ticket 2 (will run and block in B.score), then ticket 3 (waiting), then reload to C.
	t2, ok2 := publish(w, .Rank, Job_Meta{session_id = 10, gen = 2, round = 1}, model.Request{
		reading    = "きしゃ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, ok2)
	testing.expect(t, ctrl_wait_score_entered(&ctrl_b, 2 * time.Second))

	t3, ok3 := publish(w, .Rank, Job_Meta{session_id = 10, gen = 3, round = 1}, model.Request{
		reading    = "きしゃのきしゃ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, ok3)

	// Reload to C while B is running t2 and t3 is waiting.
	t0 = time.tick_now()
	rerr = reload(w, Model_Config{adapter = mock_adapter(), dir = key_c})
	elapsed = time.tick_since(t0)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, elapsed < 100 * time.Millisecond)

	// Wait for C to finish opening and for t2's finish result to be delivered.
	snap_c, ok_c := wait_for_have(w, 3, 2 * time.Second)
	testing.expect(t, ok_c)
	testing.expect_value(t, snap_c.model_state, request.Model.Ready)
	testing.expect_value(t, rank_deadline_ms(w), u16(200))
	testing.expect(t, collector_wait_count(&col, 3, 2 * time.Second))

	// t3 was dropped by reload (Cancelled) and t2 was superseded by t3 (Stale/Drop).
	found_t2 := false
	found_t3 := false
	for i in 0 ..< collector_len(&col) {
		r, _ := collector_get(&col, i)
		if r.ticket == t3 {
			found_t3 = true
			testing.expect_value(t, r.delivery, request.Delivery.Status)
			testing.expect_value(t, r.status, Result_Status.Cancelled)
		}
		if r.ticket == t2 {
			found_t2 = true
			testing.expect_value(t, r.delivery, request.Delivery.Drop)
			testing.expect_value(t, r.status, Result_Status.Stale)
		}
	}
	testing.expect(t, found_t2)
	testing.expect(t, found_t3)

	// Reload to model "none" closes C and transitions to Off.
	testing.expect_value(t, reload(w, Model_Config{}), Error.None)
	snap_none, ok_none := wait_for_have(w, 4, 2 * time.Second)
	testing.expect(t, ok_none)
	testing.expect_value(t, snap_none.model_state, request.Model.Off)
	_, pub_off := publish(w, .Rank, Job_Meta{session_id = 10, gen = 4}, model.Request{
		reading    = "てすと",
		candidates = cands,
	})
	testing.expect(t, !pub_off)

	stop(w)

	// Verify strict close-before-open ordering in the adapter event log:
	// Close(1) < Open_Start(2), Close(2) < Open_Start(3), and Close(3) occurred.
	idx_close_1, idx_open_2, idx_close_2, idx_open_3, idx_close_3 := -1, -1, -1, -1, -1
	sync.mutex_lock(&log.mu)
	for ev, i in log.events {
		if ev.id == 1 && ev.kind == .Close && idx_close_1 == -1 {
			idx_close_1 = i
		}
		if ev.id == 2 && ev.kind == .Open_Start && idx_open_2 == -1 {
			idx_open_2 = i
		}
		if ev.id == 2 && ev.kind == .Close && idx_close_2 == -1 {
			idx_close_2 = i
		}
		if ev.id == 3 && ev.kind == .Open_Start && idx_open_3 == -1 {
			idx_open_3 = i
		}
		if ev.id == 3 && ev.kind == .Close && idx_close_3 == -1 {
			idx_close_3 = i
		}
	}
	sync.mutex_unlock(&log.mu)

	testing.expect(t, idx_close_1 >= 0 && idx_open_2 > idx_close_1)
	testing.expect(t, idx_close_2 >= 0 && idx_open_3 > idx_close_2)
	testing.expect(t, idx_close_3 >= 0)
}

// ---------------------------------------------------------------------------
// Test 3: Adapter that never returns until released never blocks caller
// ---------------------------------------------------------------------------

@(test)
test_blocked_adapter_never_blocks_caller :: proc(t: ^testing.T) {
	ctrl := Mock_Control{id = 1, mode = .Ignore_Cancel_Until_Release}
	key, slot := mock_register(&ctrl)
	defer mock_unregister(slot)

	ctrl_next := Mock_Control{id = 2, mode = .Normal}
	key_next, slot_next := mock_register(&ctrl_next)
	defer mock_unregister(slot_next)

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, err := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = key},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer {
		ctrl_release_score(&ctrl)
		destroy(w)
	}

	_, ok := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok)

	cands := []string{"あいう", "愛有"}
	t1, ok1 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 1, round = 1}, model.Request{
		reading    = "あいう",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	})
	testing.expect(t, ok1)
	testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

	// Adapter is now blocked and ignores cancel until released.
	// Every publish, invalidate, and reload must still return at once.
	start_tick := time.tick_now()
	last_ticket := t1
	for i in 0 ..< 50 {
		tk, pok := publish(w, .Rank, Job_Meta{session_id = 1, gen = u32(i + 2), round = 1}, model.Request{
			left       = "前の文",
			right      = "後の文",
			reading    = "かんじ",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
		})
		testing.expect(t, pok)
		last_ticket = tk
	}
	// Invalidate the waiting ticket (freed immediately on caller thread).
	testing.expect(t, invalidate(w, last_ticket))
	// Invalidate again returns false.
	testing.expect(t, !invalidate(w, last_ticket))

	// Queue one more and call reload while adapter is still blocked.
	t_wait, wok := publish(w, .Rank, Job_Meta{session_id = 1, gen = 99, round = 1}, model.Request{
		reading    = "さいご",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	})
	testing.expect(t, wok)
	testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key_next}), Error.None)

	elapsed := time.tick_since(start_tick)
	testing.expect(t, elapsed < 200 * time.Millisecond)

	// Confirm the adapter is STILL blocked right now!
	sync.mutex_lock(&ctrl.mu)
	still_blocked := !ctrl.score_released
	sync.mutex_unlock(&ctrl.mu)
	testing.expect(t, still_blocked)

	// t_wait was dropped by reload and delivered immediately as Cancelled.
	testing.expect_value(t, collector_len(&col), 1)
	rec, _ := collector_get(&col, 0)
	testing.expect_value(t, rec.ticket, t_wait)
	testing.expect_value(t, rec.status, Result_Status.Cancelled)

	// Release the blocked adapter and verify transition to ctrl_next completes cleanly.
	ctrl_release_score(&ctrl)
	snap2, ok2 := wait_for_have(w, 2, 2 * time.Second)
	testing.expect(t, ok2)
	testing.expect_value(t, snap2.model_state, request.Model.Ready)
	testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))

	// t1 finished after being superseded, so it reports Stale/Drop.
	rec1, _ := collector_get(&col, 1)
	testing.expect_value(t, rec1.ticket, t1)
	testing.expect_value(t, rec1.delivery, request.Delivery.Drop)
	testing.expect_value(t, rec1.status, Result_Status.Stale)
	testing.expect_value(t, rec1.score_count, 0)
}

// ---------------------------------------------------------------------------
// Test 4: Stale, cancelled, late, failed, Rank>Check, and 3 failures -> Off
// ---------------------------------------------------------------------------

@(test)
test_statuses_priority_and_three_failures :: proc(t: ^testing.T) {
	ctrl := Mock_Control{id = 1, mode = .Ignore_Cancel_Until_Release}
	key, slot := mock_register(&ctrl)
	defer mock_unregister(slot)

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, err := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = key},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer {
		ctrl_release_score(&ctrl)
		destroy(w)
	}

	_, ok := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok)

	cands := []string{"橋", "箸"}

	// (a) Invalidated running job -> Drop / Stale
	t_inv, ok_inv := publish(w, .Rank, Job_Meta{session_id = 5, gen = 1}, model.Request{
		reading    = "はし",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, ok_inv)
	testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))
	// Check is refused while Rank is running.
	_, check_refused := publish(w, .Check, Job_Meta{session_id = 5, gen = 1, batch = 1}, model.Request{
		reading    = "はし",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, !check_refused)

	testing.expect(t, invalidate(w, t_inv))
	ctrl_release_score(&ctrl)
	testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
	r_inv, _ := collector_get(&col, 0)
	testing.expect_value(t, r_inv.ticket, t_inv)
	testing.expect_value(t, r_inv.delivery, request.Delivery.Drop)
	testing.expect_value(t, r_inv.status, Result_Status.Stale)
	testing.expect_value(t, r_inv.score_count, 0)

	// (b) Running job cancelled by reload (when NOT superseded) -> Status / Cancelled
	ctrl_set_mode(&ctrl, .Wait_Cancel_Or_Release)
	t_can, ok_can := publish(w, .Rank, Job_Meta{session_id = 5, gen = 2}, model.Request{
		reading    = "はし",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, ok_can)
	testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))
	testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key}), Error.None)
	testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))
	r_can, _ := collector_get(&col, 1)
	testing.expect_value(t, r_can.ticket, t_can)
	testing.expect_value(t, r_can.delivery, request.Delivery.Status)
	testing.expect_value(t, r_can.status, Result_Status.Cancelled)
	testing.expect_value(t, r_can.score_count, 0)
	_, ok_r2 := wait_for_have(w, 2, 2 * time.Second)
	testing.expect(t, ok_r2)

	// (c) Already-expired deadline -> Status / Deadline without calling adapter.score
	ctrl_set_mode(&ctrl, .Normal)
	sync.mutex_lock(&ctrl.mu)
	calls_before := ctrl.score_calls
	sync.mutex_unlock(&ctrl.mu)

	t_past, ok_past := publish(w, .Rank, Job_Meta{session_id = 5, gen = 3}, model.Request{
		reading    = "はし",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), -50 * time.Millisecond),
	})
	testing.expect(t, ok_past)
	testing.expect(t, collector_wait_count(&col, 3, 2 * time.Second))
	r_past, _ := collector_get(&col, 2)
	testing.expect_value(t, r_past.ticket, t_past)
	testing.expect_value(t, r_past.delivery, request.Delivery.Status)
	testing.expect_value(t, r_past.status, Result_Status.Deadline)
	testing.expect_value(t, r_past.score_count, 0)
	sync.mutex_lock(&ctrl.mu)
	testing.expect_value(t, ctrl.score_calls, calls_before)
	sync.mutex_unlock(&ctrl.mu)

	// (d) Deadline expires while adapter runs and returns .Done -> Status / Deadline.
	// Deterministically enter mock_score before expiry, wait past deadline, then release
	// so the post-call deadline branch is always exercised even under heavy host load (S08a L1).
	ctrl_set_mode(&ctrl, .Ignore_Cancel_Until_Release)
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_entered = false
	ctrl.score_released = false
	calls_before_late := ctrl.score_calls
	sync.mutex_unlock(&ctrl.mu)

	late_deadline := time.tick_add(time.tick_now(), 40 * time.Millisecond)
	t_late, ok_late := publish(w, .Check, Job_Meta{session_id = 5, gen = 4, batch = 2}, model.Request{
		reading    = "はし",
		candidates = cands,
		deadline   = late_deadline,
	})
	testing.expect(t, ok_late)
	testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))
	for {
		rem := time.tick_diff(time.tick_now(), late_deadline)
		if rem <= 0 {
			break
		}
		time.sleep(min(rem, 5 * time.Millisecond))
	}
	time.sleep(2 * time.Millisecond)
	ctrl_release_score(&ctrl)

	testing.expect(t, collector_wait_count(&col, 4, 2 * time.Second))
	r_late, _ := collector_get(&col, 3)
	testing.expect_value(t, r_late.ticket, t_late)
	testing.expect_value(t, r_late.kind, request.Kind.Check)
	testing.expect_value(t, r_late.meta.batch, u16(2))
	testing.expect_value(t, r_late.delivery, request.Delivery.Status)
	testing.expect_value(t, r_late.status, Result_Status.Deadline)
	testing.expect_value(t, r_late.score_count, 0)
	sync.mutex_lock(&ctrl.mu)
	testing.expect_value(t, ctrl.score_calls, calls_before_late + 1)
	sync.mutex_unlock(&ctrl.mu)

	// (e) Failures: 2 failures + 1 success resets fails; then 3 consecutive failures switch model Off.
	// Fail 1: adapter returns .Failed
	ctrl_set_mode(&ctrl, .Return_Failed)
	_, _ = publish(w, .Rank, Job_Meta{session_id = 5, gen = 5}, model.Request{
		reading = "はし", candidates = cands, deadline = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, collector_wait_count(&col, 5, 2 * time.Second))
	r_f1, _ := collector_get(&col, 4)
	testing.expect_value(t, r_f1.status, Result_Status.Failed)
	testing.expect_value(t, snapshot(w).fails, u8(1))
	testing.expect_value(t, snapshot(w).model_state, request.Model.Ready)

	// Fail 2: adapter returns NaN log_prob -> quantized rejection -> Failed
	ctrl_set_mode(&ctrl, .Return_NaN)
	_, _ = publish(w, .Rank, Job_Meta{session_id = 5, gen = 6}, model.Request{
		reading = "はし", candidates = cands, deadline = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, collector_wait_count(&col, 6, 2 * time.Second))
	r_f2, _ := collector_get(&col, 5)
	testing.expect_value(t, r_f2.status, Result_Status.Failed)
	testing.expect_value(t, snapshot(w).fails, u8(2))

	// Success resets consecutive failure count to 0.
	ctrl_set_mode(&ctrl, .Normal)
	_, _ = publish(w, .Rank, Job_Meta{session_id = 5, gen = 7}, model.Request{
		reading = "はし", candidates = cands, deadline = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, collector_wait_count(&col, 7, 2 * time.Second))
	r_ok, _ := collector_get(&col, 6)
	testing.expect_value(t, r_ok.status, Result_Status.Scores)
	testing.expect_value(t, snapshot(w).fails, u8(0))

	// Now 3 consecutive failures: positive log_prob, .Invalid, and .Failed.
	fail_modes := [3]Mock_Mode{.Return_Positive, .Return_Invalid, .Return_Failed}
	for fm, idx in fail_modes {
		ctrl_set_mode(&ctrl, fm)
		_, pub_ok := publish(w, .Rank, Job_Meta{session_id = 5, gen = u32(8 + idx)}, model.Request{
			reading = "はし", candidates = cands, deadline = time.tick_add(time.tick_now(), 2 * time.Second),
		})
		testing.expect(t, pub_ok)
		testing.expect(t, collector_wait_count(&col, 8 + idx, 2 * time.Second))
		rf, _ := collector_get(&col, 7 + idx)
		testing.expect_value(t, rf.delivery, request.Delivery.Status)
		testing.expect_value(t, rf.status, Result_Status.Failed)
	}

	// After 3rd failure, model is Off and publish is refused.
	snap_off := snapshot(w)
	testing.expect_value(t, snap_off.model_state, request.Model.Off)
	testing.expect_value(t, snap_off.fails, u8(3))
	_, refused := publish(w, .Rank, Job_Meta{session_id = 5, gen = 11}, model.Request{
		reading = "はし", candidates = cands, deadline = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, !refused)

	// Reload resets fails and brings model back to Ready.
	ctrl_set_mode(&ctrl, .Normal)
	testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key}), Error.None)
	snap_rec, ok_rec := wait_for_have(w, 3, 2 * time.Second)
	testing.expect(t, ok_rec)
	testing.expect_value(t, snap_rec.model_state, request.Model.Ready)
	testing.expect_value(t, snap_rec.fails, u8(0))

	_, ok_after := publish(w, .Rank, Job_Meta{session_id = 5, gen = 12}, model.Request{
		reading = "はし", candidates = cands, deadline = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, ok_after)
	testing.expect(t, collector_wait_count(&col, 11, 2 * time.Second))
	r_after, _ := collector_get(&col, 10)
	testing.expect_value(t, r_after.status, Result_Status.Scores)
	testing.expect_value(t, r_after.score_count, 2)
}

// ---------------------------------------------------------------------------
// Test 6: Start failure, OOM cleanup, and open failure dropping waiting job
// ---------------------------------------------------------------------------

@(private = "file")
failing_spawner :: proc(w: ^Worker) -> ^thread.Thread {
	return nil
}

@(test)
test_start_failure_oom_and_open_failure :: proc(t: ^testing.T) {
	// (a) Thread start failure cleans up Worker and Open_Spec with zero leaks.
	ctrl := Mock_Control{id = 1}
	key, slot := mock_register(&ctrl)
	defer mock_unregister(slot)

	w_nil, start_err := start_with_spawner(Options{
		initial = Model_Config{adapter = mock_adapter(), dir = key},
	}, failing_spawner)
	testing.expect(t, w_nil == nil)
	testing.expect_value(t, start_err, Error.Thread)

	// Nil stop/destroy are safe no-ops.
	stop(nil)
	destroy(nil)

	// (b) Every allocation failure in make_job rolls back cleanly.
	cands := []string{"候補一", "候補二", "候補三"}
	req := model.Request{
		left       = "左文脈",
		right      = "右文脈",
		reading    = "こうほ",
		candidates = cands,
	}
	for fail_at in 0 ..< 16 {
		fa := Fail_Allocator{backing = context.allocator, fail_at = fail_at}
		alloc := mem.Allocator{fail_allocator_proc, &fa}
		job, jerr := make_job(.Rank, Job_Meta{session_id = 1, gen = 1}, req, alloc)
		if jerr == .None {
			free_job(job)
			break
		}
		testing.expect_value(t, jerr, Error.Memory)
		testing.expect(t, job == nil)
	}

	// (c) Open failure transitions to Off and delivers waiting job as Failed.
	ctrl_bad := Mock_Control{id = 2, open_gate = true, open_fail = .Bad_Format}
	key_bad, slot_bad := mock_register(&ctrl_bad)
	defer mock_unregister(slot_bad)

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, werr := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = key_bad},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, werr, Error.None) {
		return
	}
	defer {
		ctrl_release_open(&ctrl_bad)
		destroy(w)
	}

	testing.expect(t, ctrl_wait_open_entered(&ctrl_bad, 2 * time.Second))
	t_wait, wok := publish(w, .Rank, Job_Meta{session_id = 7, gen = 1}, req)
	testing.expect(t, wok)

	ctrl_release_open(&ctrl_bad)
	snap, ok := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok)
	testing.expect_value(t, snap.model_state, request.Model.Off)
	testing.expect_value(t, snap.last_open_error, model.Error.Bad_Format)
	testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
	rec, _ := collector_get(&col, 0)
	testing.expect_value(t, rec.ticket, t_wait)
	testing.expect_value(t, rec.delivery, request.Delivery.Status)
	testing.expect_value(t, rec.status, Result_Status.Failed)
}

// ---------------------------------------------------------------------------
// Test 7: Stop while running, stop while waiting, stop while opening, stop while idle
// ---------------------------------------------------------------------------

@(test)
test_stop_while_running_waiting_opening_and_idle :: proc(t: ^testing.T) {
	cands := []string{"停止", "呈示"}

	// (a) Stop while running: adapter sees cancel, exits, closes adapter, frees running job.
	{
		ctrl := Mock_Control{id = 1, mode = .Wait_Cancel_Or_Release}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		_, pok := publish(w, .Rank, Job_Meta{session_id = 1, gen = 1}, model.Request{
			reading    = "ていし",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, pok)
		testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

		// Stop while running!
		stop(w)
		// Second stop is an idempotent no-op.
		stop(w)

		sync.mutex_lock(&ctrl.mu)
		testing.expect(t, ctrl.saw_cancel_in_score)
		testing.expect_value(t, ctrl.close_calls, 1)
		sync.mutex_unlock(&ctrl.mu)
		destroy(w)
	}

	// (b) Stop while waiting (job queued while slow open is in progress):
	// waiting job is freed immediately, stop waits for open to finish, worker closes adapter.
	{
		ctrl := Mock_Control{id = 2, open_gate = true}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		w, err := start(Options{
			initial = Model_Config{adapter = mock_adapter(), dir = key},
			handoff = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		testing.expect(t, ctrl_wait_open_entered(&ctrl, 2 * time.Second))

		_, pok := publish(w, .Rank, Job_Meta{session_id = 2, gen = 1}, model.Request{
			reading    = "たいき",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, pok)

		Release_On_Stop :: struct {
			w:    ^Worker,
			ctrl: ^Mock_Control,
		}
		// lifetime: `w` and `ctrl` stay alive until `rel_th` is joined before `destroy(w)`.
		rel_th := thread.create_and_start_with_poly_data(
			Release_On_Stop{w = w, ctrl = &ctrl},
			proc(arg: Release_On_Stop) {
				_, _ = wait_for_have(arg.w, 1, 5 * time.Second)
				ctrl_release_open(arg.ctrl)
			},
		)
		if !testing.expect(t, rel_th != nil) {
			ctrl_release_open(&ctrl)
			destroy(w)
			return
		}

		stop(w)
		thread.destroy(rel_th)
		sync.mutex_lock(&ctrl.mu)
		testing.expect_value(t, ctrl.open_calls, 1)
		testing.expect_value(t, ctrl.close_calls, 1)
		testing.expect_value(t, ctrl.score_calls, 0)
		sync.mutex_unlock(&ctrl.mu)
		destroy(w)
	}

	// (c) Stop while waiting (idle worker asleep in cond_wait, started with model Off).
	{
		w, err := start(Options{
			initial = Model_Config{},
			handoff = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		testing.expect_value(t, snapshot(w).model_state, request.Model.Off)
		// Let worker enter cond_wait.
		time.sleep(5 * time.Millisecond)
		destroy(w)
	}
}

// ---------------------------------------------------------------------------
// Test 8: Rapid double reload while opening, Rank displacing Check,
// 3rd failure dropping a waiting job, and start/reload/publish OOM safety
// ---------------------------------------------------------------------------

@(test)
test_double_reload_rank_over_check_third_fail_drop_and_oom :: proc(t: ^testing.T) {
	cands := []string{"候補", "公募"}

	// (a) Rapid double reload while A is blocked in open: B is skipped (never opened),
	// A is closed before C opens, and C becomes Ready at version 3.
	{
		log: Event_Log
		log.events = make([dynamic]Adapter_Event, 0, 16)
		defer delete(log.events)

		ctrl_a := Mock_Control{id = 1, log = &log, open_gate = true}
		ctrl_b := Mock_Control{id = 2, log = &log}
		ctrl_c := Mock_Control{id = 3, log = &log}
		key_a, slot_a := mock_register(&ctrl_a)
		defer mock_unregister(slot_a)
		key_b, slot_b := mock_register(&ctrl_b)
		defer mock_unregister(slot_b)
		key_c, slot_c := mock_register(&ctrl_c)
		defer mock_unregister(slot_c)

		w, err := start(Options{
			initial = Model_Config{adapter = mock_adapter(), dir = key_a},
			handoff = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			ctrl_release_open(&ctrl_a)
			destroy(w)
		}

		testing.expect(t, ctrl_wait_open_entered(&ctrl_a, 2 * time.Second))
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key_b}), Error.None)
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key_c}), Error.None)

		ctrl_release_open(&ctrl_a)
		snap, ok := wait_for_have(w, 3, 2 * time.Second)
		testing.expect(t, ok)
		testing.expect_value(t, snap.model_state, request.Model.Ready)
		testing.expect_value(t, snap.want, u32(3))
		testing.expect_value(t, snap.have, u32(3))

		sync.mutex_lock(&ctrl_b.mu)
		testing.expect_value(t, ctrl_b.open_calls, 0)
		sync.mutex_unlock(&ctrl_b.mu)

		stop(w)
		idx_close_a, idx_open_c := -1, -1
		sync.mutex_lock(&log.mu)
		for ev, i in log.events {
			if ev.id == 1 && ev.kind == .Close && idx_close_a == -1 {
				idx_close_a = i
			}
			if ev.id == 3 && ev.kind == .Open_Start && idx_open_c == -1 {
				idx_open_c = i
			}
		}
		sync.mutex_unlock(&log.mu)
		testing.expect(t, idx_close_a >= 0 && idx_open_c > idx_close_a)
	}

	// (b) Rank displaces running Check (Check -> Drop/Stale, Rank -> Scores),
	// and 3rd consecutive failure while a newer job is waiting drops the waiting job as Failed.
	{
		ctrl := Mock_Control{id = 10, mode = .Wait_Cancel_Or_Release}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			ctrl_release_score(&ctrl)
			destroy(w)
		}

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		// Start a Check request; once running, publish a Rank request.
		t_chk, ok_chk := publish(w, .Check, Job_Meta{session_id = 1, gen = 1, batch = 1}, model.Request{
			reading = "てすと", candidates = cands, deadline = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok_chk)
		testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

		ctrl_set_mode(&ctrl, .Normal)
		t_rnk, ok_rnk := publish(w, .Rank, Job_Meta{session_id = 1, gen = 2, round = 1}, model.Request{
			reading = "てすと", candidates = cands, deadline = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok_rnk)
		testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))

		r0, _ := collector_get(&col, 0)
		r1, _ := collector_get(&col, 1)
		testing.expect_value(t, r0.ticket, t_chk)
		testing.expect_value(t, r0.delivery, request.Delivery.Drop)
		testing.expect_value(t, r0.status, Result_Status.Stale)
		testing.expect_value(t, r1.ticket, t_rnk)
		testing.expect_value(t, r1.delivery, request.Delivery.Scores)
		testing.expect_value(t, r1.status, Result_Status.Scores)

		// Two consecutive failures to reach fails == 2.
		ctrl_set_mode(&ctrl, .Return_Failed)
		for i in 0 ..< 2 {
			_, pok := publish(w, .Rank, Job_Meta{session_id = 1, gen = u32(10 + i)}, model.Request{
				reading = "てすと", candidates = cands, deadline = time.tick_add(time.tick_now(), 5 * time.Second),
			})
			testing.expect(t, pok)
			testing.expect(t, collector_wait_count(&col, 3 + i, 2 * time.Second))
		}
		testing.expect_value(t, snapshot(w).fails, u8(2))

		// 3rd failure while a newer job is waiting in the slot:
		// t_f3 blocks and returns Failed (3rd fail -> model Off + fin.dropped == t_wait).
		ctrl_set_mode(&ctrl, .Block_Then_Failed)
		t_f3, ok_f3 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 20}, model.Request{
			reading = "てすと", candidates = cands, deadline = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok_f3)
		testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

		// Queue t_wait while t_f3 is running.
		t_wait, ok_w := publish(w, .Rank, Job_Meta{session_id = 1, gen = 21}, model.Request{
			reading = "てすと", candidates = cands, deadline = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok_w)

		// Release t_f3 -> finishes Failed (3rd consecutive fail) -> t_f3 is Stale/Drop,
		// t_wait is dropped directly from the waiting slot with Status/Failed, and model is Off.
		ctrl_release_score(&ctrl)
		testing.expect(t, collector_wait_count(&col, 6, 2 * time.Second))

		rf3, _ := collector_get(&col, 4)
		rw, _ := collector_get(&col, 5)
		testing.expect_value(t, rf3.ticket, t_f3)
		testing.expect_value(t, rf3.delivery, request.Delivery.Drop)
		testing.expect_value(t, rf3.status, Result_Status.Stale)
		testing.expect_value(t, rw.ticket, t_wait)
		testing.expect_value(t, rw.delivery, request.Delivery.Status)
		testing.expect_value(t, rw.status, Result_Status.Failed)
		testing.expect_value(t, snapshot(w).model_state, request.Model.Off)
		testing.expect_value(t, snapshot(w).fails, u8(3))
	}

	// (c) OOM in start_with_spawner and reload leaves zero leaks, and reload OOM preserves state (S08a L2).
	{
		ctrl := Mock_Control{id = 11}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		for fail_at in 0 ..< 8 {
			fa := Fail_Allocator{backing = context.allocator, fail_at = fail_at}
			alloc := mem.Allocator{fail_allocator_proc, &fa}
			w, err := start_with_spawner(Options{
				initial   = Model_Config{adapter = mock_adapter(), dir = key},
				allocator = alloc,
			}, failing_spawner)
			testing.expect(t, w == nil)
			if err == .Thread {
				break
			}
			testing.expect_value(t, err, Error.Memory)
		}

		// Reload OOM: allocate worker with a switchable Fail_Allocator, start with slow open,
		// queue a waiting job, then force OOM at every allocation site of `reload` (Open_Spec + dir clone).
		ctrl_hold := Mock_Control{id = 12, open_gate = true}
		key_hold, slot_hold := mock_register(&ctrl_hold)
		defer mock_unregister(slot_hold)

		fa_rel := Fail_Allocator{backing = context.allocator, fail_at = 1_000_000}
		alloc_rel := mem.Allocator{fail_allocator_proc, &fa_rel}

		col_rel: Result_Collector
		collector_init(&col_rel)
		defer collector_destroy(&col_rel)

		w_rel, werr := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key_hold},
			on_result = collector_on_result,
			sink_ctx  = &col_rel,
			handoff   = direct_handoff,
			allocator = alloc_rel,
		})
		if testing.expect_value(t, werr, Error.None) {
			defer {
				ctrl_release_open(&ctrl_hold)
				destroy(w_rel)
			}
			testing.expect(t, ctrl_wait_open_entered(&ctrl_hold, 2 * time.Second))

			t_wait, pok := publish(w_rel, .Rank, Job_Meta{session_id = 9, gen = 1}, model.Request{
				reading    = "はし",
				candidates = cands,
				deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
			})
			testing.expect(t, pok)

			for fail_at in 0 ..< 2 {
				fa_rel.count = 0
				fa_rel.fail_at = fail_at
				rerr := reload(w_rel, Model_Config{adapter = mock_adapter(), dir = key})
				testing.expect_value(t, rerr, Error.Memory)
				snap_after := snapshot(w_rel)
				testing.expect_value(t, snap_after.want, u32(1))
				testing.expect_value(t, snap_after.waiting, t_wait)
			}

			// Restore allocator and let the queued waiting job complete cleanly after open finishes.
			fa_rel.fail_at = 1_000_000
			ctrl_release_open(&ctrl_hold)
			testing.expect(t, collector_wait_count(&col_rel, 1, 2 * time.Second))
			r_kept, _ := collector_get(&col_rel, 0)
			testing.expect_value(t, r_kept.ticket, t_wait)
			testing.expect_value(t, r_kept.status, Result_Status.Scores)
		}
	}

	// (d) result_scores and snapshot string accessor length clamping (S08a L2).
	{
		testing.expect(t, result_scores(nil) == nil)
		res := Result{}
		testing.expect(t, result_scores(&res) == nil)
		res.score_count = 2
		res.scores[0] = model.Score{log_prob = -1.25, diverge_at = -1}
		res.scores[1] = model.Score{log_prob = -2.5, diverge_at = 3}
		sc := result_scores(&res)
		testing.expect_value(t, len(sc), 2)
		testing.expect_value(t, sc[0].log_prob, f32(-1.25))
		testing.expect_value(t, sc[1].diverge_at, i32(3))
		res.score_count = model.MAX_CANDIDATES + 1
		testing.expect(t, result_scores(&res) == nil)

		snap_clamp := Snapshot{
			model_name_len = len(Snapshot{}.model_name_buf) + 99,
			backend_len    = len(Snapshot{}.backend_buf) + 99,
		}
		for i in 0 ..< len(snap_clamp.model_name_buf) {
			snap_clamp.model_name_buf[i] = 'm'
		}
		for i in 0 ..< len(snap_clamp.backend_buf) {
			snap_clamp.backend_buf[i] = 'b'
		}
		testing.expect_value(t, len(snapshot_model_name(&snap_clamp)), len(snap_clamp.model_name_buf))
		testing.expect_value(t, len(snapshot_backend(&snap_clamp)), len(snap_clamp.backend_buf))
		testing.expect_value(t, snapshot_model_name(nil), "")
		testing.expect_value(t, snapshot_backend(nil), "")
	}
}

@(test)
test_lm1_oversized_requests_leave_worker_ready :: proc(t: ^testing.T) {
	// LM1: Three oversized requests (exceeding the open model's token budget) must NEVER
	// count as model failures: the worker stays Ready with fails == 0 and accepts a
	// subsequent valid Rank request.
	tmp_dir, tmp_err := os.make_directory_temp("", "worker-test-lm1-*", context.temp_allocator)
	testing.expect_value(t, tmp_err, nil)
	wpath, _ := filepath.join({tmp_dir, "konbu.weights"}, context.temp_allocator)
	testing.expect(t, model.write_fake_weights(wpath, model.FAKE_ADAPTER_NAME), "write fake weights")
	defer {
		_ = os.remove(wpath)
		_ = os.remove(tmp_dir)
	}

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, err := start(Options{
		initial   = Model_Config{adapter = model.fake_adapter(), dir = tmp_dir},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer destroy(w)

	snap0, ok0 := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok0)
	testing.expect_value(t, snap0.model_state, request.Model.Ready)

	// Publish 3 oversized Check requests (> 240 bytes in fake_adapter).
	huge := make([]u8, 260)
	defer delete(huge)
	for i in 0 ..< len(huge) {
		huge[i] = 'a'
	}
	huge_cands := []string{string(huge), string(huge)}
	for i in 0 ..< 3 {
		tk, pok := publish(w, .Check, Job_Meta{session_id = 1, gen = u32(i + 1), batch = u16(i)}, model.Request{
			reading    = string(huge),
			candidates = huge_cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, pok, "oversized check publish should be accepted while Ready")
		testing.expect(t, tk != 0)
		testing.expect(t, collector_wait_count(&col, i + 1, 2 * time.Second))
		r_over, _ := collector_get(&col, i)
		testing.expect_value(t, r_over.ticket, tk)
		testing.expect_value(t, r_over.delivery, request.Delivery.Status)
		testing.expect_value(t, r_over.status, Result_Status.Too_Long)
		testing.expect_value(t, r_over.score_count, 0)
	}

	snap_after := snapshot(w)
	testing.expect_value(t, snap_after.model_state, request.Model.Ready)
	testing.expect_value(t, snap_after.fails, u8(0))

	// Subsequent normal Rank request MUST still be accepted and return Scores.
	valid_cands := []string{"橋", "箸"}
	tk_ok, pok_ok := publish(w, .Rank, Job_Meta{session_id = 1, gen = 10, round = 1}, model.Request{
		reading    = "はし",
		candidates = valid_cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	})
	testing.expect(t, pok_ok, "valid rank after 3 oversized sentences must be accepted")
	testing.expect(t, tk_ok != 0)
	testing.expect(t, collector_wait_count(&col, 4, 2 * time.Second))
	r_last, _ := collector_get(&col, 3)
	testing.expect_value(t, r_last.ticket, tk_ok)
	testing.expect_value(t, r_last.status, Result_Status.Scores)
	testing.expect_value(t, r_last.score_count, 2)
}

// ---------------------------------------------------------------------------
// Thread-safe failure-injecting allocator & M5 guaranteed-delivery tests
// ---------------------------------------------------------------------------

@(private = "file")
Synced_Fail_Allocator :: struct {
	mu:            sync.Mutex,
	backing:       mem.Allocator,
	fail_all:      bool,
	fail_after_n:  int, // >= 0: allow N allocations, then fail all subsequent
	allocs_seen:   int,
	allocs_failed: int,
}

@(private = "file")
synced_fail_arm_all :: proc(f: ^Synced_Fail_Allocator) {
	sync.mutex_lock(&f.mu)
	f.fail_all = true
	f.fail_after_n = -1
	f.allocs_seen = 0
	f.allocs_failed = 0
	sync.mutex_unlock(&f.mu)
}

@(private = "file")
synced_fail_disarm :: proc(f: ^Synced_Fail_Allocator) {
	sync.mutex_lock(&f.mu)
	f.fail_all = false
	f.fail_after_n = -1
	f.allocs_seen = 0
	f.allocs_failed = 0
	sync.mutex_unlock(&f.mu)
}

@(private = "file")
synced_fail_after :: proc(f: ^Synced_Fail_Allocator, allow_n: int) {
	sync.mutex_lock(&f.mu)
	f.fail_all = false
	f.fail_after_n = allow_n
	f.allocs_seen = 0
	f.allocs_failed = 0
	sync.mutex_unlock(&f.mu)
}

@(private = "file")
synced_fail_counts :: proc(f: ^Synced_Fail_Allocator) -> (seen: int, failed: int) {
	sync.mutex_lock(&f.mu)
	seen = f.allocs_seen
	failed = f.allocs_failed
	sync.mutex_unlock(&f.mu)
	return
}

@(private = "file")
synced_fail_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := (^Synced_Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		should_fail := false
		sync.mutex_lock(&f.mu)
		f.allocs_seen += 1
		if f.fail_all {
			should_fail = true
		} else if f.fail_after_n == 0 {
			should_fail = true
		} else if f.fail_after_n > 0 {
			f.fail_after_n -= 1
		}
		if should_fail {
			f.allocs_failed += 1
		}
		sync.mutex_unlock(&f.mu)
		if should_fail {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

@(private = "file")
assert_exact_single_deliveries :: proc(t: ^testing.T, col: ^Result_Collector, expected: []u32) {
	sync.mutex_lock(&col.mu)
	defer sync.mutex_unlock(&col.mu)

	testing.expect_value(t, len(col.items), len(expected))
	testing.expect_value(t, col.freed, len(expected))
	for want in expected {
		hits := 0
		for item in col.items {
			if item.ticket == want {
				hits += 1
			}
		}
		testing.expect_value(t, hits, 1)
	}
}

@(test)
test_m5_publish_refuses_on_reservation_oom_and_normal_completion :: proc(t: ^testing.T) {
	ctrl := Mock_Control{id = 1, mode = .Normal}
	key, slot := mock_register(&ctrl)
	defer mock_unregister(slot)

	fa := Synced_Fail_Allocator{backing = context.allocator, fail_after_n = -1}
	alloc := mem.Allocator{synced_fail_allocator_proc, &fa}

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, err := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = key},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
		allocator = alloc,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer {
		synced_fail_disarm(&fa)
		destroy(w)
	}

	_, ok := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok)

	cands := []string{"候補一", "候補二"}
	req := model.Request{
		left       = "前の文",
		right      = "後の文",
		reading    = "こうほ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	}

	// Exhaustively fail every allocation index inside publish (Job, pre-reserved Result,
	// left, right, reading, candidates slice, candidate strings). Publish must refuse
	// each one cleanly without mutating slots, and the first index that succeeds must
	// deliver its result with ZERO further allocations (fail_after_n is already 0!).
	accepted_ticket: u32 = 0
	refused_count := 0
	for allow in 0 ..< 16 {
		synced_fail_after(&fa, allow)
		tk, pok := publish(w, .Rank, Job_Meta{session_id = 1, gen = u32(allow + 1), round = 1}, req)
		if !pok {
			refused_count += 1
			testing.expect_value(t, tk, u32(0))
			testing.expect_value(t, snapshot(w).waiting, u32(0))
			_, failed := synced_fail_counts(&fa)
			testing.expect(t, failed > 0)
			continue
		}
		accepted_ticket = tk
		break
	}
	// Job + Result + left + right + reading + candidates slice + 2 candidate strings = 8 allocs.
	testing.expect_value(t, refused_count, 8)
	testing.expect(t, accepted_ticket != 0)

	// Allocator is STILL armed to fail every allocation (fail_after_n == 0).
	testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
	rec, got := collector_get(&col, 0)
	testing.expect(t, got)
	testing.expect_value(t, rec.ticket, accepted_ticket)
	testing.expect_value(t, rec.delivery, request.Delivery.Scores)
	testing.expect_value(t, rec.status, Result_Status.Scores)
	testing.expect_value(t, rec.score_count, 2)
	_, failed_after := synced_fail_counts(&fa)
	testing.expect_value(t, failed_after, 0)

	// Explicitly arm fail_all after a normal publish and confirm completion still delivers cleanly.
	synced_fail_disarm(&fa)
	ctrl_set_mode(&ctrl, .Wait_Cancel_Or_Release)
	t2, ok2 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 100, round = 1}, req)
	testing.expect(t, ok2)
	testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))
	synced_fail_arm_all(&fa)
	ctrl_release_score(&ctrl)
	testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))
	rec2, _ := collector_get(&col, 1)
	testing.expect_value(t, rec2.ticket, t2)
	testing.expect_value(t, rec2.delivery, request.Delivery.Scores)
	testing.expect_value(t, rec2.status, Result_Status.Scores)
	testing.expect_value(t, rec2.score_count, 2)
	seen_normal, failed_normal := synced_fail_counts(&fa)
	testing.expect_value(t, seen_normal, 0)
	testing.expect_value(t, failed_normal, 0)

	expected := []u32{accepted_ticket, t2}
	assert_exact_single_deliveries(t, &col, expected)
}

@(test)
test_m5_reload_failed_open_and_third_failure_under_failing_allocator :: proc(t: ^testing.T) {
	cands := []string{"橋", "箸"}
	req := model.Request{
		reading    = "はし",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
	}

	// (a) Reload under failing allocator:
	//     1. OOM inside reload itself returns .Memory and leaves waiting job intact.
	//     2. Reload succeeding in make_open_spec then failing ALL subsequent allocs still
	//        delivers both the synchronously dropped waiting job (Cancelled) and the
	//        running job (Stale/Cancelled) with zero allocations.
	{
		ctrl := Mock_Control{id = 1, mode = .Wait_Cancel_Or_Release}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		fa := Synced_Fail_Allocator{backing = context.allocator, fail_after_n = -1}
		alloc := mem.Allocator{synced_fail_allocator_proc, &fa}

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
			allocator = alloc,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			synced_fail_disarm(&fa)
			ctrl_release_score(&ctrl)
			destroy(w)
		}

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		// Publish running job t_run and waiting job t_wait.
		t_run, ok_r := publish(w, .Rank, Job_Meta{session_id = 10, gen = 1, round = 1}, req)
		testing.expect(t, ok_r)
		testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

		t_wait, ok_w := publish(w, .Rank, Job_Meta{session_id = 10, gen = 2, round = 1}, req)
		testing.expect(t, ok_w)

		// OOM inside reload: refuses reload without losing t_wait.
		synced_fail_arm_all(&fa)
		testing.expect_value(t, reload(w, Model_Config{}), Error.Memory)
		testing.expect_value(t, snapshot(w).waiting, t_wait)
		testing.expect_value(t, collector_len(&col), 0)

		// Allow ONLY the 1 allocation for Open_Spec inside reload(Model_Config{}),
		// then fail EVERY subsequent allocation.
		synced_fail_after(&fa, 1)
		testing.expect_value(t, reload(w, Model_Config{}), Error.None)

		// t_wait is delivered synchronously on calling thread with zero extra allocs.
		testing.expect(t, collector_len(&col) >= 1)
		// t_run finishes on worker thread with zero extra allocs.
		testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))
		_, ok_off := wait_for_have(w, 2, 2 * time.Second)
		testing.expect(t, ok_off)
		testing.expect_value(t, snapshot(w).model_state, request.Model.Off)

		_, failed_reload := synced_fail_counts(&fa)
		testing.expect_value(t, failed_reload, 0)

		// Verify statuses for t_wait (Cancelled) and t_run (Stale, since superseded by t_wait).
		for i in 0 ..< collector_len(&col) {
			r, _ := collector_get(&col, i)
			if r.ticket == t_wait {
				testing.expect_value(t, r.delivery, request.Delivery.Status)
				testing.expect_value(t, r.status, Result_Status.Cancelled)
			} else if r.ticket == t_run {
				testing.expect_value(t, r.delivery, request.Delivery.Drop)
				testing.expect_value(t, r.status, Result_Status.Stale)
			}
		}

		// Also verify a non-superseded running job cancelled by reload under failing allocator.
		synced_fail_disarm(&fa)
		ctrl_set_mode(&ctrl, .Wait_Cancel_Or_Release)
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key}), Error.None)
		_, ok_ready := wait_for_have(w, 3, 2 * time.Second)
		testing.expect(t, ok_ready)

		t_run2, ok_r2 := publish(w, .Rank, Job_Meta{session_id = 10, gen = 3, round = 1}, req)
		testing.expect(t, ok_r2)
		testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

		synced_fail_after(&fa, 1) // only Open_Spec for Model_Config{}
		testing.expect_value(t, reload(w, Model_Config{}), Error.None)
		testing.expect(t, collector_wait_count(&col, 3, 2 * time.Second))
		r2, _ := collector_get(&col, 2)
		testing.expect_value(t, r2.ticket, t_run2)
		testing.expect_value(t, r2.delivery, request.Delivery.Status)
		testing.expect_value(t, r2.status, Result_Status.Cancelled)

		expected := []u32{t_wait, t_run, t_run2}
		assert_exact_single_deliveries(t, &col, expected)
	}

	// (b) Failed open under failing allocator (both explicit adapter open error and OOM open error):
	//     waiting job is delivered as Status/Failed with zero allocations.
	{
		for case_idx in 0 ..< 2 {
			ctrl_open := Mock_Control{
				id        = u32(20 + case_idx),
				open_gate = true,
				open_fail = .Bad_Format if case_idx == 0 else .None, // case 1 fails inside mock_open via OOM!
			}
			key_open, slot_open := mock_register(&ctrl_open)
			defer mock_unregister(slot_open)

			fa := Synced_Fail_Allocator{backing = context.allocator, fail_after_n = -1}
			alloc := mem.Allocator{synced_fail_allocator_proc, &fa}

			col: Result_Collector
			collector_init(&col)
			defer collector_destroy(&col)

			w, err := start(Options{
				initial   = Model_Config{adapter = mock_adapter(), dir = key_open},
				on_result = collector_on_result,
				sink_ctx  = &col,
				handoff   = direct_handoff,
				allocator = alloc,
			})
			if !testing.expect_value(t, err, Error.None) {
				return
			}
			defer {
				synced_fail_disarm(&fa)
				ctrl_release_open(&ctrl_open)
				destroy(w)
			}

			testing.expect(t, ctrl_wait_open_entered(&ctrl_open, 2 * time.Second))
			t_wait, ok_w := publish(w, .Rank, Job_Meta{session_id = 20, gen = 1, round = 1}, req)
			testing.expect(t, ok_w)

			// Arm fail_all BEFORE releasing open!
			synced_fail_arm_all(&fa)
			ctrl_release_open(&ctrl_open)

			snap, ok_s := wait_for_have(w, 1, 2 * time.Second)
			testing.expect(t, ok_s)
			testing.expect_value(t, snap.model_state, request.Model.Off)
			if case_idx == 0 {
				testing.expect_value(t, snap.last_open_error, model.Error.Bad_Format)
			} else {
				testing.expect_value(t, snap.last_open_error, model.Error.Memory)
			}

			testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
			rec, _ := collector_get(&col, 0)
			testing.expect_value(t, rec.ticket, t_wait)
			testing.expect_value(t, rec.delivery, request.Delivery.Status)
			testing.expect_value(t, rec.status, Result_Status.Failed)

			expected := []u32{t_wait}
			assert_exact_single_deliveries(t, &col, expected)
		}

		// Reload-to-none while previous open is still blocked: a job published after
		// reload-to-none waits in Loading, then handle_open(is_none=true) drops it as
		// Cancelled with ZERO allocations.
		{
			ctrl_open := Mock_Control{id = 25, open_gate = true}
			key_open, slot_open := mock_register(&ctrl_open)
			defer mock_unregister(slot_open)

			fa := Synced_Fail_Allocator{backing = context.allocator, fail_after_n = -1}
			alloc := mem.Allocator{synced_fail_allocator_proc, &fa}

			col: Result_Collector
			collector_init(&col)
			defer collector_destroy(&col)

			w, err := start(Options{
				initial   = Model_Config{adapter = mock_adapter(), dir = key_open},
				on_result = collector_on_result,
				sink_ctx  = &col,
				handoff   = direct_handoff,
				allocator = alloc,
			})
			if !testing.expect_value(t, err, Error.None) {
				return
			}
			defer {
				synced_fail_disarm(&fa)
				ctrl_release_open(&ctrl_open)
				destroy(w)
			}

			testing.expect(t, ctrl_wait_open_entered(&ctrl_open, 2 * time.Second))
			testing.expect_value(t, reload(w, Model_Config{}), Error.None)
			t_none_wait, ok_nw := publish(w, .Rank, Job_Meta{session_id = 25, gen = 1, round = 1}, req)
			testing.expect(t, ok_nw)

			synced_fail_arm_all(&fa)
			ctrl_release_open(&ctrl_open)

			snap, ok_s := wait_for_have(w, 2, 2 * time.Second)
			testing.expect(t, ok_s)
			testing.expect_value(t, snap.model_state, request.Model.Off)
			testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
			rec, _ := collector_get(&col, 0)
			testing.expect_value(t, rec.ticket, t_none_wait)
			testing.expect_value(t, rec.delivery, request.Delivery.Status)
			testing.expect_value(t, rec.status, Result_Status.Cancelled)

			expected := []u32{t_none_wait}
			assert_exact_single_deliveries(t, &col, expected)
		}
	}

	// (c) Third consecutive failure while a newer job is waiting, under failing allocator:
	//     BOTH the 3rd-failure running job (Drop/Stale) and the dropped waiting job (Status/Failed)
	//     are delivered exactly once with ZERO allocations.
	{
		ctrl := Mock_Control{id = 30, mode = .Return_Failed}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		fa := Synced_Fail_Allocator{backing = context.allocator, fail_after_n = -1}
		alloc := mem.Allocator{synced_fail_allocator_proc, &fa}

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
			allocator = alloc,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			synced_fail_disarm(&fa)
			ctrl_release_score(&ctrl)
			destroy(w)
		}

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		// First two consecutive failures -> fails == 2.
		t_f1, ok1 := publish(w, .Rank, Job_Meta{session_id = 30, gen = 1, round = 1}, req)
		testing.expect(t, ok1)
		testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))

		t_f2, ok2 := publish(w, .Rank, Job_Meta{session_id = 30, gen = 2, round = 1}, req)
		testing.expect(t, ok2)
		testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))
		testing.expect_value(t, snapshot(w).fails, u8(2))

		// 3rd failure while a newer job waits in the slot.
		ctrl_set_mode(&ctrl, .Block_Then_Failed)
		t_f3, ok3 := publish(w, .Rank, Job_Meta{session_id = 30, gen = 3, round = 1}, req)
		testing.expect(t, ok3)
		testing.expect(t, ctrl_wait_score_entered(&ctrl, 2 * time.Second))

		t_wait, ok4 := publish(w, .Rank, Job_Meta{session_id = 30, gen = 4, round = 1}, req)
		testing.expect(t, ok4)

		// Arm fail_all BEFORE releasing t_f3!
		synced_fail_arm_all(&fa)
		ctrl_release_score(&ctrl)

		testing.expect(t, collector_wait_count(&col, 4, 2 * time.Second))
		rf3, _ := collector_get(&col, 2)
		rw, _ := collector_get(&col, 3)
		testing.expect_value(t, rf3.ticket, t_f3)
		testing.expect_value(t, rf3.delivery, request.Delivery.Drop)
		testing.expect_value(t, rf3.status, Result_Status.Stale)
		testing.expect_value(t, rw.ticket, t_wait)
		testing.expect_value(t, rw.delivery, request.Delivery.Status)
		testing.expect_value(t, rw.status, Result_Status.Failed)
		testing.expect_value(t, snapshot(w).model_state, request.Model.Off)
		testing.expect_value(t, snapshot(w).fails, u8(3))

		seen_f3, failed_f3 := synced_fail_counts(&fa)
		testing.expect_value(t, seen_f3, 0)
		testing.expect_value(t, failed_f3, 0)

		expected := []u32{t_f1, t_f2, t_f3, t_wait}
		assert_exact_single_deliveries(t, &col, expected)
	}
}

// ---------------------------------------------------------------------------
// LM4: From the moment a model change is accepted, requests get the deadline
// of the new model (both directions, at initial startup, and after two quick changes).
// ---------------------------------------------------------------------------

@(private = "file")
mock_adapter_with_deadline :: proc(dl_ms: u16) -> model.Adapter {
	adp := mock_adapter()
	adp.rank_deadline_ms = dl_ms
	return adp
}

@(test)
test_lm4_model_change_updates_rank_deadline_immediately :: proc(t: ^testing.T) {
	cands := []string{"変換", "返還"}

	// (a) Switching 200 ms model -> 60 ms model: while the 60 ms model is still Loading,
	//     rank_deadline_ms(w) must immediately report 60 (not 200), so a request published
	//     during Loading and delayed by 80 ms expires as Deadline.
	{
		ctrl_200 := Mock_Control{id = 41, rank_deadline_ms = 200}
		ctrl_60 := Mock_Control{id = 42, rank_deadline_ms = 60, open_gate = true}
		key_200, slot_200 := mock_register(&ctrl_200)
		defer mock_unregister(slot_200)
		key_60, slot_60 := mock_register(&ctrl_60)
		defer mock_unregister(slot_60)

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter_with_deadline(200), dir = key_200},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			ctrl_release_open(&ctrl_60)
			destroy(w)
		}

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)
		testing.expect_value(t, rank_deadline_ms(w), u16(200))

		// Reload to 60 ms model; its open is gated.
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter_with_deadline(60), dir = key_60}), Error.None)
		testing.expect(t, ctrl_wait_open_entered(&ctrl_60, 2 * time.Second))

		// Immediately during Loading, desired deadline MUST already be 60 ms (loaded info stays distinct).
		dl_ms := rank_deadline_ms(w)
		testing.expect_value(t, dl_ms, u16(60))
		testing.expect_value(t, snapshot(w).want_rank_deadline_ms, u16(60))

		t1, pok := publish(w, .Rank, Job_Meta{session_id = 41, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), time.Duration(dl_ms) * time.Millisecond),
		})
		testing.expect(t, pok)

		// Hold open for 80 ms (> 60 ms, < 200 ms) then release.
		time.sleep(80 * time.Millisecond)
		ctrl_release_open(&ctrl_60)

		testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
		rec, _ := collector_get(&col, 0)
		testing.expect_value(t, rec.ticket, t1)
		testing.expect_value(t, rec.delivery, request.Delivery.Status)
		testing.expect_value(t, rec.status, Result_Status.Deadline)
		testing.expect_value(t, rec.score_count, 0)
	}

	// (b) Switching 60 ms model -> 200 ms model: while the 200 ms model is still Loading,
	//     rank_deadline_ms(w) must immediately report 200 (not 60), so a request published
	//     during Loading and delayed by 80 ms remains eligible and returns Scores.
	{
		ctrl_60 := Mock_Control{id = 43, rank_deadline_ms = 60}
		ctrl_200 := Mock_Control{id = 44, rank_deadline_ms = 200, open_gate = true}
		key_60, slot_60 := mock_register(&ctrl_60)
		defer mock_unregister(slot_60)
		key_200, slot_200 := mock_register(&ctrl_200)
		defer mock_unregister(slot_200)

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter_with_deadline(60), dir = key_60},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			ctrl_release_open(&ctrl_200)
			destroy(w)
		}

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)
		testing.expect_value(t, rank_deadline_ms(w), u16(60))

		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter_with_deadline(200), dir = key_200}), Error.None)
		testing.expect(t, ctrl_wait_open_entered(&ctrl_200, 2 * time.Second))

		dl_ms := rank_deadline_ms(w)
		testing.expect_value(t, dl_ms, u16(200))
		testing.expect_value(t, snapshot(w).want_rank_deadline_ms, u16(200))

		t1, pok := publish(w, .Rank, Job_Meta{session_id = 43, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), time.Duration(dl_ms) * time.Millisecond),
		})
		testing.expect(t, pok)

		// Hold open for 80 ms (> 60 ms, < 200 ms) then release -> must still succeed!
		time.sleep(80 * time.Millisecond)
		ctrl_release_open(&ctrl_200)

		testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
		rec, _ := collector_get(&col, 0)
		testing.expect_value(t, rec.ticket, t1)
		testing.expect_value(t, rec.delivery, request.Delivery.Scores)
		testing.expect_value(t, rec.status, Result_Status.Scores)
		testing.expect_value(t, rec.score_count, 2)
	}

	// (c) Initial startup with a 200 ms model gated in Loading: rank_deadline_ms(w) must
	//     already be 200 ms at start (not default 60 ms), so an 80 ms open delay still scores.
	{
		ctrl_init := Mock_Control{id = 45, rank_deadline_ms = 200, open_gate = true}
		key_init, slot_init := mock_register(&ctrl_init)
		defer mock_unregister(slot_init)

		col: Result_Collector
		collector_init(&col)
		defer collector_destroy(&col)

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter_with_deadline(200), dir = key_init},
			on_result = collector_on_result,
			sink_ctx  = &col,
			handoff   = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			ctrl_release_open(&ctrl_init)
			destroy(w)
		}

		testing.expect(t, ctrl_wait_open_entered(&ctrl_init, 2 * time.Second))
		dl_ms := rank_deadline_ms(w)
		testing.expect_value(t, dl_ms, u16(200))
		testing.expect_value(t, snapshot(w).rank_deadline_ms, u16(0))
		testing.expect_value(t, snapshot(w).want_rank_deadline_ms, u16(200))

		t1, pok := publish(w, .Rank, Job_Meta{session_id = 45, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), time.Duration(dl_ms) * time.Millisecond),
		})
		testing.expect(t, pok)

		time.sleep(80 * time.Millisecond)
		ctrl_release_open(&ctrl_init)

		testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))
		rec, _ := collector_get(&col, 0)
		testing.expect_value(t, rec.ticket, t1)
		testing.expect_value(t, rec.delivery, request.Delivery.Scores)
		testing.expect_value(t, rec.status, Result_Status.Scores)
		testing.expect_value(t, rec.score_count, 2)
	}

	// (d) Two quick model changes while opening: only the last desired budget survives
	//     (tested in both directions: 60 -> 200 -> 60 and 200 -> 60 -> 200).
	{
		ctrl_a := Mock_Control{id = 46, rank_deadline_ms = 60, open_gate = true}
		ctrl_b := Mock_Control{id = 47, rank_deadline_ms = 200}
		ctrl_c := Mock_Control{id = 48, rank_deadline_ms = 60}
		key_a, slot_a := mock_register(&ctrl_a)
		defer mock_unregister(slot_a)
		key_b, slot_b := mock_register(&ctrl_b)
		defer mock_unregister(slot_b)
		key_c, slot_c := mock_register(&ctrl_c)
		defer mock_unregister(slot_c)

		w, err := start(Options{
			initial = Model_Config{adapter = mock_adapter_with_deadline(60), dir = key_a},
			handoff = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer {
			ctrl_release_open(&ctrl_a)
			destroy(w)
		}

		testing.expect(t, ctrl_wait_open_entered(&ctrl_a, 2 * time.Second))
		testing.expect_value(t, rank_deadline_ms(w), u16(60))

		// Quick change 1: -> 200 ms.
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter_with_deadline(200), dir = key_b}), Error.None)
		testing.expect_value(t, rank_deadline_ms(w), u16(200))

		// Quick change 2: -> 60 ms (overrides 200 ms immediately).
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter_with_deadline(60), dir = key_c}), Error.None)
		testing.expect_value(t, rank_deadline_ms(w), u16(60))

		ctrl_release_open(&ctrl_a)
		snap, ok := wait_for_have(w, 3, 2 * time.Second)
		testing.expect(t, ok)
		testing.expect_value(t, snap.model_state, request.Model.Ready)
		testing.expect_value(t, rank_deadline_ms(w), u16(60))

		// Now rapid 60 -> 60 -> 200 from Ready!
		ctrl_d := Mock_Control{id = 49, rank_deadline_ms = 60, open_gate = true}
		ctrl_e := Mock_Control{id = 50, rank_deadline_ms = 200}
		key_d, slot_d := mock_register(&ctrl_d)
		defer mock_unregister(slot_d)
		key_e, slot_e := mock_register(&ctrl_e)
		defer mock_unregister(slot_e)
		defer ctrl_release_open(&ctrl_d)

		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter_with_deadline(60), dir = key_d}), Error.None)
		testing.expect(t, ctrl_wait_open_entered(&ctrl_d, 2 * time.Second))
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter_with_deadline(200), dir = key_e}), Error.None)
		testing.expect_value(t, rank_deadline_ms(w), u16(200))

		ctrl_release_open(&ctrl_d)
		snap5, ok5 := wait_for_have(w, 5, 2 * time.Second)
		testing.expect(t, ok5)
		testing.expect_value(t, snap5.model_state, request.Model.Ready)
		testing.expect_value(t, rank_deadline_ms(w), u16(200))
	}

	// (e) Validation: if the opened adapter reports a rank_deadline_ms that disagrees with
	//     the requested static budget, handle_open closes it and enters Off with Wrong_Model.
	{
		ctrl_mismatch := Mock_Control{id = 51, rank_deadline_ms = 200}
		key_mm, slot_mm := mock_register(&ctrl_mismatch)
		defer mock_unregister(slot_mm)

		w, err := start(Options{
			initial = Model_Config{adapter = mock_adapter_with_deadline(60), dir = key_mm},
			handoff = direct_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer destroy(w)

		snap, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)
		testing.expect_value(t, snap.model_state, request.Model.Off)
		testing.expect_value(t, snap.last_open_error, model.Error.Wrong_Model)
		sync.mutex_lock(&ctrl_mismatch.mu)
		testing.expect_value(t, ctrl_mismatch.open_calls, 1)
		testing.expect_value(t, ctrl_mismatch.close_calls, 1)
		sync.mutex_unlock(&ctrl_mismatch.mu)
	}
}

@(private = "file")
Gen_Mock_State :: struct {
	mu:               sync.Mutex,
	cond:             sync.Cond,
	gen_calls:        int,
	gen_entered:      bool,
	gen_gate:         bool,
	gen_released:     bool,
	gen_status:       model.Status,
	gen_saw_cancel:   bool,
	score_calls:      int,
	score_skip_flags: [8]bool,
}

@(private = "file")
g_gen_mock_state: ^Gen_Mock_State

@(private = "file")
gen_mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = dir
	_ = allocator
	return model.Handle(g_gen_mock_state), .None
}

@(private = "file")
gen_mock_close :: proc(h: model.Handle) {
	_ = h
}

@(private = "file")
gen_mock_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "gen-mock", max_tokens = 256, backend = "fake", rank_deadline_ms = 200}
}

@(private = "file")
gen_mock_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	st := cast(^Gen_Mock_State)rawptr(h)
	if st != nil {
		sync.mutex_lock(&st.mu)
		if st.score_calls < len(st.score_skip_flags) {
			st.score_skip_flags[st.score_calls] = r.allow_self_lm_skip
		}
		st.score_calls += 1
		sync.mutex_unlock(&st.mu)
	}
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return .Cancelled
	}
	for i in 0 ..< len(out) {
		out[i] = model.Score{log_prob = -1.0 - f32(i), kkc_log_prob = -1.0 - f32(i), has_kkc_log_prob = true, diverge_at = 0}
	}
	return .Done
}

@(private = "file")
gen_mock_generate :: proc(
	h: model.Handle,
	r: model.Generate_Request,
	cancel: ^u32,
	out: []model.Generated_Candidate,
	allocator: runtime.Allocator,
) -> (int, model.Status) {
	_ = r
	st := cast(^Gen_Mock_State)rawptr(h)
	sync.mutex_lock(&st.mu)
	st.gen_calls += 1
	st.gen_entered = true
	sync.cond_broadcast(&st.cond)
	for st.gen_gate && !st.gen_released {
		if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
			st.gen_saw_cancel = true
			sync.mutex_unlock(&st.mu)
			return 0, .Cancelled
		}
		_ = sync.cond_wait_with_timeout(&st.cond, &st.mu, 5 * time.Millisecond)
	}
	want_st := st.gen_status
	sync.mutex_unlock(&st.mu)

	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return 0, .Cancelled
	}
	if want_st != .Done {
		return 0, want_st
	}
	if len(out) == 0 {
		return 0, .Done
	}
	s0, e0 := strings.clone("変換候補A", allocator)
	if e0 != .None {
		return 0, .Failed
	}
	out[0] = model.Generated_Candidate{surface = s0, log_prob = -0.5}
	return 1, .Done
}

@(test)
test_g2_worker_score_then_generate_cancel_and_late :: proc(t: ^testing.T) {
	adp := model.Adapter{
		name             = "gen-mock",
		rank_deadline_ms = 200,
		open             = gen_mock_open,
		close            = gen_mock_close,
		info             = gen_mock_info,
		score            = gen_mock_score,
		generate         = gen_mock_generate,
	}

	Gen_Capture :: struct {
		mu:       sync.Mutex,
		cond:     sync.Cond,
		count:    int,
		statuses: [8]Result_Status,
		dels:     [8]request.Delivery,
		gen_cnts: [8]int,
		tickets:  [8]u32,
	}
	on_res :: proc(res: ^Result, ctx: rawptr) {
		defer free_result(res)
		cap := cast(^Gen_Capture)ctx
		sync.mutex_lock(&cap.mu)
		if cap.count < len(cap.statuses) {
			idx := cap.count
			cap.statuses[idx] = res.status
			cap.dels[idx] = res.delivery
			cap.gen_cnts[idx] = len(result_generated(res))
			cap.tickets[idx] = res.ticket
			cap.count += 1
		}
		sync.cond_broadcast(&cap.cond)
		sync.mutex_unlock(&cap.mu)
	}
	wait_cnt :: proc(cap: ^Gen_Capture, want: int) -> bool {
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&cap.mu)
		defer sync.mutex_unlock(&cap.mu)
		for cap.count < want {
			rem := time.tick_diff(time.tick_now(), dl)
			if rem <= 0 do return false
			_ = sync.cond_wait_with_timeout(&cap.cond, &cap.mu, rem)
		}
		return true
	}

	gst := Gen_Mock_State{gen_status = .Done}
	g_gen_mock_state = &gst
	defer { g_gen_mock_state = nil }

	cap: Gen_Capture
	w, err := start(Options{
		initial   = Model_Config{adapter = adp, dir = "mock"},
		on_result = on_res,
		sink_ctx  = &cap,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer destroy(w)

	_, ok_open := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok_open)

	cands := []string{"橋", "箸"}
	req := model.Request{reading = "はし", candidates = cands}

	// 1. Score then generate succeeds and delivers generated candidates.
	t1, ok1 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 1, round = 1, allow_generate = true, num_beams = 2}, req)
	testing.expect(t, ok1)
	testing.expect(t, wait_cnt(&cap, 1))
	testing.expect_value(t, cap.tickets[0], t1)
	testing.expect_value(t, cap.dels[0], request.Delivery.Scores)
	testing.expect_value(t, cap.statuses[0], Result_Status.Scores)
	testing.expect_value(t, cap.gen_cnts[0], 1)

	// 2. Late deadline during generation delivers Status/Deadline with 0 generated candidates and 0 fails.
	sync.mutex_lock(&gst.mu)
	gst.gen_status = .Deadline
	sync.mutex_unlock(&gst.mu)

	t2, ok2 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 2, round = 1, allow_generate = true, num_beams = 2}, req)
	testing.expect(t, ok2)
	testing.expect(t, wait_cnt(&cap, 2))
	testing.expect_value(t, cap.tickets[1], t2)
	testing.expect_value(t, cap.dels[1], request.Delivery.Status)
	testing.expect_value(t, cap.statuses[1], Result_Status.Deadline)
	testing.expect_value(t, cap.gen_cnts[1], 0)
	testing.expect_value(t, snapshot(w).fails, u8(0))

	// 3. Cancellation during generation by newer publish drops superseded ticket and completes newer ticket.
	sync.mutex_lock(&gst.mu)
	gst.gen_status = .Done
	gst.gen_gate = true
	gst.gen_released = false
	gst.gen_entered = false
	gst.gen_saw_cancel = false
	sync.mutex_unlock(&gst.mu)

	t3, ok3 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 3, round = 1, allow_generate = true, num_beams = 2}, req)
	testing.expect(t, ok3)

	// Wait until worker is inside generate().
	entered := false
	dl_ent := time.tick_add(time.tick_now(), 2 * time.Second)
	sync.mutex_lock(&gst.mu)
	for !gst.gen_entered {
		rem := time.tick_diff(time.tick_now(), dl_ent)
		if rem <= 0 do break
		_ = sync.cond_wait_with_timeout(&gst.cond, &gst.mu, rem)
	}
	entered = gst.gen_entered
	sync.mutex_unlock(&gst.mu)
	testing.expect(t, entered)

	// Publish newer request while t3 is generating; release gate for t4.
	t4, ok4 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 4, round = 1, allow_generate = false}, req)
	testing.expect(t, ok4)
	testing.expect(t, wait_cnt(&cap, 4))

	sync.mutex_lock(&gst.mu)
	saw_cancel := gst.gen_saw_cancel
	sync.mutex_unlock(&gst.mu)
	testing.expect(t, saw_cancel)
	testing.expect_value(t, cap.tickets[2], t3)
	testing.expect_value(t, cap.dels[2], request.Delivery.Drop)
	testing.expect_value(t, cap.statuses[2], Result_Status.Stale)
	testing.expect_value(t, cap.gen_cnts[2], 0)
	testing.expect_value(t, cap.tickets[3], t4)
	testing.expect_value(t, cap.dels[3], request.Delivery.Scores)
	testing.expect_value(t, cap.statuses[3], Result_Status.Scores)
}

@(test)
test_g3_worker_forwards_allow_self_lm_skip :: proc(t: ^testing.T) {
	adp := model.Adapter{
		name             = "gen-mock",
		rank_deadline_ms = 200,
		open             = gen_mock_open,
		close            = gen_mock_close,
		info             = gen_mock_info,
		score            = gen_mock_score,
	}

	gst := Gen_Mock_State{gen_status = .Done}
	g_gen_mock_state = &gst
	defer { g_gen_mock_state = nil }

	col: Result_Collector
	collector_init(&col)
	defer collector_destroy(&col)

	w, err := start(Options{
		initial   = Model_Config{adapter = adp, dir = "mock"},
		on_result = collector_on_result,
		sink_ctx  = &col,
		handoff   = direct_handoff,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer destroy(w)

	_, ok_open := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok_open)

	cands := []string{"橋", "箸"}
	req_skip := model.Request{
		reading            = "はし",
		candidates         = cands,
		allow_self_lm_skip = true,
	}
	t1, ok1 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 1, round = 1}, req_skip)
	testing.expect(t, ok1)
	testing.expect(t, collector_wait_count(&col, 1, 2 * time.Second))

	req_noskip := model.Request{
		reading            = "はし",
		candidates         = cands,
		allow_self_lm_skip = false,
	}
	t2, ok2 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 2, round = 2}, req_noskip)
	testing.expect(t, ok2)
	testing.expect(t, collector_wait_count(&col, 2, 2 * time.Second))

	r1, g1 := collector_get(&col, 0)
	r2, g2 := collector_get(&col, 1)
	testing.expect(t, g1 && g2)
	testing.expect_value(t, r1.ticket, t1)
	testing.expect_value(t, r1.status, Result_Status.Scores)
	testing.expect_value(t, r2.ticket, t2)
	testing.expect_value(t, r2.status, Result_Status.Scores)

	sync.mutex_lock(&gst.mu)
	calls := gst.score_calls
	skip0 := gst.score_skip_flags[0]
	skip1 := gst.score_skip_flags[1]
	sync.mutex_unlock(&gst.mu)

	testing.expect_value(t, calls, 2)
	testing.expect(t, skip0)
	testing.expect(t, !skip1)
}

@(test)
test_final_fixes_worker_gated_verified_scored_generation :: proc(t: ^testing.T) {
	Gated_State :: struct {
		mu:                     sync.Mutex,
		cond:                   sync.Cond,
		gen_calls:              int,
		score_calls:            int,
		last_draft_buf:         [64]u8,
		last_draft_len:         int,
		last_beams:             int,
		last_novel_used_kkc:    bool,
		novel_score_status:     model.Status,
		novel_gate:             bool,
		novel_entered:          bool,
		novel_saw_cancel:       bool,
		gate_allow:             bool,
	}

	g_state: Gated_State
	g_state.novel_score_status = .Done
	g_state.gate_allow = true

	@(static) s_gs: ^Gated_State
	s_gs = &g_state
	defer { s_gs = nil }

	open_fn :: proc(dir: string, alloc: runtime.Allocator) -> (model.Handle, model.Error) {
		_ = dir
		_ = alloc
		return model.Handle(rawptr(s_gs)), .None
	}
	close_fn :: proc(h: model.Handle) { _ = h }
	info_fn :: proc(h: model.Handle) -> model.Info {
		_ = h
		return model.Info{name = "gated-gen", max_tokens = 256, backend = "mock", rank_deadline_ms = 200}
	}
	score_fn :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		st := (^Gated_State)(h)
		sync.mutex_lock(&st.mu)
		st.score_calls += 1
		is_novel := len(r.candidates) == 1 && r.candidates[0] == "端"
		if is_novel {
			st.last_novel_used_kkc = len(r.known_kkc_log_probs) == 1
			if st.novel_gate {
				st.novel_entered = true
				sync.cond_broadcast(&st.cond)
				sync.mutex_unlock(&st.mu)
				for i := 0; i < 4000; i += 1 {
					if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
						sync.mutex_lock(&st.mu)
						st.novel_saw_cancel = true
						sync.mutex_unlock(&st.mu)
						return .Cancelled
					}
					time.sleep(500 * time.Microsecond)
				}
				return .Done
			}
			nst := st.novel_score_status
			sync.mutex_unlock(&st.mu)
			if nst != .Done {
				return nst
			}
			out[0] = model.Score{log_prob = -0.1, kkc_log_prob = -0.1, has_kkc_log_prob = true, diverge_at = 0}
			return .Done
		}
		sync.mutex_unlock(&st.mu)
		for _, i in r.candidates {
			out[i] = model.Score{
				log_prob         = -2.0 if i == 0 else -1.0,
				kkc_log_prob     = -2.0 if i == 0 else -0.8,
				has_kkc_log_prob = true,
				diverge_at       = 0,
			}
		}
		return .Done
	}
	gen_fn :: proc(h: model.Handle, r: model.Generate_Request, cancel: ^u32, out: []model.Generated_Candidate, alloc: runtime.Allocator) -> (int, model.Status) {
		_ = cancel
		st := (^Gated_State)(h)
		sync.mutex_lock(&st.mu)
		st.gen_calls += 1
		st.last_beams = r.num_beams
		n := min(len(r.draft_surface), len(st.last_draft_buf))
		st.last_draft_len = n
		if n > 0 {
			copy(st.last_draft_buf[:n], transmute([]u8)r.draft_surface[:n])
		}
		sync.mutex_unlock(&st.mu)
		if len(out) < 2 {
			return 0, .Done
		}
		// Emit one invalid-reading surface ("山") and one valid novel surface ("端").
		s0, _ := strings.clone("山", alloc)
		s1, _ := strings.clone("端", alloc)
		out[0] = model.Generated_Candidate{surface = s0, log_prob = -0.05, exact_canonical_kkc = true}
		out[1] = model.Generated_Candidate{surface = s1, log_prob = -0.10, exact_canonical_kkc = true}
		return 2, .Done
	}

	gate_fn :: proc(
		user: rawptr,
		meta: Job_Meta,
		candidates: []string,
		scores: []model.Score,
		deadline: time.Tick,
		has_generator: bool,
	) -> Generate_Gate_Decision {
		_ = meta
		_ = scores
		_ = deadline
		st := (^Gated_State)(user)
		sync.mutex_lock(&st.mu)
		allow := st.gate_allow
		sync.mutex_unlock(&st.mu)
		if !allow || !has_generator {
			return {}
		}
		draft := candidates[1] if len(candidates) > 1 else ""
		return Generate_Gate_Decision{run = true, num_beams = 2, draft_surface = draft}
	}
	verify_fn :: proc(
		user: rawptr,
		reading: string,
		existing_surfaces: []string,
		gen_cands: []model.Generated_Candidate,
		out_indices: []int,
	) -> int {
		_ = user
		_ = reading
		_ = existing_surfaces
		kept := 0
		for gc, i in gen_cands {
			if gc.surface == "端" && kept < len(out_indices) {
				out_indices[kept] = i
				kept += 1
			}
		}
		return kept
	}

	Cap :: struct {
		mu:         sync.Mutex,
		cond:       sync.Cond,
		count:      int,
		statuses:   [8]Result_Status,
		dels:       [8]request.Delivery,
		gen_cnts:   [8]int,
		gen_scored: [8]bool,
		gen_lps:    [8]f32,
	}
	on_res :: proc(res: ^Result, ctx: rawptr) {
		defer free_result(res)
		c := (^Cap)(ctx)
		sync.mutex_lock(&c.mu)
		idx := c.count
		if idx < len(c.statuses) {
			c.statuses[idx] = res.status
			c.dels[idx] = res.delivery
			c.gen_cnts[idx] = len(result_generated(res))
			gs := result_generated_scores(res)
			c.gen_scored[idx] = len(gs) > 0
			if len(gs) > 0 {
				c.gen_lps[idx] = gs[0].log_prob
			}
		}
		c.count += 1
		sync.cond_broadcast(&c.cond)
		sync.mutex_unlock(&c.mu)
	}
	wait_n :: proc(c: ^Cap, want: int) -> bool {
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&c.mu)
		defer sync.mutex_unlock(&c.mu)
		for c.count < want {
			rem := time.tick_diff(time.tick_now(), dl)
			if rem <= 0 do return false
			_ = sync.cond_wait_with_timeout(&c.cond, &c.mu, rem)
		}
		return true
	}

	adp := model.Adapter{
		name             = "gated-gen",
		rank_deadline_ms = 200,
		open             = open_fn,
		close            = close_fn,
		info             = info_fn,
		score            = score_fn,
		generate         = gen_fn,
	}

	cap: Cap
	w, err := start(Options{
		initial              = Model_Config{adapter = adp, dir = "mock"},
		on_result            = on_res,
		sink_ctx             = &cap,
		handoff              = direct_handoff,
		generate_gate        = gate_fn,
		generate_gate_ctx    = &g_state,
		verify_generated     = verify_fn,
		verify_generated_ctx = nil,
	})
	if !testing.expect_value(t, err, Error.None) do return
	defer destroy(w)

	_, ok_open := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok_open)

	cands := []string{"橋", "箸"}
	req := model.Request{reading = "はし", candidates = cands}

	// 1. Gate false skips generate completely.
	sync.mutex_lock(&g_state.mu)
	g_state.gate_allow = false
	sync.mutex_unlock(&g_state.mu)
	_, ok1 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 1, round = 1, allow_generate = true}, req)
	testing.expect(t, ok1 && wait_n(&cap, 1))
	testing.expect_value(t, cap.statuses[0], Result_Status.Scores)
	testing.expect_value(t, cap.gen_cnts[0], 0)
	testing.expect_value(t, g_state.gen_calls, 0)

	// 2. Gate true runs generate with draft_surface, drops unverified "山", scores verified "端" with known_kkc_log_probs.
	sync.mutex_lock(&g_state.mu)
	g_state.gate_allow = true
	sync.mutex_unlock(&g_state.mu)
	_, ok2 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 2, round = 1, allow_generate = true}, req)
	testing.expect(t, ok2 && wait_n(&cap, 2))
	testing.expect_value(t, cap.statuses[1], Result_Status.Scores)
	testing.expect_value(t, cap.gen_cnts[1], 1)
	testing.expect(t, cap.gen_scored[1])
	testing.expect_value(t, cap.gen_lps[1], f32(-0.1))
	testing.expect_value(t, string(g_state.last_draft_buf[:g_state.last_draft_len]), "箸")
	testing.expect_value(t, g_state.last_beams, 2)
	testing.expect(t, g_state.last_novel_used_kkc)

	// 3. Deadline during novel-surface scoring delivers Status/Deadline with 0 generated candidates and 0 fails.
	sync.mutex_lock(&g_state.mu)
	g_state.novel_score_status = .Deadline
	sync.mutex_unlock(&g_state.mu)
	_, ok3 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 3, round = 1, allow_generate = true}, req)
	testing.expect(t, ok3 && wait_n(&cap, 3))
	testing.expect_value(t, cap.dels[2], request.Delivery.Status)
	testing.expect_value(t, cap.statuses[2], Result_Status.Deadline)
	testing.expect_value(t, cap.gen_cnts[2], 0)
	testing.expect(t, !cap.gen_scored[2])
	testing.expect_value(t, snapshot(w).fails, u8(0))

	// 4. Cancellation during novel-surface scoring stops immediately and drops stale ticket.
	sync.mutex_lock(&g_state.mu)
	g_state.novel_score_status = .Done
	g_state.novel_gate = true
	g_state.novel_entered = false
	g_state.novel_saw_cancel = false
	sync.mutex_unlock(&g_state.mu)
	_, ok4 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 4, round = 1, allow_generate = true}, req)
	testing.expect(t, ok4)
	{
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&g_state.mu)
		for !g_state.novel_entered {
			rem := time.tick_diff(time.tick_now(), dl)
			if rem <= 0 do break
			_ = sync.cond_wait_with_timeout(&g_state.cond, &g_state.mu, rem)
		}
		testing.expect(t, g_state.novel_entered)
		sync.mutex_unlock(&g_state.mu)
	}
	_, ok5 := publish(w, .Rank, Job_Meta{session_id = 1, gen = 5, round = 1, allow_generate = false}, req)
	testing.expect(t, ok5 && wait_n(&cap, 5))
	testing.expect(t, g_state.novel_saw_cancel)
	testing.expect_value(t, cap.dels[3], request.Delivery.Drop)
	testing.expect_value(t, cap.gen_cnts[3], 0)
	testing.expect_value(t, cap.statuses[4], Result_Status.Scores)
}

@(test)
test_worker_publish_predict_scores_ending_and_cancel :: proc(t: ^testing.T) {
	Predict_Mock_State :: struct {
		mu:         sync.Mutex,
		cond:       sync.Cond,
		gate:       bool,
		entered:    bool,
		saw_cancel: bool,
	}
	@(static) pm_state: Predict_Mock_State
	pm_state = {}

	pm_open :: proc(dir: string, alloc: runtime.Allocator) -> (model.Handle, model.Error) {
		_ = dir; _ = alloc
		return model.Handle(&pm_state), .None
	}
	pm_close :: proc(h: model.Handle) { _ = h }
	pm_info :: proc(h: model.Handle) -> model.Info {
		_ = h
		return model.Info{name = "pm-mock", backend = "mock", max_tokens = 256, rank_deadline_ms = 500}
	}
	pm_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = h; _ = r; _ = cancel
		for i in 0 ..< len(out) { out[i] = model.Score{log_prob = -1.0} }
		return .Done
	}
	pm_score_lm :: proc(h: model.Handle, r: model.LM_Request, cancel: ^u32, out: []model.LM_Score) -> model.Status {
		st := (^Predict_Mock_State)(rawptr(h))
		sync.mutex_lock(&st.mu)
		st.entered = true
		sync.cond_broadcast(&st.cond)
		for st.gate {
			if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
				st.saw_cancel = true
				sync.mutex_unlock(&st.mu)
				return .Cancelled
			}
			_ = sync.cond_wait_with_timeout(&st.cond, &st.mu, 5 * time.Millisecond)
		}
		sync.mutex_unlock(&st.mu)
		for i in 0 ..< len(r.candidates) {
			out[i] = model.LM_Score{
				cand_log_prob  = -0.2 if i == 3 else -6.0,
				right_log_prob = 0,
				token_count    = 2,
			}
		}
		return .Done
	}
	pm_continue_lm :: proc(
		h: model.Handle,
		r: model.Continue_Request,
		cancel: ^u32,
		out: ^model.Continue_Result,
		alloc: runtime.Allocator,
	) -> model.Status {
		_ = h; _ = r; _ = cancel
		out^ = {}
		ct := model.Continue_Token{log_prob = -0.05, len = u8(len("を"))}
		copy(ct.piece[:len("を")], transmute([]u8)string("を"))
		out.tokens[0] = ct
		out.token_count = 1
		out.text, _ = strings.clone("を", alloc)
		return .Done
	}

	adp := model.Adapter{
		name             = "pm-mock",
		rank_deadline_ms = 500,
		open             = pm_open,
		close            = pm_close,
		info             = pm_info,
		score            = pm_score,
		score_lm         = pm_score_lm,
		continue_lm      = pm_continue_lm,
	}

	Pred_Cap :: struct {
		mu:         sync.Mutex,
		cond:       sync.Cond,
		count:      int,
		statuses:   [4]Result_Status,
		dels:       [4]request.Delivery,
		lm_counts:  [4]int,
		ending_buf: [32]u8,
		ending_len: int,
		ending_idx: int,
	}
	cap := Pred_Cap{ending_idx = -1}
	on_res :: proc(res: ^Result, ctx: rawptr) {
		defer free_result(res)
		c := (^Pred_Cap)(ctx)
		sync.mutex_lock(&c.mu)
		i := c.count
		if i < len(c.statuses) {
			c.statuses[i] = res.status
			c.dels[i] = res.delivery
			c.lm_counts[i] = len(result_lm_scores(res))
			end_s, end_i := result_predict_ending(res)
			if len(end_s) > 0 {
				c.ending_len = copy(c.ending_buf[:], transmute([]u8)end_s)
				c.ending_idx = end_i
			}
		}
		c.count += 1
		sync.cond_broadcast(&c.cond)
		sync.mutex_unlock(&c.mu)
	}
	sync_ho :: proc(res: ^Result, cb: Result_Proc, ctx: rawptr) { cb(res, ctx) }

	w, werr := start(Options{
		initial   = Model_Config{adapter = adp, dir = "pm", rank_deadline_ms = 500},
		on_result = on_res,
		sink_ctx  = &cap,
		handoff   = sync_ho,
	})
	if !testing.expect_value(t, werr, Error.None) do return
	defer destroy(w)
	_, ready := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ready)

	// 1. Score 24 prediction candidates and attach high-certainty hiragana ending "を" to winner idx 3.
	cands: [model.MAX_PREDICT_CANDIDATES]string
	for i in 0 ..< len(cands) { cands[i] = "会社" }
	cfg := Predict_Job_Config{
		allow_ending        = true,
		ending_min_prob     = 0.85,
		ending_max_tokens   = 3,
		lm_left_weight      = 1.0,
		lm_right_weight     = 1.0,
		other_prior_score   = -12.0,
		certainty_threshold = 0.60,
	}
	lreq := model.LM_Request{
		left       = "今日は",
		candidates = cands[:],
		deadline   = time.tick_add(time.tick_now(), 2 * time.Second),
	}
	_, pok := publish_predict(w, Job_Meta{session_id = 1, gen = 1, round = 8}, lreq, cfg)
	testing.expect(t, pok)

	dl := time.tick_add(time.tick_now(), 2 * time.Second)
	sync.mutex_lock(&cap.mu)
	for cap.count < 1 && time.tick_diff(time.tick_now(), dl) > 0 {
		_ = sync.cond_wait_with_timeout(&cap.cond, &cap.mu, 10 * time.Millisecond)
	}
	sync.mutex_unlock(&cap.mu)

	testing.expect_value(t, cap.count, 1)
	testing.expect_value(t, cap.dels[0], request.Delivery.Scores)
	testing.expect_value(t, cap.statuses[0], Result_Status.Scores)
	testing.expect_value(t, cap.lm_counts[0], model.MAX_PREDICT_CANDIDATES)
	testing.expect_value(t, cap.ending_idx, 3)
	testing.expect_value(t, string(cap.ending_buf[:cap.ending_len]), "を")

	// 2. Invalidation cancels an in-flight prediction job cleanly and drops its result.
	sync.mutex_lock(&pm_state.mu)
	pm_state.gate = true
	pm_state.entered = false
	pm_state.saw_cancel = false
	sync.mutex_unlock(&pm_state.mu)
	t2, pok2 := publish_predict(w, Job_Meta{session_id = 1, gen = 2, round = 8}, lreq, cfg)
	testing.expect(t, pok2 && t2 != 0)
	{
		dl2 := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&pm_state.mu)
		for !pm_state.entered && time.tick_diff(time.tick_now(), dl2) > 0 {
			_ = sync.cond_wait_with_timeout(&pm_state.cond, &pm_state.mu, 5 * time.Millisecond)
		}
		testing.expect(t, pm_state.entered)
		sync.mutex_unlock(&pm_state.mu)
	}
	testing.expect(t, invalidate(w, t2))
	dl3 := time.tick_add(time.tick_now(), 2 * time.Second)
	sync.mutex_lock(&cap.mu)
	for cap.count < 2 && time.tick_diff(time.tick_now(), dl3) > 0 {
		_ = sync.cond_wait_with_timeout(&cap.cond, &cap.mu, 10 * time.Millisecond)
	}
	sync.mutex_unlock(&cap.mu)
	testing.expect(t, pm_state.saw_cancel)
	testing.expect_value(t, cap.dels[1], request.Delivery.Drop)
	testing.expect_value(t, cap.lm_counts[1], 0)
}

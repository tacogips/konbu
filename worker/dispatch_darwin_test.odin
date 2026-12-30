#+test
#+build darwin
package worker

import "core:c"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import "core:testing"
import "core:time"
import "konbu:core/compose"
import "konbu:core/request"
import "konbu:model"

foreign import test_sys_lib "system:System.framework"

@(private = "file", default_calling_convention = "c")
foreign test_sys_lib {
	pthread_main_np :: proc() -> c.int ---
}

@(private = "file")
Session_Table_Sink :: struct {
	live_session: u64,
	live_hits:    int,
	closed_hits:  int,
	last_gen:     u32,
	last_round:   u8,
	all_on_main:  bool,
}

@(private = "file")
session_table_on_result :: proc(res: ^Result, sink_ctx: rawptr) {
	sink := (^Session_Table_Sink)(sink_ctx)
	if pthread_main_np() == 0 {
		sink.all_on_main = false
	}
	if res.meta.session_id == sink.live_session {
		sink.live_hits += 1
		sink.last_gen = res.meta.gen
		sink.last_round = res.meta.round
	} else {
		// Closed session: ignore and free result (design 9.2).
		sink.closed_hits += 1
	}
	free_result(res)
}

@(test)
test_dispatch_main_queue_handoff_session_id_only :: proc(t: ^testing.T) {
	// Running tests with -define:ODIN_TEST_INLINE=true executes on the OS main thread.
	when #config(ODIN_TEST_INLINE, false) {
		if !testing.expect(t, pthread_main_np() != 0) {
			return
		}
	} else {
		if pthread_main_np() == 0 {
			return
		}
	}

	ctrl := Mock_Control{id = 1, mode = .Normal}
	key, slot := mock_register(&ctrl)
	defer mock_unregister(slot)

	sink := Session_Table_Sink{
		live_session = 101,
		all_on_main  = true,
	}

	// handoff == nil selects dispatch_to_main_queue (real dispatch_async_f).
	w, err := start(Options{
		initial   = Model_Config{adapter = mock_adapter(), dir = key},
		on_result = session_table_on_result,
		sink_ctx  = &sink,
	})
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer destroy(w)

	_, ok := wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, ok)

	cands := []string{"変換", "返還"}
	// Publish for live session 101.
	_, ok1 := publish(w, .Rank, Job_Meta{session_id = 101, gen = 19, round = 2}, model.Request{
		reading    = "へんかん",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, ok1)

	// Pump main CFRunLoop to drain dispatch_get_main_queue() for result 1.
	deadline := time.tick_add(time.tick_now(), 2 * time.Second)
	for sink.live_hits < 1 && time.tick_diff(time.tick_now(), deadline) > 0 {
		_ = CF.RunLoopRunInMode(CF.kRunLoopDefaultMode, 0.005, true)
	}
	testing.expect_value(t, sink.live_hits, 1)
	testing.expect_value(t, sink.last_gen, u32(19))
	testing.expect_value(t, sink.last_round, u8(2))

	// Publish for closed session 999: must be delivered on main queue and freed cleanly.
	_, ok2 := publish(w, .Rank, Job_Meta{session_id = 999, gen = 3, round = 1}, model.Request{
		reading    = "へんかん",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 2 * time.Second),
	})
	testing.expect(t, ok2)

	deadline = time.tick_add(time.tick_now(), 2 * time.Second)
	for sink.closed_hits < 1 && time.tick_diff(time.tick_now(), deadline) > 0 {
		_ = CF.RunLoopRunInMode(CF.kRunLoopDefaultMode, 0.005, true)
	}
	testing.expect_value(t, sink.closed_hits, 1)
	testing.expect(t, sink.all_on_main)
}

// ---------------------------------------------------------------------------
// LM2: Queued results are re-checked on the main thread just before delivery.
// Covers supersession, invalidation after enqueue, deadline expiry in queue,
// model reload (to none and to another model), controller closure, first-round
// fallback, and shutdown with a queued result.
// ---------------------------------------------------------------------------

@(private = "file")
Queued_Delivery_Record :: struct {
	ticket:      u32,
	session_id:  u64,
	gen:         u32,
	round:       u8,
	delivery:    request.Delivery,
	status:      Result_Status,
	score_count: int,
	on_main:     bool,
	applied_r1:  bool,
}

@(private = "file")
Queued_Test_Sink :: struct {
	mu:              sync.Mutex,
	cond:            sync.Cond,
	enqueued_count:  int,
	records:         [dynamic]Queued_Delivery_Record,
	live_session:    u64,
	closed_hits:     int,
	freed_count:     int,
	use_compose:     bool,
	comp:            compose.Compose,
}

@(private = "file")
g_enqueue_sink: ^Queued_Test_Sink

@(private = "file")
signal_main_queue_handoff :: proc(res: ^Result, on_result: Result_Proc, sink_ctx: rawptr) {
	// Enqueue onto the real macOS main dispatch queue FIRST, then signal the test thread
	// so the main thread knows the result is sitting in dispatch_get_main_queue().
	dispatch_to_main_queue(res, on_result, sink_ctx)
	s := g_enqueue_sink
	if s != nil {
		sync.mutex_lock(&s.mu)
		s.enqueued_count += 1
		sync.cond_broadcast(&s.cond)
		sync.mutex_unlock(&s.mu)
	}
}

@(private = "file")
wait_enqueued :: proc(s: ^Queued_Test_Sink, want: int, timeout: time.Duration) -> bool {
	deadline := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	for s.enqueued_count < want {
		rem := time.tick_diff(time.tick_now(), deadline)
		if rem <= 0 {
			return false
		}
		_ = sync.cond_wait_with_timeout(&s.cond, &s.mu, rem)
	}
	return true
}

@(private = "file")
queued_sink_on_result :: proc(res: ^Result, sink_ctx: rawptr) {
	s := (^Queued_Test_Sink)(sink_ctx)
	on_main := pthread_main_np() != 0
	rec := Queued_Delivery_Record{
		ticket      = res.ticket,
		session_id  = res.meta.session_id,
		gen         = res.meta.gen,
		round       = res.meta.round,
		delivery    = res.delivery,
		status      = res.status,
		score_count = res.score_count,
		on_main     = on_main,
	}
	if s.live_session != 0 && res.meta.session_id != s.live_session {
		s.closed_hits += 1
	} else if s.use_compose && res.delivery != .Drop {
		ok := (res.delivery == .Scores && res.status == .Scores && res.score_count > 0)
		eff := compose.scores(&s.comp, res.meta.gen, ok, false)
		rec.applied_r1 = (!ok && eff.apply)
	}
	append(&s.records, rec)
	s.freed_count += 1
	free_result(res)
}

@(private = "file")
Sentinel_Flag :: struct {
	ran: bool,
}

@(private = "file")
sentinel_result_cb :: proc(res: ^Result, sink_ctx: rawptr) {
	_ = res
	f := (^Sentinel_Flag)(sink_ctx)
	if f != nil {
		f.ran = true
	}
}

@(private = "file")
drain_main_queue_until_sentinel :: proc(timeout: time.Duration) -> bool {
	flag := Sentinel_Flag{ran = false}
	sentinel_res: Result
	dispatch_to_main_queue(&sentinel_res, sentinel_result_cb, rawptr(&flag))
	deadline := time.tick_add(time.tick_now(), timeout)
	for !flag.ran && time.tick_diff(time.tick_now(), deadline) > 0 {
		_ = CF.RunLoopRunInMode(CF.kRunLoopDefaultMode, 0.005, true)
	}
	return flag.ran
}

@(test)
test_lm2_queued_results_rechecked_before_delivery :: proc(t: ^testing.T) {
	when #config(ODIN_TEST_INLINE, false) {
		if !testing.expect(t, pthread_main_np() != 0) {
			return
		}
	} else {
		if pthread_main_np() == 0 {
			return
		}
	}

	cands := []string{"変換", "返還"}

	// Case 1: Supersession while queued (ticket 1 finishes, then ticket 2 is published and finishes,
	//         then main queue drains). Ticket 1 must yield Drop/Stale with 0 scores; ticket 2 yields Scores.
	{
		ctrl := Mock_Control{id = 1, mode = .Normal}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		sink := Queued_Test_Sink{live_session = 10}
		sink.records = make([dynamic]Queued_Delivery_Record, 0, 8)
		defer delete(sink.records)
		g_enqueue_sink = &sink
		defer { g_enqueue_sink = nil }

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = queued_sink_on_result,
			sink_ctx  = &sink,
			handoff   = signal_main_queue_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer destroy(w)

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		t1, ok1 := publish(w, .Rank, Job_Meta{session_id = 10, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok1)
		testing.expect(t, wait_enqueued(&sink, 1, 2 * time.Second))

		// Do NOT drain main queue yet; publish and finish ticket 2.
		t2, ok2 := publish(w, .Rank, Job_Meta{session_id = 10, gen = 2, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok2)
		testing.expect(t, wait_enqueued(&sink, 2, 2 * time.Second))

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		testing.expect_value(t, len(sink.records), 2)
		testing.expect_value(t, sink.freed_count, 2)
		if len(sink.records) == 2 {
			testing.expect_value(t, sink.records[0].ticket, t1)
			testing.expect_value(t, sink.records[0].delivery, request.Delivery.Drop)
			testing.expect_value(t, sink.records[0].status, Result_Status.Stale)
			testing.expect_value(t, sink.records[0].score_count, 0)
			testing.expect(t, sink.records[0].on_main)

			testing.expect_value(t, sink.records[1].ticket, t2)
			testing.expect_value(t, sink.records[1].delivery, request.Delivery.Scores)
			testing.expect_value(t, sink.records[1].status, Result_Status.Scores)
			testing.expect_value(t, sink.records[1].score_count, 2)
			testing.expect(t, sink.records[1].on_main)
		}
	}

	// Case 2: Invalidation after enqueue (ticket 1 finishes and is held in main queue, then
	//         invalidate(w, t1) is called before draining -> must yield Drop/Stale with 0 scores).
	{
		ctrl := Mock_Control{id = 2, mode = .Normal}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		sink := Queued_Test_Sink{live_session = 20}
		sink.records = make([dynamic]Queued_Delivery_Record, 0, 4)
		defer delete(sink.records)
		g_enqueue_sink = &sink
		defer { g_enqueue_sink = nil }

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = queued_sink_on_result,
			sink_ctx  = &sink,
			handoff   = signal_main_queue_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer destroy(w)

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		t1, ok1 := publish(w, .Rank, Job_Meta{session_id = 20, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok1)
		testing.expect(t, wait_enqueued(&sink, 1, 2 * time.Second))

		// Invalidate AFTER enqueue, BEFORE draining main queue.
		_ = invalidate(w, t1)

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		testing.expect_value(t, len(sink.records), 1)
		testing.expect_value(t, sink.freed_count, 1)
		if len(sink.records) == 1 {
			testing.expect_value(t, sink.records[0].ticket, t1)
			testing.expect_value(t, sink.records[0].delivery, request.Delivery.Drop)
			testing.expect_value(t, sink.records[0].status, Result_Status.Stale)
			testing.expect_value(t, sink.records[0].score_count, 0)
		}
	}

	// Case 3: Deadline expiry while queued + held first-round fallback in core/compose.
	{
		ctrl := Mock_Control{id = 3, mode = .Normal}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		sink := Queued_Test_Sink{
			live_session = 30,
			use_compose  = true,
			comp         = compose.Compose{live = true},
		}
		// Put compose into Edit with round 1 held (awaiting round 2 for gen 1).
		_ = compose.type_kana(&sink.comp, 2)
		hold_eff := compose.scores(&sink.comp, sink.comp.gen, true, true)
		testing.expect(t, hold_eff.second)
		testing.expect(t, sink.comp.held)

		sink.records = make([dynamic]Queued_Delivery_Record, 0, 4)
		defer delete(sink.records)
		g_enqueue_sink = &sink
		defer { g_enqueue_sink = nil }

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = queued_sink_on_result,
			sink_ctx  = &sink,
			handoff   = signal_main_queue_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer destroy(w)

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		// Short deadline: fast mock finishes & enqueues BEFORE expiry, then test waits past expiry.
		t_late, okl := publish(w, .Rank, Job_Meta{session_id = 30, gen = sink.comp.gen, round = 2}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 40 * time.Millisecond),
		})
		testing.expect(t, okl)
		testing.expect(t, wait_enqueued(&sink, 1, 2 * time.Second))

		// Wait until after the deadline has passed while result sits in main queue.
		time.sleep(60 * time.Millisecond)

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		testing.expect_value(t, len(sink.records), 1)
		testing.expect_value(t, sink.freed_count, 1)
		if len(sink.records) == 1 {
			testing.expect_value(t, sink.records[0].ticket, t_late)
			testing.expect_value(t, sink.records[0].delivery, request.Delivery.Status)
			testing.expect_value(t, sink.records[0].status, Result_Status.Deadline)
			testing.expect_value(t, sink.records[0].score_count, 0)
			// Held round 1 MUST be resolved and applied!
			testing.expect(t, sink.records[0].applied_r1)
			testing.expect(t, !sink.comp.held)
		}
	}

	// Case 4: Model reload to `none` (Off) AND reload to another Ready model while result is queued,
	//         plus held first-round fallback.
	{
		ctrl_a := Mock_Control{id = 4, mode = .Normal}
		ctrl_b := Mock_Control{id = 5, mode = .Normal}
		key_a, slot_a := mock_register(&ctrl_a)
		defer mock_unregister(slot_a)
		key_b, slot_b := mock_register(&ctrl_b)
		defer mock_unregister(slot_b)

		sink := Queued_Test_Sink{
			live_session = 40,
			use_compose  = true,
			comp         = compose.Compose{live = true},
		}
		_ = compose.type_kana(&sink.comp, 2)
		_ = compose.scores(&sink.comp, sink.comp.gen, true, true)
		testing.expect(t, sink.comp.held)

		sink.records = make([dynamic]Queued_Delivery_Record, 0, 4)
		defer delete(sink.records)
		g_enqueue_sink = &sink
		defer { g_enqueue_sink = nil }

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key_a},
			on_result = queued_sink_on_result,
			sink_ctx  = &sink,
			handoff   = signal_main_queue_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer destroy(w)

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		// (4a) Finish ticket under version 1, then reload to none (Off) and wait for version 2.
		t_old_off, ok_a := publish(w, .Rank, Job_Meta{session_id = 40, gen = sink.comp.gen, round = 2}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok_a)
		testing.expect(t, wait_enqueued(&sink, 1, 2 * time.Second))

		testing.expect_value(t, reload(w, Model_Config{}), Error.None)
		snap2, ok2 := wait_for_have(w, 2, 2 * time.Second)
		testing.expect(t, ok2)
		testing.expect_value(t, snap2.model_state, request.Model.Off)

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		testing.expect_value(t, len(sink.records), 1)
		if len(sink.records) == 1 {
			testing.expect_value(t, sink.records[0].ticket, t_old_off)
			testing.expect_value(t, sink.records[0].delivery, request.Delivery.Status)
			testing.expect_value(t, sink.records[0].status, Result_Status.Cancelled)
			testing.expect_value(t, sink.records[0].score_count, 0)
			testing.expect(t, sink.records[0].applied_r1)
			testing.expect(t, !sink.comp.held)
		}

		// (4b) Reload to model A (version 3), finish a ticket, then reload to model B (version 4, Ready)
		//      BEFORE draining -> old-model result must STILL be downgraded to Status/Cancelled with 0 scores!
		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key_a}), Error.None)
		snap3, ok3 := wait_for_have(w, 3, 2 * time.Second)
		testing.expect(t, ok3)
		testing.expect_value(t, snap3.model_state, request.Model.Ready)

		t_old_swap, ok_b := publish(w, .Rank, Job_Meta{session_id = 40, gen = 99, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok_b)
		testing.expect(t, wait_enqueued(&sink, 2, 2 * time.Second))

		testing.expect_value(t, reload(w, Model_Config{adapter = mock_adapter(), dir = key_b}), Error.None)
		snap4, ok4 := wait_for_have(w, 4, 2 * time.Second)
		testing.expect(t, ok4)
		testing.expect_value(t, snap4.model_state, request.Model.Ready)

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		testing.expect_value(t, len(sink.records), 2)
		if len(sink.records) == 2 {
			testing.expect_value(t, sink.records[1].ticket, t_old_swap)
			testing.expect_value(t, sink.records[1].delivery, request.Delivery.Status)
			testing.expect_value(t, sink.records[1].status, Result_Status.Cancelled)
			testing.expect_value(t, sink.records[1].score_count, 0)
		}
	}

	// Case 5: Controller closure while result is queued in main queue -> session lookup misses,
	//         zero scores delivered to live controller, result freed once.
	{
		ctrl := Mock_Control{id = 6, mode = .Normal}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		sink := Queued_Test_Sink{live_session = 50}
		sink.records = make([dynamic]Queued_Delivery_Record, 0, 4)
		defer delete(sink.records)
		g_enqueue_sink = &sink
		defer { g_enqueue_sink = nil }

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = queued_sink_on_result,
			sink_ctx  = &sink,
			handoff   = signal_main_queue_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer destroy(w)

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		_, ok1 := publish(w, .Rank, Job_Meta{session_id = 50, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok1)
		testing.expect(t, wait_enqueued(&sink, 1, 2 * time.Second))

		// Controller closes while result is still queued on the main queue.
		sink.live_session = 51

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		testing.expect_value(t, sink.closed_hits, 1)
		testing.expect_value(t, sink.freed_count, 1)
	}

	// Case 6: Shutdown (`destroy(w)`) while a result is still queued on main queue.
	//         Must not dereference freed Worker or deliver scores; queued Result/Job/Gate must
	//         still be freed cleanly with zero leaks when the main queue drains.
	{
		ctrl := Mock_Control{id = 7, mode = .Normal}
		key, slot := mock_register(&ctrl)
		defer mock_unregister(slot)

		sink := Queued_Test_Sink{live_session = 60}
		sink.records = make([dynamic]Queued_Delivery_Record, 0, 4)
		defer delete(sink.records)
		g_enqueue_sink = &sink
		defer { g_enqueue_sink = nil }

		w, err := start(Options{
			initial   = Model_Config{adapter = mock_adapter(), dir = key},
			on_result = queued_sink_on_result,
			sink_ctx  = &sink,
			handoff   = signal_main_queue_handoff,
		})
		if !testing.expect_value(t, err, Error.None) {
			return
		}

		_, ok := wait_for_have(w, 1, 2 * time.Second)
		testing.expect(t, ok)

		_, ok1 := publish(w, .Rank, Job_Meta{session_id = 60, gen = 1, round = 1}, model.Request{
			reading    = "へんかん",
			candidates = cands,
			deadline   = time.tick_add(time.tick_now(), 5 * time.Second),
		})
		testing.expect(t, ok1)
		testing.expect(t, wait_enqueued(&sink, 1, 2 * time.Second))

		// Destroy worker BEFORE draining the queued result!
		destroy(w)

		testing.expect(t, drain_main_queue_until_sentinel(2 * time.Second))
		// No callback / no scores delivered after shutdown; all memory freed cleanly.
		testing.expect_value(t, len(sink.records), 0)
	}
}

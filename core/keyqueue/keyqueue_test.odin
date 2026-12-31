#+test
package keyqueue

import "core:testing"

make_state :: proc(key_cap := DEFAULT_KEY_CAP, total_cap := DEFAULT_TOTAL_CAP, drain_limit := DEFAULT_DRAIN_LIMIT) -> State {
	return State{
		key_cap     = key_cap,
		total_cap   = total_cap,
		drain_limit = drain_limit,
	}
}

@(test)
test_idle_and_open_call_enqueue_and_drain :: proc(t: ^testing.T) {
	s := make_state(3, 5, 4)

	// Inactive idle passes through.
	r0 := key_arrive(&s, false, false, false)
	testing.expect_value(t, r0.decision, Key_Action.Pass_Through)
	testing.expect(t, !s.call_open)

	// Activate works now, blocks arriving keys while activating.
	ae := event_arrive(&s, .Activate)
	testing.expect_value(t, ae.decision, Event_Action.Work_Now)
	testing.expect(t, s.call_open && s.activating && s.pending_active)

	rk1 := key_arrive(&s, false, false, true)
	testing.expect_value(t, rk1.decision, Key_Action.Enqueue)
	testing.expect_value(t, s.len, u16(1))
	testing.expect_value(t, s.key_count, u16(1))

	set_active(&s, true, true)
	testing.expect(t, s.active && !s.activating)
	testing.expect(t, begin_drain(&s))
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Pop)
	testing.expect(t, s.can_compose)
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Empty)
	testing.expect(t, end_callback(&s))
	testing.expect(t, !s.call_open && !s.draining && s.len == 0)
}

@(test)
test_full_queue_overflow_and_reserved_lifecycle_slots :: proc(t: ^testing.T) {
	s := make_state(DEFAULT_KEY_CAP, DEFAULT_TOTAL_CAP, DEFAULT_DRAIN_LIMIT)
	s.active = true
	s.pending_active = true

	// Outer key opens call.
	r := key_arrive(&s, false, false, false)
	testing.expect_value(t, r.decision, Key_Action.Work_Now)

	// Fill all 256 key slots.
	for _ in 0 ..< DEFAULT_KEY_CAP {
		rk := key_arrive(&s, false, true, false)
		testing.expect_value(t, rk.decision, Key_Action.Enqueue)
	}
	testing.expect_value(t, s.key_count, DEFAULT_KEY_CAP)
	testing.expect_value(t, s.len, DEFAULT_KEY_CAP)

	// Extra keys overflow and NEVER pass through.
	ro := key_arrive(&s, false, true, true)
	testing.expect_value(t, ro.decision, Key_Action.Overflow)
	testing.expect_value(t, s.key_count, DEFAULT_KEY_CAP)

	// Reserved 16 lifecycle slots stay free!
	for _ in 0 ..< (DEFAULT_TOTAL_CAP - DEFAULT_KEY_CAP) {
		re := event_arrive(&s, .Commit)
		testing.expect_value(t, re.decision, Event_Action.Enqueue)
	}
	testing.expect_value(t, s.len, DEFAULT_TOTAL_CAP)
	re_full := event_arrive(&s, .Mode)
	testing.expect_value(t, re_full.decision, Event_Action.Full)
}

@(test)
test_drain_limit_and_resume :: proc(t: ^testing.T) {
	s := make_state(4, 6, 2)
	s.active = true
	s.pending_active = true

	_ = key_arrive(&s, false, false, false)
	for _ in 0 ..< 3 {
		rk := key_arrive(&s, false, true, false)
		testing.expect_value(t, rk.decision, Key_Action.Enqueue)
	}
	testing.expect(t, begin_drain(&s))
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Pop)
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Pop)
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Limit_Hit)
	testing.expect(t, end_callback(&s))
	testing.expect(t, !s.call_open && s.len == 1 && s.key_count == 1)

	// Arriving key after drain limit queues at tail and requests resume.
	rk_after := key_arrive(&s, false, false, true)
	testing.expect_value(t, rk_after.decision, Key_Action.Enqueue)
	testing.expect(t, rk_after.resume_drain)
	testing.expect_value(t, s.len, u16(2))

	testing.expect(t, resume(&s))
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Pop)
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Pop)
	testing.expect_value(t, pop(&s, .Key), Pop_Action.Empty)
	testing.expect(t, end_callback(&s))
	testing.expect_value(t, s.len, u16(0))
}

@(test)
test_secure_wipe_and_close_during_drain :: proc(t: ^testing.T) {
	s := make_state(3, 5, 4)
	s.active = true
	s.pending_active = true

	_ = key_arrive(&s, false, false, false)
	_ = key_arrive(&s, false, true, false)
	_ = event_arrive(&s, .Mode)
	_ = key_arrive(&s, false, true, false)
	testing.expect_value(t, s.len, u16(3))
	testing.expect_value(t, s.key_count, u16(2))

	// Secure input wipes both queued keys, preserves Mode, pushes Secure_Check.
	rs := key_arrive(&s, true, true, false)
	testing.expect_value(t, rs.decision, Key_Action.Pass_Through)
	testing.expect(t, rs.drop_keys)
	testing.expect_value(t, rs.dropped_keys, u16(2))
	testing.expect(t, rs.push_secure)
	testing.expect_value(t, s.key_count, u16(0))
	testing.expect_value(t, s.len, u16(2))

	// Close during drain drops remaining keys and halts drain cleanly.
	_ = key_arrive(&s, false, true, false)
	testing.expect(t, begin_drain(&s))
	testing.expect_value(t, pop(&s, .Mode), Pop_Action.Pop)
	dropped := clear_for_close(&s, true)
	testing.expect_value(t, dropped, u16(1))
	testing.expect(t, s.closed && !s.draining && s.call_open)
	testing.expect_value(t, pop(&s, .Secure_Check), Pop_Action.Empty)
	testing.expect(t, end_callback(&s))
	testing.expect(t, !s.call_open)
}

@(test)
test_unconsumed_outer_key_and_closing_drop :: proc(t: ^testing.T) {
	s := make_state(3, 5, 4)
	s.active = true
	s.pending_active = true

	_ = key_arrive(&s, false, false, false)
	// No queued events -> outer unconsumed key passes natively.
	testing.expect(t, !deliver_unconsumed(&s, false, false))
	// Key arrives while outer call open -> must deliver unconsumed BEFORE draining!
	_ = key_arrive(&s, false, false, false)
	testing.expect(t, deliver_unconsumed(&s, false, false))
	testing.expect(t, !deliver_unconsumed(&s, true, false))
	testing.expect(t, !deliver_unconsumed(&s, false, true))

	// Closing with open composition drops arriving key instead of passing on.
	_ = clear_for_close(&s, false)
	testing.expect(t, s.closing && !s.closed && s.call_open)
	rc := key_arrive(&s, false, true, false)
	testing.expect_value(t, rc.decision, Key_Action.Drop_Close)
	rc_no_comp := key_arrive(&s, false, false, false)
	testing.expect_value(t, rc_no_comp.decision, Key_Action.Pass_Through)
}

@(test)
test_idle_start_check_requires_active :: proc(t: ^testing.T) {
	s := make_state(3, 5, 4)

	// Reach `!active && !activating && !call_open && len == 0 && pending_active`:
	// Activate opened a callback and set pending_active=true, then callback ended
	// without set_active(true).
	ae := event_arrive(&s, .Activate)
	testing.expect_value(t, ae.decision, Event_Action.Work_Now)
	testing.expect(t, end_callback(&s))
	testing.expect(t, !s.active && !s.activating && !s.call_open && s.len == 0 && s.pending_active)

	// Idle Start_Check must be ignored when inactive even if pending_active is true.
	sc_idle := event_arrive(&s, .Start_Check)
	testing.expect_value(t, sc_idle.decision, Event_Action.Ignore)
	testing.expect(t, !s.call_open && !s.can_compose && s.len == 0)

	// While an Activate is in flight (busy/activating), Start_Check queues behind it.
	ae2 := event_arrive(&s, .Activate)
	testing.expect_value(t, ae2.decision, Event_Action.Work_Now)
	sc_queued := event_arrive(&s, .Start_Check)
	testing.expect_value(t, sc_queued.decision, Event_Action.Enqueue)
	testing.expect_value(t, s.len, u16(1))
	testing.expect(t, end_callback(&s))

	// Once active and idle, Start_Check works now with can_compose=true.
	_ = clear_for_close(&s, false)
	s = make_state(3, 5, 4)
	set_active(&s, true, true)
	sc_active := event_arrive(&s, .Start_Check)
	testing.expect_value(t, sc_active.decision, Event_Action.Work_Now)
	testing.expect(t, s.call_open && s.can_compose)
}

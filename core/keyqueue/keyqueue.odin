package keyqueue

// Bounded per-session FIFO key queue and callback serialization state machine.
// Keeps enqueue, pass-through, work-now, pop, drain-limit, clear, and resume
// decisions on pure scalar state; the ring buffer storage stays in `imk`.

DEFAULT_KEY_CAP     :: u16(256)
DEFAULT_TOTAL_CAP   :: u16(272) // 16 reserved lifecycle slots above DEFAULT_KEY_CAP
DEFAULT_DRAIN_LIMIT :: u16(512)

Event_Kind :: enum u8 {
	Key,
	Commit,
	Mode,
	Activate,
	Deactivate,
	Secure_Check,
	Start_Check,
}

Key_Action :: enum u8 {
	Pass_Through,
	Drop_Close,
	Work_Now,
	Enqueue,
	Overflow,
}

Key_Result :: struct {
	decision:     Key_Action,
	drop_keys:    bool,
	dropped_keys: u16,
	push_secure:  bool,
	resume_drain: bool,
}

Event_Action :: enum u8 {
	Ignore,
	Work_Now,
	Enqueue,
	Full,
}

Event_Result :: struct {
	decision:     Event_Action,
	resume_drain: bool,
}

Pop_Action :: enum u8 {
	Empty,
	Limit_Hit,
	Pop,
}

State :: struct {
	key_cap:        u16,
	total_cap:      u16,
	drain_limit:    u16,
	len:            u16,
	key_count:      u16,
	active:         bool,
	pending_active: bool,
	activating:     bool,
	closing:        bool,
	closed:         bool,
	call_open:      bool,
	can_compose:    bool,
	draining:       bool,
	drain_ops:      u16,
}

// Decide how to handle an arriving key: work now, enqueue, drop on close/overflow,
// wipe queued keys on secure input, or pass directly through to the client.
@(raven_checked)
key_arrive :: proc(
	s: ^State,
	secure_now: bool,
	has_comp: bool,
	idle_passthrough: bool,
) -> Key_Result {
	if s.closed {
		return Key_Result{decision = .Pass_Through}
	}
	if s.closing {
		if s.call_open && has_comp && !secure_now {
			return Key_Result{decision = .Drop_Close}
		}
		return Key_Result{decision = .Pass_Through}
	}
	if !s.call_open && !s.activating && s.len == 0 {
		if !s.active {
			return Key_Result{decision = .Pass_Through}
		}
		s.call_open = true
		s.can_compose = true
		return Key_Result{decision = .Work_Now}
	}
	need_resume := !s.call_open && !s.activating
	if secure_now {
		dropped := s.key_count
		s.len -= dropped
		s.key_count = 0
		push_sec := s.len < s.total_cap
		if push_sec {
			s.len += 1
		}
		return Key_Result{
			decision     = .Pass_Through,
			drop_keys    = dropped > 0,
			dropped_keys = dropped,
			push_secure  = push_sec,
			resume_drain = need_resume && s.len > 0,
		}
	}
	if !s.pending_active && !has_comp && s.len == 0 && !s.can_compose && !s.activating {
		return Key_Result{decision = .Pass_Through}
	}
	if s.active && !s.activating && !s.can_compose && s.len == 0 && !has_comp && idle_passthrough {
		return Key_Result{decision = .Pass_Through}
	}
	if s.key_count >= s.key_cap || s.len >= s.total_cap {
		return Key_Result{
			decision     = .Overflow,
			resume_drain = need_resume,
		}
	}
	s.len += 1
	s.key_count += 1
	return Key_Result{
		decision     = .Enqueue,
		resume_drain = need_resume,
	}
}

// Decide how to handle an arriving lifecycle event (Commit, Mode, Activate, Deactivate,
// Secure_Check, Start_Check): ignore, work now, enqueue (using reserved lifecycle space
// even when the key queue is full), or report full.
@(raven_checked)
event_arrive :: proc(s: ^State, kind: Event_Kind) -> Event_Result {
	if s.closed || kind == .Key {
		return Event_Result{decision = .Ignore}
	}
	if (kind == .Activate || kind == .Start_Check) && s.closing {
		return Event_Result{decision = .Ignore}
	}
	if kind == .Start_Check && !s.active && !s.activating && !s.pending_active {
		return Event_Result{decision = .Ignore}
	}
	if s.call_open || s.activating || s.len > 0 {
		need_resume := !s.call_open && !s.activating
		if s.len >= s.total_cap {
			return Event_Result{decision = .Full, resume_drain = need_resume}
		}
		s.len += 1
		if kind == .Activate {
			s.pending_active = true
		} else if kind == .Deactivate {
			s.pending_active = false
		}
		return Event_Result{decision = .Enqueue, resume_drain = need_resume}
	}
	if kind == .Start_Check && !s.active {
		return Event_Result{decision = .Ignore}
	}
	s.call_open = true
	s.can_compose = (kind == .Start_Check)
	if kind == .Activate {
		s.activating = true
		s.pending_active = true
	} else if kind == .Deactivate {
		s.pending_active = false
	}
	return Event_Result{decision = .Work_Now}
}

// Enter a guarded callback when idle and not closed.
@(raven_checked)
begin_callback :: proc(s: ^State, can_compose: bool) -> bool {
	if s.closed || s.call_open {
		return false
	}
	s.call_open = true
	s.can_compose = can_compose
	return true
}

// Decide whether an outer unconsumed key must be delivered before queued events drain
// so queued events never overtake it.
@(raven_checked)
deliver_unconsumed :: proc(s: ^State, consumed: bool, secure: bool) -> bool {
	if consumed || s.len == 0 || s.closed || s.closing || secure {
		return false
	}
	return true
}

// Start the outermost drain pass if an open callback finished its own work and events wait.
@(raven_checked)
begin_drain :: proc(s: ^State) -> bool {
	if s.closed || !s.call_open || s.activating || s.draining || s.len == 0 {
		return false
	}
	s.draining = true
	s.drain_ops = 0
	return true
}

// Decide the next step of an active drain pass given the kind of the head queued event.
@(raven_checked)
pop :: proc(s: ^State, head_kind: Event_Kind) -> Pop_Action {
	if s.closed || !s.draining || s.len == 0 {
		return .Empty
	}
	if s.drain_ops >= s.drain_limit {
		return .Limit_Hit
	}
	if head_kind == .Key {
		s.key_count -= 1
		s.can_compose = true
	} else {
		s.can_compose = (head_kind == .Start_Check)
	}
	s.len -= 1
	s.drain_ops += 1
	return .Pop
}

// Finish the outermost callback (and any active drain pass).
// Returns true iff `call_open` transitioned from true to false.
@(raven_checked)
end_callback :: proc(s: ^State) -> bool {
	s.draining = false
	s.drain_ops = 0
	if !s.call_open {
		return false
	}
	s.call_open = false
	s.can_compose = false
	s.activating = false
	return true
}

// Resume draining queued events after a previous pass stopped at the drain limit.
@(raven_checked)
resume :: proc(s: ^State) -> bool {
	if s.closed || s.call_open || s.activating || s.len == 0 {
		return false
	}
	s.call_open = true
	s.can_compose = false
	s.draining = true
	s.drain_ops = 0
	return true
}

// Drop all queued `.Key` events when secure input activates, preserving queued lifecycle events.
@(raven_checked)
drop_keys_secure :: proc(s: ^State) -> u16 {
	if s.key_count == 0 {
		return 0
	}
	dropped := s.key_count
	s.len -= dropped
	s.key_count = 0
	return dropped
}

// Mark closing (and optionally closed), clear all queued events, and return dropped key count.
@(raven_checked)
clear_for_close :: proc(s: ^State, mark_closed: bool) -> u16 {
	dropped := s.key_count
	s.len = 0
	s.key_count = 0
	s.closing = true
	s.pending_active = false
	if mark_closed {
		s.closed = true
		s.active = false
		s.activating = false
		s.draining = false
		s.drain_ops = 0
	}
	return dropped
}

// Apply an active/inactive transition and synchronize `pending_active` with queued events.
@(raven_checked)
set_active :: proc(s: ^State, active: bool, final_active: bool) {
	if s.closed {
		return
	}
	s.active = active
	if active {
		s.activating = false
	}
	if s.len == 0 {
		s.pending_active = active
	} else {
		s.pending_active = final_active
	}
}

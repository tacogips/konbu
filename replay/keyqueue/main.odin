package main

// Native replay driver for specs/keyqueue_spec.qnt against konbu:core/keyqueue.

import "core:os"
import kq "konbu:core/keyqueue"
import q "../../quint-odin"

Replay_State :: struct {
	state:             kq.State,
	last_key_decision: kq.Key_Action,
	last_key_drop:     bool,
	last_key_dropped:  u16,
	last_key_push_sec: bool,
	last_key_resume:   bool,
	last_ev_decision:  kq.Event_Action,
	last_ev_resume:    bool,
	last_bool_out:     bool,
	last_pop_out:      kq.Pop_Action,
	last_u16_out:      u16,
}

kind_from_int :: proc(k: i64) -> kq.Event_Kind {
	switch k {
	case 0: return .Key
	case 1: return .Commit
	case 2: return .Mode
	case 3: return .Activate
	case 4: return .Deactivate
	case 5: return .Secure_Check
	}
	return .Start_Check
}

key_action_to_expected :: proc(a: kq.Key_Action) -> Key_Action {
	switch a {
	case .Pass_Through: return Key_Action_Key_Action_Pass_Through{}
	case .Drop_Close:   return Key_Action_Key_Action_Drop_Close{}
	case .Work_Now:     return Key_Action_Key_Action_Work_Now{}
	case .Enqueue:      return Key_Action_Key_Action_Enqueue{}
	case .Overflow:     return Key_Action_Key_Action_Overflow{}
	}
	return Key_Action_Key_Action_Pass_Through{}
}

event_action_to_expected :: proc(a: kq.Event_Action) -> Event_Action {
	switch a {
	case .Ignore:   return Event_Action_Event_Action_Ignore{}
	case .Work_Now: return Event_Action_Event_Action_Work_Now{}
	case .Enqueue:  return Event_Action_Event_Action_Enqueue{}
	case .Full:     return Event_Action_Event_Action_Full{}
	}
	return Event_Action_Event_Action_Ignore{}
}

pop_action_to_expected :: proc(a: kq.Pop_Action) -> Pop_Action {
	switch a {
	case .Empty:     return Pop_Action_Pop_Action_Empty{}
	case .Limit_Hit: return Pop_Action_Pop_Action_Limit_Hit{}
	case .Pop:       return Pop_Action_Pop_Action_Pop{}
	}
	return Pop_Action_Pop_Action_Empty{}
}

clear_outputs :: proc(s: ^Replay_State) {
	s.last_key_decision = .Pass_Through
	s.last_key_drop = false
	s.last_key_dropped = 0
	s.last_key_push_sec = false
	s.last_key_resume = false
	s.last_ev_decision = .Ignore
	s.last_ev_resume = false
	s.last_bool_out = false
	s.last_pop_out = .Empty
	s.last_u16_out = 0
}

apply_init :: proc(s: ^Replay_State, a: Action) -> bool {
	init_act, ok := a.(Action_Init)
	if !ok {
		return false
	}
	switch init_act.value {
	case 0:
		s^ = Replay_State{
			state = kq.State{
				key_cap     = 2,
				total_cap   = 4,
				drain_limit = 2,
			},
		}
		return true
	case 1:
		s^ = Replay_State{
			state = kq.State{
				key_cap        = 2,
				total_cap      = 4,
				drain_limit    = 2,
				active         = true,
				pending_active = true,
			},
		}
		return true
	case 2:
		s^ = Replay_State{
			state = kq.State{
				key_cap        = 3,
				total_cap      = 5,
				drain_limit    = 3,
				active         = true,
				pending_active = true,
			},
		}
		return true
	}
	return false
}

apply_step :: proc(s: ^Replay_State, a: Action) -> bool {
	clear_outputs(s)
	switch act in a {
	case Action_Init:
		return false
	case Action_KeyArrive:
		res := kq.key_arrive(&s.state, act.secure_now, act.has_comp, act.idle_passthrough)
		s.last_key_decision = res.decision
		s.last_key_drop = res.drop_keys
		s.last_key_dropped = res.dropped_keys
		s.last_key_push_sec = res.push_secure
		s.last_key_resume = res.resume_drain
		return true
	case Action_EventArrive:
		res := kq.event_arrive(&s.state, kind_from_int(act.value))
		s.last_ev_decision = res.decision
		s.last_ev_resume = res.resume_drain
		return true
	case Action_BeginCallback:
		s.last_bool_out = kq.begin_callback(&s.state, act.value)
		return true
	case Action_DeliverUnconsumed:
		s.last_bool_out = kq.deliver_unconsumed(&s.state, act.consumed, act.secure)
		return true
	case Action_BeginDrain:
		s.last_bool_out = kq.begin_drain(&s.state)
		return true
	case Action_Pop:
		s.last_pop_out = kq.pop(&s.state, kind_from_int(act.value))
		return true
	case Action_EndCallback:
		s.last_bool_out = kq.end_callback(&s.state)
		return true
	case Action_Resume:
		s.last_bool_out = kq.resume(&s.state)
		return true
	case Action_DropKeysSecure:
		s.last_u16_out = kq.drop_keys_secure(&s.state)
		return true
	case Action_ClearForClose:
		s.last_u16_out = kq.clear_for_close(&s.state, act.value)
		return true
	case Action_SetActive:
		kq.set_active(&s.state, act.active, act.final_active)
		return true
	}
	return false
}

compare :: proc(s: ^Replay_State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "st.key_cap", expected.st.key_cap, i64(s.state.key_cap)) && ok
	ok = q.check_field(diffs, "st.total_cap", expected.st.total_cap, i64(s.state.total_cap)) && ok
	ok = q.check_field(diffs, "st.drain_limit", expected.st.drain_limit, i64(s.state.drain_limit)) && ok
	ok = q.check_field(diffs, "st.len", expected.st.len, i64(s.state.len)) && ok
	ok = q.check_field(diffs, "st.key_count", expected.st.key_count, i64(s.state.key_count)) && ok
	ok = q.check_field(diffs, "st.active", expected.st.active, s.state.active) && ok
	ok = q.check_field(diffs, "st.pending_active", expected.st.pending_active, s.state.pending_active) && ok
	ok = q.check_field(diffs, "st.activating", expected.st.activating, s.state.activating) && ok
	ok = q.check_field(diffs, "st.closing", expected.st.closing, s.state.closing) && ok
	ok = q.check_field(diffs, "st.closed", expected.st.closed, s.state.closed) && ok
	ok = q.check_field(diffs, "st.call_open", expected.st.call_open, s.state.call_open) && ok
	ok = q.check_field(diffs, "st.can_compose", expected.st.can_compose, s.state.can_compose) && ok
	ok = q.check_field(diffs, "st.draining", expected.st.draining, s.state.draining) && ok
	ok = q.check_field(diffs, "st.drain_ops", expected.st.drain_ops, i64(s.state.drain_ops)) && ok

	ok = q.check_field(diffs, "last_key_decision", expected.last_key_decision, key_action_to_expected(s.last_key_decision)) && ok
	ok = q.check_field(diffs, "last_key_drop", expected.last_key_drop, s.last_key_drop) && ok
	ok = q.check_field(diffs, "last_key_dropped", expected.last_key_dropped, i64(s.last_key_dropped)) && ok
	ok = q.check_field(diffs, "last_key_push_sec", expected.last_key_push_sec, s.last_key_push_sec) && ok
	ok = q.check_field(diffs, "last_key_resume", expected.last_key_resume, s.last_key_resume) && ok
	ok = q.check_field(diffs, "last_ev_decision", expected.last_ev_decision, event_action_to_expected(s.last_ev_decision)) && ok
	ok = q.check_field(diffs, "last_ev_resume", expected.last_ev_resume, s.last_ev_resume) && ok
	ok = q.check_field(diffs, "last_bool_out", expected.last_bool_out, s.last_bool_out) && ok
	ok = q.check_field(diffs, "last_pop_out", expected.last_pop_out, pop_action_to_expected(s.last_pop_out)) && ok
	ok = q.check_field(diffs, "last_u16_out", expected.last_u16_out, i64(s.last_u16_out)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	switch _ in a {
	case Action_Init:              return "Init"
	case Action_KeyArrive:         return "KeyArrive"
	case Action_EventArrive:       return "EventArrive"
	case Action_BeginCallback:     return "BeginCallback"
	case Action_DeliverUnconsumed: return "DeliverUnconsumed"
	case Action_BeginDrain:        return "BeginDrain"
	case Action_Pop:               return "Pop"
	case Action_EndCallback:       return "EndCallback"
	case Action_Resume:            return "Resume"
	case Action_DropKeysSecure:    return "DropKeysSecure"
	case Action_ClearForClose:     return "ClearForClose"
	case Action_SetActive:         return "SetActive"
	}
	return "?"
}

main :: proc() {
	driver := q.Driver(Replay_State, Expected, Action){
		name            = "keyqueue",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
	}
	os.exit(q.run_cli(driver))
}

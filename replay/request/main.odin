package main

// Native replay driver for specs/request_spec.qnt against konbu:core/request.

import "core:os"
import req "konbu:core/request"
import q "../../quint-odin"

Replay_State :: struct {
	slots:           req.Slots,
	last_pub_ok:     bool,
	last_replaced:   u32,
	last_task:       req.Task,
	last_gen_ok:     bool,
	last_delivery:   req.Delivery,
	last_fin_ticket: u32,
	last_dropped:    u32,
	last_inv_ok:     bool,
	last_del_out:    req.Delivery,
}

kind_from_int :: proc(k: i64) -> req.Kind {
	switch k {
	case 1: return .Rank
	case 2: return .Check
	}
	return .None
}

status_from_int :: proc(s: i64) -> req.Finish_Status {
	switch s {
	case 0: return .Done
	case 1: return .Cancelled
	case 2: return .Deadline
	}
	return .Failed
}

delivery_from_int :: proc(d: i64) -> req.Delivery {
	switch d {
	case 0: return .Drop
	case 1: return .Status
	}
	return .Scores
}

kind_to_expected :: proc(k: req.Kind) -> Kind {
	switch k {
	case .None:  return Kind_Kind_None{}
	case .Rank:  return Kind_Kind_Rank{}
	case .Check: return Kind_Kind_Check{}
	}
	return Kind_Kind_None{}
}

model_to_expected :: proc(m: req.Model) -> Model {
	switch m {
	case .Off:     return Model_Model_Off{}
	case .Loading: return Model_Model_Loading{}
	case .Ready:   return Model_Model_Ready{}
	}
	return Model_Model_Off{}
}

task_to_expected :: proc(t: req.Task) -> Task {
	switch t {
	case .Wait:  return Task_Task_Wait{}
	case .Open:  return Task_Task_Open{}
	case .Score: return Task_Task_Score{}
	case .Stop:  return Task_Task_Stop{}
	}
	return Task_Task_Wait{}
}

delivery_to_expected :: proc(d: req.Delivery) -> Delivery {
	switch d {
	case .Drop:   return Delivery_Delivery_Drop{}
	case .Status: return Delivery_Delivery_Status{}
	case .Scores: return Delivery_Delivery_Scores{}
	}
	return Delivery_Delivery_Drop{}
}

clear_outputs :: proc(s: ^Replay_State) {
	s.last_pub_ok = false
	s.last_replaced = 0
	s.last_task = .Wait
	s.last_gen_ok = false
	s.last_delivery = .Drop
	s.last_fin_ticket = 0
	s.last_dropped = 0
	s.last_inv_ok = false
	s.last_del_out = .Drop
}

apply_init :: proc(s: ^Replay_State, a: Action) -> bool {
	init_act, ok := a.(Action_Init)
	if !ok {
		return false
	}
	switch init_act.value {
	case 0:
		s^ = Replay_State{
			slots = req.Slots{
				model = .Loading,
				want  = 1,
			},
		}
		return true
	case 1:
		s^ = Replay_State{
			slots = req.Slots{
				model = .Ready,
				want  = 1,
				have  = 1,
				fails = 0,
			},
		}
		return true
	case 2:
		s^ = Replay_State{
			slots = req.Slots{
				model = .Ready,
				want  = 1,
				have  = 1,
				fails = 2,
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
	case Action_Publish:
		if act.ticket < 0 || act.ticket > i64(max(u32)) {
			return false
		}
		res := req.publish(&s.slots, u32(act.ticket), kind_from_int(act.kind))
		s.last_pub_ok = res.outcome == .Queued
		s.last_replaced = res.replaced
		return true
	case Action_Take:
		s.last_task = req.take(&s.slots)
		return true
	case Action_BeginGenerate:
		s.last_gen_ok = req.begin_generate(&s.slots)
		return true
	case Action_Finish:
		res := req.finish(&s.slots, status_from_int(act.value))
		s.last_delivery = res.delivery
		s.last_fin_ticket = res.ticket
		s.last_dropped = res.dropped
		return true
	case Action_Reload:
		s.last_dropped = req.reload(&s.slots)
		return true
	case Action_Opened:
		if act.version < 0 || act.version > i64(max(u32)) {
			return false
		}
		s.last_dropped = req.opened(&s.slots, u32(act.version), act.ok)
		return true
	case Action_Invalidate:
		if act.value < 0 || act.value > i64(max(u32)) {
			return false
		}
		s.last_inv_ok = req.invalidate(&s.slots, u32(act.value))
		return true
	case Action_Deliver:
		if act.ticket < 0 || act.ticket > i64(max(u32)) || act.model_version < 0 || act.model_version > i64(max(u32)) {
			return false
		}
		s.last_del_out = req.deliver(
			&s.slots,
			u32(act.ticket),
			u32(act.model_version),
			delivery_from_int(act.initial),
			act.expired,
		)
		return true
	case Action_Stop:
		s.last_dropped = req.stop(&s.slots)
		return true
	}
	return false
}

compare :: proc(s: ^Replay_State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "st.waiting", expected.st.waiting, i64(s.slots.waiting)) && ok
	ok = q.check_field(diffs, "st.running", expected.st.running, i64(s.slots.running)) && ok
	ok = q.check_field(diffs, "st.waiting_kind", expected.st.waiting_kind, kind_to_expected(s.slots.waiting_kind)) && ok
	ok = q.check_field(diffs, "st.running_kind", expected.st.running_kind, kind_to_expected(s.slots.running_kind)) && ok
	ok = q.check_field(diffs, "st.latest", expected.st.latest, i64(s.slots.latest)) && ok
	ok = q.check_field(diffs, "st.latest_invalidated", expected.st.latest_invalidated, s.slots.latest_invalidated) && ok
	ok = q.check_field(diffs, "st.generating", expected.st.generating, s.slots.generating) && ok
	ok = q.check_field(diffs, "st.cancel", expected.st.cancel, s.slots.cancel) && ok
	ok = q.check_field(diffs, "st.stopping", expected.st.stopping, s.slots.stopping) && ok
	ok = q.check_field(diffs, "st.model", expected.st.model, model_to_expected(s.slots.model)) && ok
	ok = q.check_field(diffs, "st.want", expected.st.want, i64(s.slots.want)) && ok
	ok = q.check_field(diffs, "st.have", expected.st.have, i64(s.slots.have)) && ok
	ok = q.check_field(diffs, "st.fails", expected.st.fails, i64(s.slots.fails)) && ok

	ok = q.check_field(diffs, "last_pub_ok", expected.last_pub_ok, s.last_pub_ok) && ok
	ok = q.check_field(diffs, "last_replaced", expected.last_replaced, i64(s.last_replaced)) && ok
	ok = q.check_field(diffs, "last_task", expected.last_task, task_to_expected(s.last_task)) && ok
	ok = q.check_field(diffs, "last_gen_ok", expected.last_gen_ok, s.last_gen_ok) && ok
	ok = q.check_field(diffs, "last_delivery", expected.last_delivery, delivery_to_expected(s.last_delivery)) && ok
	ok = q.check_field(diffs, "last_fin_ticket", expected.last_fin_ticket, i64(s.last_fin_ticket)) && ok
	ok = q.check_field(diffs, "last_dropped", expected.last_dropped, i64(s.last_dropped)) && ok
	ok = q.check_field(diffs, "last_inv_ok", expected.last_inv_ok, s.last_inv_ok) && ok
	ok = q.check_field(diffs, "last_del_out", expected.last_del_out, delivery_to_expected(s.last_del_out)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	switch _ in a {
	case Action_Init:       return "Init"
	case Action_Publish:    return "Publish"
	case Action_Take:          return "Take"
	case Action_BeginGenerate: return "BeginGenerate"
	case Action_Finish:        return "Finish"
	case Action_Reload:     return "Reload"
	case Action_Opened:     return "Opened"
	case Action_Invalidate: return "Invalidate"
	case Action_Deliver:    return "Deliver"
	case Action_Stop:       return "Stop"
	}
	return "?"
}

main :: proc() {
	driver := q.Driver(Replay_State, Expected, Action){
		name            = "request",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
	}
	os.exit(q.run_cli(driver))
}

package main

// Native replay driver for specs/fix_spec.qnt against konbu:core/fix.

import "core:os"
import fx "konbu:core/fix"
import q "../../quint-odin"

Replay_State :: struct {
	st:        fx.Fix,
	last_bool: bool,
	last_next: fx.Next,
	last_step: fx.Step,
}

phase_to_expected :: proc(p: fx.Phase) -> Phase {
	switch p {
	case .Idle:     return Phase_Phase_Idle{}
	case .Checking: return Phase_Phase_Checking{}
	case .Showing:  return Phase_Phase_Showing{}
	case .Applying: return Phase_Phase_Applying{}
	}
	return Phase_Phase_Idle{}
}

next_to_expected :: proc(n: fx.Next) -> Next {
	switch n {
	case .Ignore:   return Next_Next_Ignore{}
	case .Publish:  return Next_Next_Publish{}
	case .Finished: return Next_Next_Finished{}
	}
	return Next_Next_Ignore{}
}

apply_mode_to_expected :: proc(m: fx.Apply_Mode) -> Apply_Mode {
	switch m {
	case .None:         return Apply_Mode_Apply_Mode_None{}
	case .One:          return Apply_Mode_Apply_Mode_One{}
	case .All_Eligible: return Apply_Mode_Apply_Mode_All_Eligible{}
	case .Revert:       return Apply_Mode_Apply_Mode_Revert{}
	}
	return Apply_Mode_Apply_Mode_None{}
}

step_to_expected :: proc(st: fx.Step) -> Step {
	switch st {
	case .None:    return Step_Step_None{}
	case .Verify:  return Step_Step_Verify{}
	case .Replace: return Step_Step_Replace{}
	case .Done:    return Step_Step_Done{}
	case .Failed:  return Step_Step_Failed{}
	}
	return Step_Step_None{}
}

apply_init :: proc(s: ^Replay_State, a: Action) -> bool {
	init_act, ok := a.(Action_Init)
	if !ok {
		return false
	}
	switch init_act.value {
	case 0:
		s^ = Replay_State{}
		return true
	case 1:
		s^ = Replay_State{
			st = fx.Fix{session = fx.MAX_SESSION},
		}
		return true
	case 2:
		s^ = Replay_State{
			st = fx.Fix{
				phase   = .Checking,
				session = 1,
				batch   = 32,
				part    = 0,
				parts   = 1,
				missed  = 3,
				in_part = 31,
			},
		}
		return true
	case 3:
		s^ = Replay_State{
			st = fx.Fix{
				phase   = .Showing,
				session = 1,
				part    = 1,
				parts   = 2,
				missed  = 1,
			},
		}
		return true
	case 4:
		s^ = Replay_State{
			st = fx.Fix{
				phase    = .Showing,
				session  = 1,
				count    = 3,
				cursor   = 0,
				eligible = 5,
				pending  = 5,
				part     = 1,
				parts    = 1,
			},
		}
		return true
	case 5:
		s^ = Replay_State{
			st = fx.Fix{
				phase    = .Showing,
				session  = 1,
				count    = 32,
				cursor   = 31,
				eligible = 2147549188,
				applied  = 260,
				skipped  = 16,
				pending  = 2147549184,
				part     = 1,
				parts    = 1,
			},
		}
		return true
	}
	return false
}

apply_step :: proc(s: ^Replay_State, a: Action) -> bool {
	s.last_bool = false
	s.last_next = .Ignore
	s.last_step = .None
	switch act in a {
	case Action_Init:
		return false
	case Action_Begin:
		if act.value < 0 || act.value > i64(max(u16)) {
			return false
		}
		s.last_bool = fx.begin(&s.st, u16(act.value))
		return true
	case Action_BatchDone:
		if act.session < 0 || act.session > i64(max(u32)) || act.batch < 0 || act.batch > i64(max(u16)) {
			return false
		}
		s.last_next = fx.batch_done(&s.st, u32(act.session), u16(act.batch), act.ok, act.last_of_part)
		return true
	case Action_Cut:
		s.last_bool = fx.cut(&s.st)
		return true
	case Action_Found:
		if act.count < 0 || act.count > i64(max(u8)) || act.eligible < 0 || act.eligible > i64(max(u32)) {
			return false
		}
		s.last_bool = fx.found(&s.st, u8(act.count), u32(act.eligible))
		return true
	case Action_Move:
		dir := fx.Dir.Prev if act.value == 0 else fx.Dir.Next
		s.last_bool = fx.move(&s.st, dir)
		return true
	case Action_ApplyOne:
		s.last_step = fx.apply_one(&s.st)
		return true
	case Action_ApplyAllEligible:
		s.last_step = fx.apply_all_eligible(&s.st)
		return true
	case Action_Verified:
		s.last_step = fx.verified(&s.st, act.value)
		return true
	case Action_Replaced:
		s.last_step = fx.replaced(&s.st, act.value)
		return true
	case Action_Revert:
		s.last_step = fx.revert(&s.st)
		return true
	case Action_End:
		s.last_bool = fx.end(&s.st)
		return true
	}
	return false
}

compare :: proc(s: ^Replay_State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "st.phase", expected.st.phase, phase_to_expected(s.st.phase)) && ok
	ok = q.check_field(diffs, "st.count", expected.st.count, i64(s.st.count)) && ok
	ok = q.check_field(diffs, "st.cursor", expected.st.cursor, i64(s.st.cursor)) && ok
	ok = q.check_field(diffs, "st.target", expected.st.target, i64(s.st.target)) && ok
	ok = q.check_field(diffs, "st.eligible", expected.st.eligible, i64(s.st.eligible)) && ok
	ok = q.check_field(diffs, "st.applied", expected.st.applied, i64(s.st.applied)) && ok
	ok = q.check_field(diffs, "st.skipped", expected.st.skipped, i64(s.st.skipped)) && ok
	ok = q.check_field(diffs, "st.pending", expected.st.pending, i64(s.st.pending)) && ok
	ok = q.check_field(diffs, "st.session", expected.st.session, i64(s.st.session)) && ok
	ok = q.check_field(diffs, "st.batch", expected.st.batch, i64(s.st.batch)) && ok
	ok = q.check_field(diffs, "st.part", expected.st.part, i64(s.st.part)) && ok
	ok = q.check_field(diffs, "st.parts", expected.st.parts, i64(s.st.parts)) && ok
	ok = q.check_field(diffs, "st.missed", expected.st.missed, i64(s.st.missed)) && ok
	ok = q.check_field(diffs, "st.u_in_part", expected.st.u_in_part, i64(s.st.in_part)) && ok
	ok = q.check_field(diffs, "st.apply_mode", expected.st.apply_mode, apply_mode_to_expected(s.st.apply_mode)) && ok
	ok = q.check_field(diffs, "st.ready", expected.st.ready, s.st.ready) && ok
	ok = q.check_field(diffs, "st.target_eligible", expected.st.target_eligible, s.st.target_eligible) && ok

	ok = q.check_field(diffs, "last_bool", expected.last_bool, s.last_bool) && ok
	ok = q.check_field(diffs, "last_next", expected.last_next, next_to_expected(s.last_next)) && ok
	ok = q.check_field(diffs, "last_step", expected.last_step, step_to_expected(s.last_step)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	switch _ in a {
	case Action_Init:             return "Init"
	case Action_Begin:            return "Begin"
	case Action_BatchDone:        return "BatchDone"
	case Action_Cut:              return "Cut"
	case Action_Found:            return "Found"
	case Action_Move:             return "Move"
	case Action_ApplyOne:         return "ApplyOne"
	case Action_ApplyAllEligible: return "ApplyAllEligible"
	case Action_Verified:         return "Verified"
	case Action_Replaced:         return "Replaced"
	case Action_Revert:           return "Revert"
	case Action_End:              return "End"
	}
	return "?"
}

main :: proc() {
	driver := q.Driver(Replay_State, Expected, Action){
		name            = "fix",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
	}
	os.exit(q.run_cli(driver))
}

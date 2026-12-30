package main

import "core:os"
import qm "konbu:core/qmini"
import q "../../quint-odin"

Replay_State :: struct {
	st:      qm.State,
	ret_val: u8,
}

apply_init :: proc(s: ^Replay_State, a: Action) -> bool {
	if _, ok := a.(Action_Init); !ok {
		return false
	}
	s^ = Replay_State{}
	return true
}

apply_step :: proc(s: ^Replay_State, a: Action) -> bool {
	switch _ in a {
	case Action_Init:
		return false
	case Action_Bump:
		s.ret_val = qm.bump(&s.st)
		return true
	case Action_Reset:
		s.ret_val = qm.reset(&s.st)
		return true
	}
	return false
}

compare :: proc(s: ^Replay_State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "st.count", expected.st.count, i64(s.st.count)) && ok
	ok = q.check_field(diffs, "ret_val", expected.ret_val, i64(s.ret_val)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	switch _ in a {
	case Action_Init:  return "Init"
	case Action_Bump:  return "Bump"
	case Action_Reset: return "Reset"
	}
	return "?"
}

main :: proc() {
	driver := q.Driver(Replay_State, Expected, Action){
		name            = "qmini",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
	}
	os.exit(q.run_cli(driver))
}

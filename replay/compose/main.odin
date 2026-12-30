package main

// Native replay driver for specs/compose_spec.qnt against konbu:core/compose.

import "core:os"
import cmp "konbu:core/compose"
import q "../../quint-odin"

Replay_State :: struct {
	st:       cmp.Compose,
	last_eff: cmp.Effect,
}

mode_to_expected :: proc(m: cmp.Mode) -> Mode {
	switch m {
	case .Empty:   return Mode_Mode_Empty{}
	case .Edit:    return Mode_Mode_Edit{}
	case .Convert: return Mode_Mode_Convert{}
	case .Choose:  return Mode_Mode_Choose{}
	}
	return Mode_Mode_Empty{}
}

commit_result_from_action :: proc(c: Commit_Result) -> (cmp.Commit_Result, bool) {
	switch _ in c {
	case Commit_Result_Commit_Result_Confirmed: return .Confirmed, true
	case Commit_Result_Commit_Result_Failed:    return .Failed, true
	case Commit_Result_Commit_Result_Unknown:   return .Unknown, true
	}
	return .Unknown, false
}

apply_init :: proc(s: ^Replay_State, a: Action) -> bool {
	init_act, ok := a.(Action_Init)
	if !ok {
		return false
	}
	switch init_act.value {
	case 0:
		s^ = Replay_State{
			st = cmp.Compose{live = true},
		}
		return true
	case 1:
		s^ = Replay_State{
			st = cmp.Compose{live = false},
		}
		return true
	case 2:
		s^ = Replay_State{
			st = cmp.Compose{
				mode       = .Edit,
				live       = false,
				reading    = 3,
				gen        = cmp.MAX_GEN,
				held       = true,
				has_result = true,
			},
		}
		return true
	case 3:
		s^ = Replay_State{
			st = cmp.Compose{
				mode    = .Edit,
				live    = true,
				reading = 5,
				settled = 5,
				gen     = cmp.MAX_GEN,
			},
		}
		return true
	case 4:
		s^ = Replay_State{
			st = cmp.Compose{
				live = true,
				undo = 2,
				gen  = cmp.MAX_GEN,
			},
		}
		return true
	case 5:
		s^ = Replay_State{
			st = cmp.Compose{
				mode       = .Convert,
				live       = false,
				reading    = 3,
				gen        = 1,
				held       = true,
				has_result = true,
			},
		}
		return true
	}
	return false
}

apply_step :: proc(s: ^Replay_State, a: Action) -> bool {
	switch act in a {
	case Action_Init:
		return false
	case Action_TypeKana:
		if act.value < 0 || act.value > i64(max(u16)) {
			return false
		}
		s.last_eff = cmp.type_kana(&s.st, u16(act.value))
		return true
	case Action_Erase:
		s.last_eff = cmp.erase(&s.st)
		return true
	case Action_Enter:
		s.last_eff = cmp.enter(&s.st)
		return true
	case Action_Space:
		s.last_eff = cmp.space(&s.st)
		return true
	case Action_Choose:
		s.last_eff = cmp.choose(&s.st)
		return true
	case Action_Escape:
		s.last_eff = cmp.escape(&s.st)
		return true
	case Action_Finish:
		s.last_eff = cmp.finish(&s.st)
		return true
	case Action_Settle:
		if act.value < 0 || act.value > i64(max(u16)) {
			return false
		}
		s.last_eff = cmp.settle(&s.st, u16(act.value))
		return true
	case Action_Trim:
		if act.value < 0 || act.value > i64(max(u16)) {
			return false
		}
		s.last_eff = cmp.trim(&s.st, u16(act.value))
		return true
	case Action_CommitDone:
		res, ok := commit_result_from_action(act.value)
		if !ok {
			return false
		}
		s.last_eff = cmp.commit_done(&s.st, res)
		return true
	case Action_Scores:
		if act.gen < 0 || act.gen > i64(max(u32)) {
			return false
		}
		s.last_eff = cmp.scores(&s.st, u32(act.gen), act.ok, act.again)
		return true
	case Action_AddGenerated:
		if act.gen < 0 || act.gen > i64(max(u32)) || act.count < 0 || act.count > i64(max(u8)) {
			return false
		}
		s.last_eff = cmp.add_generated(&s.st, u32(act.gen), u8(act.count))
		return true
	case Action_PendingEdit:
		s.last_eff = cmp.pending_edit(&s.st)
		return true
	case Action_UndoBegin:
		s.last_eff = cmp.undo_begin(&s.st)
		return true
	case Action_UndoDone:
		s.last_eff = cmp.undo_done(&s.st, act.value)
		return true
	case Action_SetSecure:
		s.last_eff = cmp.set_secure(&s.st, act.value)
		return true
	case Action_SetLive:
		s.last_eff = cmp.set_live(&s.st, act.value)
		return true
	case Action_CancelUndo:
		s.last_eff = cmp.cancel_undo(&s.st)
		return true
	case Action_AbortMark:
		s.last_eff = cmp.abort_mark(&s.st)
		return true
	case Action_ReplaceLast:
		s.last_eff = cmp.replace_last(&s.st)
		return true
	}
	return false
}

compare :: proc(s: ^Replay_State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "st.mode", expected.st.mode, mode_to_expected(s.st.mode)) && ok
	ok = q.check_field(diffs, "st.live", expected.st.live, s.st.live) && ok
	ok = q.check_field(diffs, "st.secure", expected.st.secure, s.st.secure) && ok
	ok = q.check_field(diffs, "st.reading", expected.st.reading, i64(s.st.reading)) && ok
	ok = q.check_field(diffs, "st.settled", expected.st.settled, i64(s.st.settled)) && ok
	ok = q.check_field(diffs, "st.gen", expected.st.gen, i64(s.st.gen)) && ok
	ok = q.check_field(diffs, "st.refined", expected.st.refined, i64(s.st.refined)) && ok
	ok = q.check_field(diffs, "st.held", expected.st.held, s.st.held) && ok
	ok = q.check_field(diffs, "st.has_result", expected.st.has_result, s.st.has_result) && ok
	ok = q.check_field(diffs, "st.escaped", expected.st.escaped, s.st.escaped) && ok
	ok = q.check_field(diffs, "st.undo", expected.st.undo, i64(s.st.undo)) && ok
	ok = q.check_field(diffs, "st.undoing", expected.st.undoing, s.st.undoing) && ok
	ok = q.check_field(diffs, "st.pending_insert", expected.st.pending_insert, i64(s.st.pending_insert)) && ok
	ok = q.check_field(diffs, "st.pending_undo", expected.st.pending_undo, s.st.pending_undo) && ok
	ok = q.check_field(diffs, "st.gen_cands", expected.st.gen_cands, i64(s.st.gen_cands)) && ok

	ok = q.check_field(diffs, "last_eff.insert", expected.last_eff.insert, i64(s.last_eff.insert)) && ok
	ok = q.check_field(diffs, "last_eff.keep", expected.last_eff.keep, i64(s.last_eff.keep)) && ok
	ok = q.check_field(diffs, "last_eff.convert", expected.last_eff.convert, s.last_eff.convert) && ok
	ok = q.check_field(diffs, "last_eff.request", expected.last_eff.request, s.last_eff.request) && ok
	ok = q.check_field(diffs, "last_eff.second", expected.last_eff.second, s.last_eff.second) && ok
	ok = q.check_field(diffs, "last_eff.apply", expected.last_eff.apply, s.last_eff.apply) && ok
	ok = q.check_field(diffs, "last_eff.accepted", expected.last_eff.accepted, s.last_eff.accepted) && ok
	ok = q.check_field(diffs, "last_eff.cancel", expected.last_eff.cancel, s.last_eff.cancel) && ok
	ok = q.check_field(diffs, "last_eff.close_list", expected.last_eff.close_list, s.last_eff.close_list) && ok
	ok = q.check_field(diffs, "last_eff.pass", expected.last_eff.pass, s.last_eff.pass) && ok
	ok = q.check_field(diffs, "last_eff.show_raw", expected.last_eff.show_raw, s.last_eff.show_raw) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	switch _ in a {
	case Action_Init:       return "Init"
	case Action_TypeKana:   return "TypeKana"
	case Action_Erase:      return "Erase"
	case Action_Enter:      return "Enter"
	case Action_Space:      return "Space"
	case Action_Choose:     return "Choose"
	case Action_Escape:     return "Escape"
	case Action_Finish:     return "Finish"
	case Action_Settle:     return "Settle"
	case Action_Trim:       return "Trim"
	case Action_CommitDone: return "CommitDone"
	case Action_Scores:       return "Scores"
	case Action_AddGenerated: return "AddGenerated"
	case Action_PendingEdit:  return "PendingEdit"
	case Action_UndoBegin:   return "UndoBegin"
	case Action_UndoDone:   return "UndoDone"
	case Action_SetSecure:  return "SetSecure"
	case Action_SetLive:    return "SetLive"
	case Action_CancelUndo: return "CancelUndo"
	case Action_AbortMark:   return "AbortMark"
	case Action_ReplaceLast: return "ReplaceLast"
	}
	return "?"
}

main :: proc() {
	driver := q.Driver(Replay_State, Expected, Action){
		name            = "compose",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
	}
	os.exit(q.run_cli(driver))
}

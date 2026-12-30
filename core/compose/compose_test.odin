#+test
package compose

import "core:testing"

@(test)
test_live_typing_and_two_round_scores :: proc(t: ^testing.T) {
	c := Compose{live = true}

	// 1 kana stays kana: no convert, no request
	e1 := type_kana(&c, 1)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.reading, u16(1))
	testing.expect_value(t, e1.convert, false)
	testing.expect_value(t, e1.request, false)

	// 2nd kana converts and requests
	e2 := type_kana(&c, 1)
	testing.expect_value(t, c.reading, u16(2))
	testing.expect_value(t, e2.convert, true)
	testing.expect_value(t, e2.request, true)
	testing.expect_value(t, e2.cancel, true)
	gen2 := c.gen

	// Stale score is ignored
	es := scores(&c, gen2 - 1, true, false)
	testing.expect_value(t, es.apply, false)
	testing.expect_value(t, es.second, false)
	testing.expect_value(t, es.accepted, false)
	testing.expect_value(t, c.refined, u32(0))

	// Round 1 asks for round 2 -> held = true, apply = false, second = true, accepted = true
	er1 := scores(&c, gen2, true, true)
	testing.expect_value(t, er1.second, true)
	testing.expect_value(t, er1.apply, false)
	testing.expect_value(t, er1.accepted, true)
	testing.expect_value(t, c.held, true)
	testing.expect_value(t, c.refined, u32(0))

	// Round 2 fails -> held round 1 is applied, generation finalized, accepted = true
	er2 := scores(&c, gen2, false, false)
	testing.expect_value(t, er2.apply, true)
	testing.expect_value(t, er2.second, false)
	testing.expect_value(t, er2.accepted, true)
	testing.expect_value(t, c.held, false)
	testing.expect_value(t, c.refined, gen2)

	// Extra scores for finalized generation do nothing (revised_once)
	er3 := scores(&c, gen2, true, false)
	testing.expect_value(t, er3.apply, false)
	testing.expect_value(t, er3.second, false)
	testing.expect_value(t, er3.accepted, false)
}

@(test)
test_classic_conversion_before_and_after_space :: proc(t: ^testing.T) {
	// Case A: model result arrives before Space
	c := Compose{live = false}
	e1 := type_kana(&c, 3)
	testing.expect_value(t, e1.convert, false)
	testing.expect_value(t, e1.request, true)

	es := scores(&c, c.gen, true, false)
	testing.expect_value(t, es.apply, false) // classic_quiet
	testing.expect_value(t, es.accepted, true)
	testing.expect_value(t, c.refined, c.gen)
	testing.expect_value(t, c.has_result, true)

	sp1 := space(&c)
	testing.expect_value(t, c.mode, Mode.Convert)
	testing.expect_value(t, sp1.convert, true)
	testing.expect_value(t, sp1.apply, true)

	// Second Space opens candidate list; scores are frozen
	sp2 := space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	testing.expect_value(t, sp2.apply, false)

	// Typing another kana in Choose stages commit of conversion and starts new Edit
	e2 := type_kana(&c, 2)
	testing.expect_value(t, e2.insert, u16(3))
	testing.expect_value(t, e2.close_list, true)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.reading, u16(2))
	testing.expect_value(t, c.pending_insert, u16(3))
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.undo, u16(0))

	// Case B: model result arrives AFTER Space
	sp3 := space(&c)
	testing.expect_value(t, c.mode, Mode.Convert)
	testing.expect_value(t, sp3.convert, true)
	testing.expect_value(t, sp3.apply, false)

	es2 := scores(&c, c.gen, true, false)
	testing.expect_value(t, es2.apply, true)
	testing.expect_value(t, c.refined, c.gen)

	// Entering Choose freezes further scores
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	es3 := scores(&c, c.gen, true, false)
	testing.expect_value(t, es3.apply, false)

	ch := choose(&c)
	testing.expect_value(t, ch.close_list, true)
	testing.expect_value(t, c.mode, Mode.Convert)
}

@(test)
test_settle_trim_escape_undo_and_secure :: proc(t: ^testing.T) {
	c := Compose{live = true, gen = MAX_GEN}
	_ = type_kana(&c, 10)
	testing.expect_value(t, c.gen, u32(1)) // wrapped without overflow

	_ = settle(&c, 4)
	testing.expect_value(t, c.settled, u16(4))

	tr := trim(&c, 3)
	testing.expect_value(t, tr.insert, u16(3))
	testing.expect_value(t, c.reading, u16(7))
	testing.expect_value(t, c.settled, u16(1))
	testing.expect_value(t, c.pending_insert, u16(3))
	testing.expect_value(t, c.pending_undo, false)
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.undo, u16(0))

	// First Escape in live Edit shows raw kana and resets settled
	esc1 := escape(&c)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.settled, u16(0))
	testing.expect_value(t, c.escaped, true)
	testing.expect_value(t, esc1.keep, u16(7))

	// Second Escape clears reading
	esc2 := escape(&c)
	testing.expect_value(t, c.mode, Mode.Empty)
	testing.expect_value(t, c.reading, u16(0))
	testing.expect_value(t, esc2.cancel, true)

	// Enter stages commit; undo is offered ONLY after commit_done(.Confirmed).
	_ = type_kana(&c, 4)
	ent := enter(&c)
	testing.expect_value(t, ent.insert, u16(4))
	testing.expect_value(t, c.pending_insert, u16(4))
	testing.expect_value(t, c.pending_undo, true)
	testing.expect_value(t, c.undo, u16(0))

	// Failed insertion keeps pending_insert intact and does not offer undo.
	_ = commit_done(&c, .Failed)
	testing.expect_value(t, c.pending_insert, u16(4))
	testing.expect_value(t, c.pending_undo, true)
	testing.expect_value(t, c.undo, u16(0))
	ub_blocked := undo_begin(&c)
	testing.expect_value(t, ub_blocked.keep, u16(0))
	testing.expect_value(t, ub_blocked.accepted, false)

	// Confirmed retry unlocks one-shot undo.
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.pending_undo, false)
	testing.expect_value(t, c.undo, u16(4))

	ub := undo_begin(&c)
	testing.expect_value(t, ub.keep, u16(4))
	testing.expect_value(t, ub.accepted, true)
	ud := undo_done(&c, true)
	testing.expect_value(t, ud.accepted, true)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.reading, u16(4))
	testing.expect_value(t, c.undo, u16(0))
	testing.expect_value(t, ud.convert, true)
	testing.expect_value(t, ud.request, true)

	// Refused undo_begin/undo_done during active composition leave accepted=false.
	ub_active := undo_begin(&c)
	testing.expect_value(t, ub_active.accepted, false)
	testing.expect_value(t, ub_active.keep, u16(4))
	ud_active := undo_done(&c, true)
	testing.expect_value(t, ud_active.accepted, false)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.reading, u16(4))

	// pending_edit advances generation and invalidates held round 1.
	gen_before := c.gen
	r1 := scores(&c, gen_before, true, true)
	testing.expect_value(t, r1.second, true)
	testing.expect_value(t, c.held, true)
	pe := pending_edit(&c)
	testing.expect_value(t, pe.cancel, true)
	testing.expect_value(t, pe.keep, u16(4))
	testing.expect(t, c.gen != gen_before)
	testing.expect_value(t, c.held, false)
	testing.expect_value(t, c.has_result, false)
	old_r2 := scores(&c, gen_before, false, false)
	testing.expect_value(t, old_r2.accepted, false)
	testing.expect_value(t, old_r2.apply, false)

	// set_live(false) in Edit sets show_raw = true; in Choose keeps list open without show_raw.
	sl_off := set_live(&c, false)
	testing.expect_value(t, sl_off.show_raw, true)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.live, false)
	_ = set_live(&c, true)
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	sl_choose := set_live(&c, false)
	testing.expect_value(t, sl_choose.show_raw, false)
	testing.expect_value(t, sl_choose.close_list, false)
	testing.expect_value(t, c.mode, Mode.Choose)
	_ = escape(&c)
	testing.expect_value(t, c.mode, Mode.Convert)
	_ = set_live(&c, true)

	// Unknown outcome clears pending_insert without offering undo.
	_ = enter(&c)
	testing.expect_value(t, c.pending_insert, u16(4))
	_ = commit_done(&c, .Unknown)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.pending_undo, false)
	testing.expect_value(t, c.undo, u16(0))

	// Secure input with pending_insert > 0 clears pending without requesting an insert.
	_ = type_kana(&c, 4)
	_ = enter(&c)
	_ = commit_done(&c, .Failed)
	sec_pending := set_secure(&c, true)
	testing.expect_value(t, sec_pending.insert, u16(0))
	testing.expect_value(t, sec_pending.pass, true)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.pending_undo, false)
	testing.expect_value(t, c.secure, true)
	_ = set_secure(&c, false)

	// Secure input from normal active composition flushes once and passes keys through.
	_ = type_kana(&c, 4)
	sec := set_secure(&c, true)
	testing.expect_value(t, sec.insert, u16(4))
	testing.expect_value(t, sec.pass, true)
	testing.expect_value(t, c.mode, Mode.Empty)
	testing.expect_value(t, c.secure, true)
	testing.expect_value(t, c.pending_insert, u16(0))

	tk := type_kana(&c, 1)
	testing.expect_value(t, tk.pass, true)
	testing.expect_value(t, tk.request, false)
	testing.expect_value(t, tk.convert, false)
	testing.expect_value(t, c.reading, u16(0))
}

@(test)
test_cancel_undo_and_abort_mark :: proc(t: ^testing.T) {
	// cancel_undo clears confirmed undo and pending_undo, respecting secure mode.
	c := Compose{live = true}
	_ = type_kana(&c, 2)
	_ = enter(&c)
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.undo, u16(2))

	ce := cancel_undo(&c)
	testing.expect_value(t, ce.pass, false)
	testing.expect_value(t, ce.keep, u16(0))
	testing.expect_value(t, c.undo, u16(0))
	testing.expect_value(t, c.undoing, false)

	// abort_mark clears an unbacked active composition, and refuses while pending_insert > 0.
	_ = type_kana(&c, 3)
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	ae := abort_mark(&c)
	testing.expect_value(t, ae.cancel, true)
	testing.expect_value(t, ae.close_list, true)
	testing.expect_value(t, c.mode, Mode.Empty)
	testing.expect_value(t, c.reading, u16(0))

	// With pending_insert > 0, abort_mark must not drop active composition.
	_ = type_kana(&c, 4)
	_ = trim(&c, 2)
	testing.expect_value(t, c.pending_insert, u16(2))
	testing.expect_value(t, c.reading, u16(2))
	ae2 := abort_mark(&c)
	testing.expect_value(t, ae2.cancel, false)
	testing.expect_value(t, ae2.keep, u16(2))
	testing.expect_value(t, c.reading, u16(2))
	testing.expect_value(t, c.pending_insert, u16(2))

	// Under secure mode, both return pass = true without side effects.
	_ = set_secure(&c, true)
	testing.expect_value(t, cancel_undo(&c).pass, true)
	testing.expect_value(t, abort_mark(&c).pass, true)
}

@(test)
test_add_generated_candidates_and_choice_frozen :: proc(t: ^testing.T) {
	c := Compose{live = true}

	// Empty rejects add_generated.
	e0 := add_generated(&c, 1, 2)
	testing.expect_value(t, e0.accepted, false)
	testing.expect_value(t, c.gen_cands, u8(0))

	// Type 3 kana -> Edit; stale gen, count 0, count > MAX_GEN_CANDS rejected.
	_ = type_kana(&c, 3)
	g := c.gen
	testing.expect_value(t, add_generated(&c, g - 1, 2).accepted, false)
	testing.expect_value(t, add_generated(&c, g, 0).accepted, false)
	testing.expect_value(t, add_generated(&c, g, MAX_GEN_CANDS + 1).accepted, false)

	// Valid generated candidates join the list once for this generation.
	eg := add_generated(&c, g, 3)
	testing.expect_value(t, eg.accepted, true)
	testing.expect_value(t, eg.apply, false)
	testing.expect_value(t, c.gen_cands, u8(3))

	// Second add_generated for the same generation is rejected.
	testing.expect_value(t, add_generated(&c, g, 1).accepted, false)
	testing.expect_value(t, c.gen_cands, u8(3))

	// Opening the candidate list keeps gen_cands intact and freezes further additions.
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	testing.expect_value(t, c.gen_cands, u8(3))
	testing.expect_value(t, add_generated(&c, g, 1).accepted, false)

	// Typing more kana resets gen_cands for the new generation.
	_ = type_kana(&c, 2)
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.gen_cands, u8(0))
	g2 := c.gen

	// Entering Choose before any generated candidates joined freezes the list at 0.
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	testing.expect_value(t, add_generated(&c, g2, 2).accepted, false)
	testing.expect_value(t, c.gen_cands, u8(0))

	// Escape closes list; scores finalizes generation; late add_generated is rejected.
	_ = escape(&c)
	_ = scores(&c, g2, true, false)
	testing.expect_value(t, add_generated(&c, g2, 2).accepted, false)

	// Secure mode passes through.
	_ = set_secure(&c, true)
	testing.expect_value(t, add_generated(&c, g2, 1).pass, true)
}

@(test)
test_replace_last :: proc(t: ^testing.T) {
	// Empty rejects cleanly.
	c := Compose{live = true}
	e0 := replace_last(&c)
	testing.expect_value(t, e0.accepted, false)
	testing.expect_value(t, e0.pass, false)
	testing.expect_value(t, c.mode, Mode.Empty)

	// 1-kana Edit accepts without convert or request, advancing gen and cancelling stale work.
	_ = type_kana(&c, 1)
	g1 := c.gen
	e1 := replace_last(&c)
	testing.expect_value(t, e1.accepted, true)
	testing.expect_value(t, e1.cancel, true)
	testing.expect_value(t, e1.convert, false)
	testing.expect_value(t, e1.request, false)
	testing.expect_value(t, e1.keep, u16(1))
	testing.expect_value(t, c.reading, u16(1))
	testing.expect_value(t, c.gen, g1 + 1)

	// >= 2-kana live Edit triggers convert + request and invalidates held round 1, gen_cands, and escaped.
	_ = type_kana(&c, 2)
	_ = add_generated(&c, c.gen, 2)
	testing.expect_value(t, c.gen_cands, u8(2))
	_ = scores(&c, c.gen, true, true) // held = true
	testing.expect_value(t, c.held, true)
	g2 := c.gen
	e2 := replace_last(&c)
	testing.expect_value(t, e2.accepted, true)
	testing.expect_value(t, e2.convert, true)
	testing.expect_value(t, e2.request, true)
	testing.expect_value(t, e2.cancel, true)
	testing.expect_value(t, c.gen, g2 + 1)
	testing.expect_value(t, c.held, false)
	testing.expect_value(t, c.has_result, false)
	testing.expect_value(t, c.refined, u32(0))
	testing.expect_value(t, c.gen_cands, u8(0))

	// Refuses when the last kana is settled.
	_ = settle(&c, c.reading)
	g3 := c.gen
	e3 := replace_last(&c)
	testing.expect_value(t, e3.accepted, false)
	testing.expect_value(t, c.gen, g3)

	// Accepts when settled < reading and wraps MAX_GEN -> 1.
	_ = type_kana(&c, 1)
	c.gen = MAX_GEN
	e4 := replace_last(&c)
	testing.expect_value(t, e4.accepted, true)
	testing.expect_value(t, c.gen, u32(1))

	// Refuses in Choose and Convert.
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	testing.expect_value(t, replace_last(&c).accepted, false)

	// Classic mode: request = true, convert = false.
	cc := Compose{live = false}
	_ = type_kana(&cc, 2)
	ec := replace_last(&cc)
	testing.expect_value(t, ec.accepted, true)
	testing.expect_value(t, ec.convert, false)
	testing.expect_value(t, ec.request, true)
	testing.expect_value(t, ec.cancel, true)
	_ = space(&cc)
	testing.expect_value(t, cc.mode, Mode.Convert)
	testing.expect_value(t, replace_last(&cc).accepted, false)

	// Secure mode returns pass = true.
	_ = set_secure(&c, true)
	es := replace_last(&c)
	testing.expect_value(t, es.pass, true)
	testing.expect_value(t, es.accepted, false)
}

@(test)
test_enter_in_choose_one_step_commit_and_edge_cases :: proc(t: ^testing.T) {
	// 1. Live mode: Space -> Choose, single Enter closes list and stages commit with undo eligibility.
	c := Compose{live = true}
	_ = type_kana(&c, 3)
	g := c.gen
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)

	ent := enter(&c)
	testing.expect_value(t, ent.insert, u16(3))
	testing.expect_value(t, ent.close_list, true)
	testing.expect_value(t, ent.cancel, true)
	testing.expect_value(t, ent.pass, false)
	testing.expect_value(t, c.mode, Mode.Empty)
	testing.expect_value(t, c.reading, u16(0))
	testing.expect_value(t, c.pending_insert, u16(3))
	testing.expect_value(t, c.pending_undo, true)
	testing.expect_value(t, c.refined, g)

	// Late scores / add_generated right after Return from Choose are ignored.
	late_s := scores(&c, g, true, false)
	testing.expect_value(t, late_s.accepted, false)
	testing.expect_value(t, late_s.apply, false)
	late_g := add_generated(&c, g, 2)
	testing.expect_value(t, late_g.accepted, false)

	// Confirmed -> one-shot undo restores composition.
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.undo, u16(3))
	ub := undo_begin(&c)
	testing.expect_value(t, ub.accepted, true)
	ud := undo_done(&c, true)
	testing.expect_value(t, ud.accepted, true)
	testing.expect_value(t, c.mode, Mode.Edit)
	testing.expect_value(t, c.reading, u16(3))

	// 2. Client refuses commit from Choose (.Failed), then focus change (finish) clears undo eligibility
	//    while preserving pending_insert, then retry confirms.
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	_ = enter(&c)
	_ = commit_done(&c, .Failed)
	testing.expect_value(t, c.pending_insert, u16(3))
	testing.expect_value(t, c.pending_undo, true)
	testing.expect_value(t, c.undo, u16(0))
	_ = finish(&c)
	testing.expect_value(t, c.pending_insert, u16(3))
	testing.expect_value(t, c.pending_undo, false)
	_ = commit_done(&c, .Confirmed)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.undo, u16(0))

	// 3. Unknown commit result from Choose clears pending_insert without offering undo.
	_ = type_kana(&c, 2)
	_ = space(&c)
	_ = enter(&c)
	_ = commit_done(&c, .Unknown)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.pending_undo, false)
	testing.expect_value(t, c.undo, u16(0))

	// 4. Enter in Choose while an earlier pending_insert > 0 exists refuses and keeps Choose intact.
	_ = type_kana(&c, 4)
	_ = trim(&c, 2)
	testing.expect_value(t, c.pending_insert, u16(2))
	_ = space(&c)
	testing.expect_value(t, c.mode, Mode.Choose)
	blocked := enter(&c)
	testing.expect_value(t, blocked.insert, u16(0))
	testing.expect_value(t, blocked.close_list, false)
	testing.expect_value(t, blocked.keep, u16(2))
	testing.expect_value(t, c.mode, Mode.Choose)
	testing.expect_value(t, c.pending_insert, u16(2))
	_ = set_secure(&c, true)
	testing.expect_value(t, c.secure, true)
	testing.expect_value(t, c.pending_insert, u16(0))
	testing.expect_value(t, c.mode, Mode.Empty)
	_ = set_secure(&c, false)

	// 5. Classic mode: Space -> Convert -> Space -> Choose -> single Enter commits.
	cc := Compose{live = false}
	_ = type_kana(&cc, 2)
	_ = space(&cc)
	_ = space(&cc)
	testing.expect_value(t, cc.mode, Mode.Choose)
	cent := enter(&cc)
	testing.expect_value(t, cent.insert, u16(2))
	testing.expect_value(t, cent.close_list, true)
	testing.expect_value(t, cc.mode, Mode.Empty)
	testing.expect_value(t, cc.pending_undo, true)
}

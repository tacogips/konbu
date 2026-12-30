#+test
package engine

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import "core:time"
import "konbu:dictfile"
import "konbu:model"

// Regression test for S03 review low finding:
// `convert_with_prefix` must keep active constraints (e.g. settled segments) when building
// candidate segments so a settled fixed segment with rid=3 (Noun) is never merged with a
// following unsettled node with lid=5 (Particle) where `is_segment_boundary(3, 5) == false`.
@(test)
test_convert_with_prefix_keeps_settled_constraints :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 900},
		{key = "を", value = "を", lid = 5, rid = 5, cost = 400},
		{key = "もつ", value = "持つ", lid = 3, rid = 3, cost = 700},
		{key = "もつ", value = "保つ", lid = 3, rid = 3, cost = 1200},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	// Confirm the mock dictionary has NO segmenter boundary between Noun(3) and Particle(5).
	testing.expect(t, !dictfile.is_segment_boundary(md.view, 3, 5))

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// Fix settled segment [0, 2) = "箸" (lid=3, rid=3).
	settled := [1]Constraint{
		{start = 0, end = 2, value = "箸", lid = 3, rid = 3},
	}

	// Case A: convert with max_cands=1 ("箸を持つ"), then convert_with_prefix with constraints OMITTED
	// (replaying the cached active constraint boundaries from `convert`).
	{
		res, cerr := convert(&e, "はしをもつ", settled[:], 0, 1, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		testing.expect_value(t, len(res.candidates), 1)
		testing.expect_value(t, res.candidates[0].surface, "箸を持つ")
		testing.expect(t, len(res.candidates[0].segs) >= 2)
		testing.expect_value(t, res.candidates[0].segs[0].start, u16(0))
		testing.expect_value(t, res.candidates[0].segs[0].end, u16(2))
		testing.expect_value(t, res.candidates[0].segs[0].surface, "箸")

		extra_res, xerr := convert_with_prefix(&e, "箸を保", 4, SECOND_ROUND_MAX_POPS)
		testing.expect_value(t, xerr, Error.None)
		defer free_prefix_result(&extra_res)
		extra := extra_res.candidates
		testing.expect_value(t, extra_res.path_ok_failures, u32(0))
		testing.expect_value(t, len(extra), 1)
		testing.expect_value(t, extra[0].surface, "箸を保つ")
		testing.expect(t, len(extra[0].segs) >= 2)
		// Settled segment [0, 2) MUST stay separate from Particle(5) "を"!
		testing.expect_value(t, extra[0].segs[0].start, u16(0))
		testing.expect_value(t, extra[0].segs[0].end, u16(2))
		testing.expect_value(t, extra[0].segs[0].surface, "箸")
		testing.expect_value(t, extra[0].segs[1].start, u16(2))
	}

	// Case B: convert_with_prefix with explicit `constraints` argument.
	{
		reset(&e)
		res, cerr := convert(&e, "はしをもつ", settled[:], 0, 1, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)

		extra_res, xerr := convert_with_prefix(&e, "箸を保", 4, SECOND_ROUND_MAX_POPS, settled[:])
		testing.expect_value(t, xerr, Error.None)
		defer free_prefix_result(&extra_res)
		extra := extra_res.candidates
		testing.expect_value(t, extra_res.path_ok_failures, u32(0))
		testing.expect_value(t, len(extra), 1)
		testing.expect_value(t, extra[0].surface, "箸を保つ")
		testing.expect(t, len(extra[0].segs) >= 2)
		testing.expect_value(t, extra[0].segs[0].start, u16(0))
		testing.expect_value(t, extra[0].segs[0].end, u16(2))
		testing.expect_value(t, extra[0].segs[0].surface, "箸")
	}
}

@(test)
test_quantize_scores_and_round2_prefix :: proc(t: ^testing.T) {
	// Valid negative log-probs quantize cleanly.
	good := [2]model.Score{
		{log_prob = -1.5, diverge_at = -1},
		{log_prob = 0.0, diverge_at = -1},
	}
	lp: [2]i32
	n, ok := quantize_scores(good[:], lp[:])
	testing.expect(t, ok)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, lp[0], i32(-750))
	testing.expect_value(t, lp[1], i32(0))

	// NaN, +Inf, -Inf, or positive value invalidates the whole response (design 6).
	bad_cases := [4]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1), 0.01}
	for bv in bad_cases {
		bad := [2]model.Score{
			{log_prob = -1.0, diverge_at = -1},
			{log_prob = bv, diverge_at = -1},
		}
		_, bok := quantize_scores(bad[:], lp[:])
		testing.expect(t, !bok)
	}

	// build_round2_prefix behavior.
	buf: [64]u8
	// Agreed (diverge_at == -1) -> no round 2.
	_, w0 := build_round2_prefix("橋を持つ", model.Score{diverge_at = -1}, buf[:])
	testing.expect(t, !w0)

	// Valid divergence at byte 0 wanting "箸" (3 UTF-8 bytes).
	sc1 := model.Score{diverge_at = 0, wanted_len = 3}
	copy(sc1.wanted[:3], transmute([]u8)string("箸"))
	p1, w1 := build_round2_prefix("橋を持つ", sc1, buf[:])
	testing.expect(t, w1)
	testing.expect_value(t, p1, "箸")

	// Divergence at byte 6 ("箸を") wanting "保".
	sc2 := model.Score{diverge_at = 6, wanted_len = 3}
	copy(sc2.wanted[:3], transmute([]u8)string("保"))
	p2, w2 := build_round2_prefix("箸を持つ", sc2, buf[:])
	testing.expect(t, w2)
	testing.expect_value(t, p2, "箸を保")

	// UTF-8 continuation byte rejected.
	sc3 := model.Score{diverge_at = 0, wanted_len = 1}
	sc3.wanted[0] = 0x80
	_, w3 := build_round2_prefix("橋", sc3, buf[:])
	testing.expect(t, !w3)
}

@(private = "file")
Scripted_Model_State :: struct {
	prefer_prefix:   string,
	diverge_at:      i32,
	wanted:          string,
	fail_round2:     bool,
	sleep_round1_ms: int,
	sleep_round2_ms: int,
	calls:           int,
}

@(private = "file")
scripted_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name = "scripted-test",
		info = proc(h: model.Handle) -> model.Info {
			_ = h
			return model.Info{name = "scripted-test", max_tokens = 256, backend = "test", rank_deadline_ms = 60}
		},
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = cancel
			st := (^Scripted_Model_State)(h)
			st.calls += 1
			if st.calls == 1 && st.sleep_round1_ms > 0 {
				time.sleep(time.Duration(st.sleep_round1_ms) * time.Millisecond)
			}
			if st.calls == 2 && st.sleep_round2_ms > 0 {
				time.sleep(time.Duration(st.sleep_round2_ms) * time.Millisecond)
			}
			if st.calls == 2 && st.fail_round2 {
				return .Failed
			}
			for cand, i in r.candidates {
				if st.prefer_prefix != "" && strings.has_prefix(cand, st.prefer_prefix) {
					out[i] = model.Score{log_prob = -0.2, diverge_at = -1}
				} else {
					sc := model.Score{log_prob = -6.0, diverge_at = st.diverge_at}
					if st.diverge_at >= 0 && len(st.wanted) > 0 {
						n := min(len(st.wanted), len(sc.wanted))
						copy(sc.wanted[:n], transmute([]u8)st.wanted[:n])
						sc.wanted_len = u8(n)
					}
					out[i] = sc
				}
			}
			return .Done
		},
	}
}

@(test)
test_rank_two_round_success_fallback_and_deadline :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 500},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1500},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	adp := scripted_adapter()

	// 1. Round 1 only generates 1 candidate ("橋"); model diverges wanting "箸";
	//    round 2 finds "箸" via convert_with_prefix and wins.
	{
		reset(&e)
		res, cerr := convert(&e, "はし", nil, 0, 1, false)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect_value(t, res.candidates[0].surface, "橋")

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸"}
		tr, rerr := rank_two_round(&e, adp, model.Handle(&st), "豆をつかむ", "", "はし", res.candidates)
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect(t, tr.used_model)
		testing.expect(t, tr.round2_wanted)
		testing.expect(t, tr.round2_ran)
		testing.expect(t, tr.round2_changed)
		testing.expect(t, tr.has_chosen)
		testing.expect_value(t, tr.chosen.surface, "箸")
		testing.expect_value(t, st.calls, 2)
	}

	// 2. Round 2 fails -> round 1 winner ("橋") is still returned cleanly.
	{
		reset(&e)
		res, cerr := convert(&e, "はし", nil, 0, 1, false)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸", fail_round2 = true}
		tr, rerr := rank_two_round(&e, adp, model.Handle(&st), "豆をつかむ", "", "はし", res.candidates)
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect(t, tr.used_model)
		testing.expect(t, tr.round2_wanted)
		testing.expect(t, tr.round2_ran)
		testing.expect(t, !tr.round2_changed)
		testing.expect_value(t, tr.round2_status, model.Status.Failed)
		testing.expect_value(t, tr.chosen.surface, "橋")
	}

	// 3. Remaining deadline < 25 ms after round 1 -> round 2 dropped for time, round 1 kept.
	//    Avoid sleeping inside round 1 so heavy machine load cannot oversleep past the whole deadline
	//    while still exercising the exact `< ROUND2_MIN_REMAINING_MS` (24 ms < 25 ms) boundary.
	{
		reset(&e)
		res, cerr := convert(&e, "はし", nil, 0, 1, false)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸"}
		tr, rerr := rank_two_round(&e, adp, model.Handle(&st), "豆をつかむ", "", "はし", res.candidates, nil, default_rank_params(), u16(ROUND2_MIN_REMAINING_MS - 1))
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect(t, tr.used_model)
		testing.expect(t, tr.round2_wanted)
		testing.expect(t, tr.round2_dropped_time)
		testing.expect(t, !tr.round2_ran)
		testing.expect_value(t, tr.chosen.surface, "橋")
		testing.expect_value(t, st.calls, 1)
	}
}

@(test)
test_session_score_sync_live_and_classic_match :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 500},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1500},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	adp := scripted_adapter()

	// Live mode: type は, し, await model.
	live_surf: string
	{
		e, err := init(md.view)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		defer destroy(&e)
		sess, serr := session_init(&e, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		st_m := Scripted_Model_State{prefer_prefix = "箸", diverge_at = -1}
		for r in "はし" {
			step, kerr := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, kerr, Error.None)
			if step.effect.request {
				mstep, _, merr := session_score_sync(&sess, adp, model.Handle(&st_m), "豆をつかむ", "")
				testing.expect_value(t, merr, Error.None)
				live_surf = strings.clone(mstep.marked)
			}
		}
	}
	defer delete(live_surf)

	// Classic mode: type は, し, await model, then press Space.
	classic_surf: string
	{
		e, err := init(md.view)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		defer destroy(&e)
		sess, serr := session_init(&e, live = false, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		st_m := Scripted_Model_State{prefer_prefix = "箸", diverge_at = -1}
		for r in "はし" {
			step, kerr := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, kerr, Error.None)
			if step.effect.request {
				mstep, _, merr := session_score_sync(&sess, adp, model.Handle(&st_m), "豆をつかむ", "")
				testing.expect_value(t, merr, Error.None)
				// Classic mode keeps kana on screen while in Edit.
				testing.expect_value(t, mstep.marked, "はし")
			}
		}
		sp, sperr := session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		classic_surf = strings.clone(sp.marked)
	}
	defer delete(classic_surf)

	testing.expect_value(t, live_surf, "箸")
	testing.expect_value(t, classic_surf, live_surf)
}

@(test)
test_lm3_late_round1_and_late_round2_enforce_shared_deadline :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 500},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1500},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	adp := scripted_adapter()

	// 1. rank_two_round: adapter returns .Done after round 1 exceeds its deadline -> must reject as .Deadline.
	{
		e, err := init(md.view)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		defer destroy(&e)
		res, cerr := convert(&e, "はし", nil, 0, 2, false)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = -1, sleep_round1_ms = 40}
		tr, rerr := rank_two_round(&e, adp, model.Handle(&st), "豆をつかむ", "", "はし", res.candidates, nil, default_rank_params(), 15)
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect_value(t, tr.status, model.Status.Deadline)
		testing.expect_value(t, tr.request_count, u8(1))
		testing.expect_value(t, tr.requests[0].status, model.Status.Deadline)
		testing.expect(t, !tr.used_model)
		testing.expect(t, !tr.has_chosen)
	}

	// 2. rank_two_round: round 1 succeeds with >= 25 ms remaining, round 2 finishes past the shared
	//    deadline and wrongly returns .Done -> round 2 must be classified .Deadline and round 1 kept.
	{
		e, err := init(md.view)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		defer destroy(&e)
		res, cerr := convert(&e, "はし", nil, 0, 1, false)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect_value(t, res.candidates[0].surface, "橋")

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸", sleep_round2_ms = 75}
		tr, rerr := rank_two_round(&e, adp, model.Handle(&st), "豆をつかむ", "", "はし", res.candidates, nil, default_rank_params(), 50)
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect(t, tr.used_model)
		testing.expect(t, tr.round2_ran)
		testing.expect_value(t, tr.round2_status, model.Status.Deadline)
		testing.expect_value(t, tr.request_count, u8(2))
		testing.expect_value(t, tr.requests[0].status, model.Status.Done)
		testing.expect_value(t, tr.requests[1].status, model.Status.Deadline)
		testing.expect(t, !tr.round2_changed)
		testing.expect(t, tr.has_chosen)
		testing.expect_value(t, tr.chosen.surface, "橋")
	}

	// 3. session_score_sync: late round 2 leaves held round 1 ("橋") in place on screen.
	{
		e, err := init(md.view)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		defer destroy(&e)
		sess, serr := session_init(&e, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for r in "はし" {
			_, kerr := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, kerr, Error.None)
		}
		// Re-run convert with max_cands=1 so the A* heap still holds "箸" for round 2!
		reset(&e)
		res1, cerr1 := convert(&e, "はし", nil, 0, 1, false)
		testing.expect_value(t, cerr1, Error.None)
		for &c in sess.last_cands {
			free_candidate_output(&c, sess.allocator)
		}
		delete(sess.last_cands, sess.allocator)
		sess.last_cands = res1.candidates
		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸", sleep_round2_ms = 75}
		step, info, merr := session_score_sync(&sess, adp, model.Handle(&st), "豆をつかむ", "", default_rank_params(), 50)
		testing.expect_value(t, merr, Error.None)
		testing.expect(t, info.round2_ran)
		testing.expect_value(t, info.round2_status, model.Status.Deadline)
		testing.expect_value(t, info.request_count, u8(2))
		testing.expect_value(t, info.requests[0].status, model.Status.Done)
		testing.expect_value(t, info.requests[1].status, model.Status.Deadline)
		testing.expect(t, !info.round2_changed)
		testing.expect_value(t, step.marked, "橋")
		testing.expect(t, !sess.comp.held)
	}
}

// LE5 regression: verify_top1_certificate checks path tiling, exact lattice.path_cost == forward bound,
// candidate cost agreement, exact surface reconstruction from path, and distinguishes reading fallback
// on both full and incremental conversions.
@(test)
test_le5_top1_certificate_detects_swap_forged_cost_surface_mismatch_and_fallback :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "は", value = "葉", lid = 3, rid = 3, cost = 500},
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 500},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1100},
		{key = "し", value = "市", lid = 3, rid = 3, cost = 700},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// Run both full conversion and incremental append ("は" -> "はし").
	for inc in ([2]bool{false, true}) {
		reset(&e)
		if inc {
			r0, err0 := convert(&e, "は", nil, 0, MAX_CANDIDATES, true)
			testing.expect_value(t, err0, Error.None)
			testing.expect(t, r0.optimal_certified)
			testing.expect_value(t, verify_top1_certificate(&e, r0), Top1_Cert_Status.Certified)
			free_convert_result(&r0)
		}

		res, cerr := convert(&e, "はし", nil, 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect_value(t, res.used_incremental, inc)
		testing.expect(t, res.feasible_ok)
		testing.expect(t, res.optimal_certified)
		testing.expect_value(t, verify_top1_certificate(&e, res), Top1_Cert_Status.Certified)
		if !testing.expect(t, len(res.candidates) >= 2) {
			return
		}
		testing.expect(t, res.candidates[0].cost < res.candidates[1].cost)

		// 1. Swapped order (candidates[0] <-> candidates[1]) must fail with .Not_Optimal.
		{
			swapped := res
			cands := [2]Candidate_Output{res.candidates[1], res.candidates[0]}
			swapped.candidates = cands[:]
			testing.expect_value(t, verify_top1_certificate(&e, swapped), Top1_Cert_Status.Not_Optimal)
		}

		// 2. Swapped order WITH forged cost equal to certified lower bound must still fail (.Cost_Mismatch).
		{
			swapped := res
			cands := [2]Candidate_Output{res.candidates[1], res.candidates[0]}
			cands[0].cost = res.candidates[0].cost
			swapped.candidates = cands[:]
			testing.expect_value(t, verify_top1_certificate(&e, swapped), Top1_Cert_Status.Cost_Mismatch)
		}

		// 3. Forged cost on the true optimal candidate must fail with .Cost_Mismatch.
		{
			forged := res
			cands := [1]Candidate_Output{res.candidates[0]}
			cands[0].cost -= 10
			forged.candidates = cands[:]
			testing.expect_value(t, verify_top1_certificate(&e, forged), Top1_Cert_Status.Cost_Mismatch)
		}

		// 4. Surface of another path attached to candidate 0's path must fail with .Surface_Mismatch.
		{
			mismatch := res
			cands := [1]Candidate_Output{res.candidates[0]}
			cands[0].surface = res.candidates[1].surface
			mismatch.candidates = cands[:]
			testing.expect_value(t, verify_top1_certificate(&e, mismatch), Top1_Cert_Status.Surface_Mismatch)
		}

		// 5. Invalid/empty path must fail with .Invalid_Path.
		{
			bad_path := res
			cands := [1]Candidate_Output{res.candidates[0]}
			cands[0].path_len = 0
			bad_path.candidates = cands[:]
			testing.expect_value(t, verify_top1_certificate(&e, bad_path), Top1_Cert_Status.Invalid_Path)
		}

		// 6. Explicit reading fallback must be distinguished from a certified optimum (.Reading_Fallback).
		{
			fb := res
			fb.reading_fallback = true
			testing.expect_value(t, verify_top1_certificate(&e, fb), Top1_Cert_Status.Reading_Fallback)
		}
	}

	// Unloaded dictionary produces reading fallback, not a certified optimum.
	{
		eu, uerr := init(dictfile.View{})
		testing.expect_value(t, uerr, runtime.Allocator_Error.None)
		defer destroy(&eu)
		fb_res, ferr := convert(&eu, "はし", nil, 0, MAX_CANDIDATES, true)
		testing.expect_value(t, ferr, Error.None)
		defer free_convert_result(&fb_res)
		testing.expect(t, fb_res.reading_fallback)
		testing.expect(t, !fb_res.optimal_certified)
		testing.expect_value(t, verify_top1_certificate(&eu, fb_res), Top1_Cert_Status.Reading_Fallback)
	}
}

// LE6 & LE11 regression in engine:
// - Invalid first and subsequent round-2 continuation paths each count exactly 1 path_ok failure
//   and preserve the round-1 winner in both `rank_two_round` and `session_score_sync`.
// - Every dispatched `adapter.score` call is recorded with exact round, duration, and status,
//   separating dispatched round-2 `.Deadline` / `.Failed` from pre-dispatch `round2_dropped_time`.
@(test)
test_le6_and_le11_round2_diagnostics_and_per_request_records :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 500},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 900},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1300},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// 1. LE6: Invalid first continuation path ("箸" corrupted) in `rank_two_round`:
	//    round 1 ("橋") MUST be kept, round2_path_ok_failures == 1, request_count == 1.
	{
		reset(&e)
		res, cerr := convert(&e, "はし", nil, 0, 1, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect_value(t, res.candidates[0].surface, "橋")

		for nid := e.end_offsets[2]; nid < e.end_offsets[3]; nid += 1 {
			if e.nodes[nid].start == 0 && e.nodes[nid].wcost == 900 {
				e.nodes[nid].end = 99
				break
			}
		}

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸"}
		tr, rerr := rank_two_round(&e, scripted_adapter(), model.Handle(&st), "", "", "はし", res.candidates)
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect_value(t, tr.round2_path_ok_failures, u32(1))
		testing.expect(t, tr.used_model)
		testing.expect(t, !tr.round2_ran)
		testing.expect_value(t, tr.request_count, u8(1))
		testing.expect_value(t, tr.requests[0].round, u8(1))
		testing.expect_value(t, tr.requests[0].status, model.Status.Done)
		testing.expect_value(t, tr.chosen.surface, "橋")
	}

	// 2. LE6: Invalid SUBSEQUENT continuation path where 2 continuation surfaces share prefix "箸":
	//    "箸を持つ" is valid (collected 1st), "箸を保つ" has corrupted node (fails path_ok 2nd).
	//    Both `rank_two_round` and `session_score_sync` must keep round-1 winner and count exactly 1 failure.
	{
		sub_entries := [?]Mock_Entry{
			{key = "はし", value = "橋", lid = 3, rid = 3, cost = 500},
			{key = "はし", value = "箸", lid = 3, rid = 3, cost = 900},
			{key = "を", value = "を", lid = 5, rid = 5, cost = 400},
			{key = "もつ", value = "持つ", lid = 3, rid = 3, cost = 600},
			{key = "もつ", value = "保つ", lid = 3, rid = 3, cost = 1100},
		}
		md2 := build_mock_dict(7, sub_entries[:])
		defer mock_dict_destroy(&md2)

		e2, err2 := init(md2.view)
		testing.expect_value(t, err2, runtime.Allocator_Error.None)
		defer destroy(&e2)

		// rank_two_round with max_cands=1 ("橋を持つ"), prefix "箸":
		// "箸を持つ" succeeds, then "箸を保つ" (node "保つ" wcost=1100 corrupted) fails path_ok!
		res2, cerr2 := convert(&e2, "はしをもつ", nil, 0, 1, true)
		testing.expect_value(t, cerr2, Error.None)
		defer free_convert_result(&res2)
		testing.expect_value(t, res2.candidates[0].surface, "橋を持つ")

		corrupted := false
		for nid := e2.end_offsets[5]; nid < e2.end_offsets[6]; nid += 1 {
			if e2.nodes[nid].start == 3 && e2.nodes[nid].wcost == 1100 {
				e2.nodes[nid].end = 99
				corrupted = true
				break
			}
		}
		testing.expect(t, corrupted)

		st := Scripted_Model_State{prefer_prefix = "箸", diverge_at = 0, wanted = "箸"}
		tr, rerr := rank_two_round(&e2, scripted_adapter(), model.Handle(&st), "", "", "はしをもつ", res2.candidates)
		testing.expect_value(t, rerr, Error.None)
		defer free_two_round_result(&tr)

		testing.expect_value(t, tr.round2_path_ok_failures, u32(1))
		testing.expect(t, tr.used_model)
		testing.expect(t, !tr.round2_ran)
		testing.expect_value(t, tr.chosen.surface, "橋を持つ")
		testing.expect_value(t, tr.request_count, u8(1))

		// Same invalid subsequent continuation path through `session_score_sync`:
		// round-1 winner kept on screen, both `info.round2_path_ok_failures` and `mstep.path_ok_failures` == 1.
		{
			reset(&e2)
			sess, serr := session_init(&e2, live = true, model_off = false)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)

			for r in "はしをもつ" {
				_, kerr := session_key(&sess, Key{kind = .Char, r = r})
				testing.expect_value(t, kerr, Error.None)
			}
			for nid := e2.end_offsets[5]; nid < e2.end_offsets[6]; nid += 1 {
				if e2.nodes[nid].start == 3 && e2.nodes[nid].wcost == 1100 {
					e2.nodes[nid].end = 99
					break
				}
			}
			// Limit session's last_cands to top-1 ("橋を持つ") so "箸を持つ" and "箸を保つ" are unseen in round 2.
			// Instead, use a fresh session where "箸" is outside round 1? Here `session_key` ran with MAX_CANDIDATES=16,
			// so all 4 candidates are already seen; test `session_score_sync` by seeding a fresh 1-cand convert on `e2`.
			reset(&e2)
			r_one, _ := convert(&e2, "はしをもつ", nil, 0, 1, false)
			defer free_convert_result(&r_one)
			for nid := e2.end_offsets[5]; nid < e2.end_offsets[6]; nid += 1 {
				if e2.nodes[nid].start == 3 && e2.nodes[nid].wcost == 1100 {
					e2.nodes[nid].end = 99
					break
				}
			}
			st2 := Scripted_Model_State{prefer_prefix = "", diverge_at = 0, wanted = "箸"}
			mstep, info, merr := session_score_sync(&sess, scripted_adapter(), model.Handle(&st2), "", "")
			testing.expect_value(t, merr, Error.None)
			testing.expect_value(t, info.round2_path_ok_failures, u32(1))
			testing.expect_value(t, mstep.path_ok_failures, u32(1))
			testing.expect(t, info.used_model)
			testing.expect(t, !info.round2_ran)
			testing.expect_value(t, mstep.marked, "橋を持つ")
		}
	}

	// 3. LE11: Per-request records across 2-round .Done, round-2 .Deadline, round-2 .Failed,
	//    round-2 NaN quantization failure, and pre-dispatch budget exhaustion.
	{
		Mode :: enum { Two_Done, R2_Deadline, R2_Failed, R2_NaN, R1_Deadline, R1_NaN }
		Req_State :: struct {
			mode:  Mode,
			calls: int,
		}
		req_adp := model.Adapter{
			name = "req-test",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = cancel
				s := (^Req_State)(h)
				s.calls += 1
				if s.calls == 1 {
					if s.mode == .R1_Deadline do return .Deadline
					if s.mode == .R1_NaN {
						for i in 0 ..< len(r.candidates) do out[i] = model.Score{log_prob = math.nan_f32(), diverge_at = -1}
						return .Done
					}
					for i in 0 ..< len(r.candidates) {
						sc := model.Score{log_prob = -3.0, diverge_at = 0}
						w := "箸"
						copy(sc.wanted[:len(w)], transmute([]u8)w)
						sc.wanted_len = u8(len(w))
						out[i] = sc
					}
					return .Done
				}
				switch s.mode {
				case .Two_Done:
					for i in 0 ..< len(r.candidates) do out[i] = model.Score{log_prob = -0.2, diverge_at = -1}
					return .Done
				case .R2_Deadline:
					return .Deadline
				case .R2_Failed:
					return .Failed
				case .R2_NaN:
					for i in 0 ..< len(r.candidates) do out[i] = model.Score{log_prob = math.nan_f32(), diverge_at = -1}
					return .Done
				case .R1_Deadline, .R1_NaN:
					return .Failed
				}
				return .Failed
			},
		}

		// Two_Done: 2 records, both .Done, round 1 and round 2.
		{
			reset(&e)
			res, _ := convert(&e, "はし", nil, 0, 1, false)
			defer free_convert_result(&res)
			rs := Req_State{mode = .Two_Done}
			tr, _ := rank_two_round(&e, req_adp, model.Handle(&rs), "", "", "はし", res.candidates)
			defer free_two_round_result(&tr)
			testing.expect_value(t, tr.request_count, u8(2))
			testing.expect_value(t, tr.requests[0].round, u8(1))
			testing.expect_value(t, tr.requests[0].status, model.Status.Done)
			testing.expect_value(t, tr.requests[1].round, u8(2))
			testing.expect_value(t, tr.requests[1].status, model.Status.Done)
			testing.expect(t, tr.requests[0].duration_ns >= 0)
			testing.expect(t, tr.requests[1].duration_ns >= 0)
			testing.expect_value(t, tr.chosen.surface, "箸")
		}

		// R2_Deadline: 2 records, round 2 has .Deadline, round2_dropped_time == false, round 1 kept.
		{
			reset(&e)
			res, _ := convert(&e, "はし", nil, 0, 1, false)
			defer free_convert_result(&res)
			rs := Req_State{mode = .R2_Deadline}
			tr, _ := rank_two_round(&e, req_adp, model.Handle(&rs), "", "", "はし", res.candidates)
			defer free_two_round_result(&tr)
			testing.expect_value(t, tr.request_count, u8(2))
			testing.expect_value(t, tr.requests[0].status, model.Status.Done)
			testing.expect_value(t, tr.requests[1].round, u8(2))
			testing.expect_value(t, tr.requests[1].status, model.Status.Deadline)
			testing.expect_value(t, tr.round2_status, model.Status.Deadline)
			testing.expect(t, !tr.round2_dropped_time)
			testing.expect_value(t, tr.chosen.surface, "橋")
		}

		// R2_Failed and R2_NaN: 2 records, round 2 status == .Failed, round 1 kept.
		for m in ([2]Mode{.R2_Failed, .R2_NaN}) {
			reset(&e)
			res, _ := convert(&e, "はし", nil, 0, 1, false)
			defer free_convert_result(&res)
			rs := Req_State{mode = m}
			tr, _ := rank_two_round(&e, req_adp, model.Handle(&rs), "", "", "はし", res.candidates)
			defer free_two_round_result(&tr)
			testing.expect_value(t, tr.request_count, u8(2))
			testing.expect_value(t, tr.requests[1].round, u8(2))
			testing.expect_value(t, tr.requests[1].status, model.Status.Failed)
			testing.expect_value(t, tr.round2_status, model.Status.Failed)
			testing.expect_value(t, tr.chosen.surface, "橋")
		}

		// R1_Deadline and R1_NaN: 1 record with exact status.
		{
			reset(&e)
			res, _ := convert(&e, "はし", nil, 0, 1, false)
			defer free_convert_result(&res)
			rs := Req_State{mode = .R1_Deadline}
			tr, _ := rank_two_round(&e, req_adp, model.Handle(&rs), "", "", "はし", res.candidates)
			defer free_two_round_result(&tr)
			testing.expect_value(t, tr.request_count, u8(1))
			testing.expect_value(t, tr.requests[0].round, u8(1))
			testing.expect_value(t, tr.requests[0].status, model.Status.Deadline)
		}
		{
			reset(&e)
			res, _ := convert(&e, "はし", nil, 0, 1, false)
			defer free_convert_result(&res)
			rs := Req_State{mode = .R1_NaN}
			tr, _ := rank_two_round(&e, req_adp, model.Handle(&rs), "", "", "はし", res.candidates)
			defer free_two_round_result(&tr)
			testing.expect_value(t, tr.request_count, u8(1))
			testing.expect_value(t, tr.requests[0].round, u8(1))
			testing.expect_value(t, tr.requests[0].status, model.Status.Failed)
		}
	}
}

@(test)
test_s08b_early_exit_status_and_rank_param_bounds :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 900},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&e)

	res, cerr := convert(&e, "はし", nil, 0, 8, false)
	testing.expect_value(t, cerr, Error.None)
	defer free_convert_result(&res)

	// S08b L2: Early exits where no scoring ran must report status == .Invalid (never .Done).
	{
		tr_nil, err1 := rank_two_round(&e, model.Adapter{}, nil, "", "", "はし", res.candidates)
		testing.expect_value(t, err1, Error.None)
		defer free_two_round_result(&tr_nil)
		testing.expect_value(t, tr_nil.status, model.Status.Invalid)
		testing.expect(t, !tr_nil.used_model)
		testing.expect_value(t, tr_nil.request_count, u8(0))

		tr_empty, err2 := rank_two_round(&e, model.fake_adapter(), model.Handle(rawptr(&e)), "", "", "はし", nil)
		testing.expect_value(t, err2, Error.None)
		defer free_two_round_result(&tr_empty)
		testing.expect_value(t, tr_empty.status, model.Status.Invalid)
		testing.expect(t, !tr_empty.used_model)

		tr_nord, err3 := rank_two_round(&e, model.fake_adapter(), model.Handle(rawptr(&e)), "", "", "", res.candidates)
		testing.expect_value(t, err3, Error.None)
		defer free_two_round_result(&tr_nord)
		testing.expect_value(t, tr_nord.status, model.Status.Invalid)
		testing.expect(t, !tr_nord.used_model)

		sess, serr := session_init(&e, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, info_empty, err4 := session_score_sync(&sess, model.Adapter{}, nil, "", "")
		testing.expect_value(t, err4, Error.None)
		testing.expect_value(t, info_empty.status, model.Status.Invalid)
		testing.expect(t, !info_empty.used_model)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'h'})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'a'})
		_, _ = session_key(&sess, Key{kind = .Char, r = 's'})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'i'})
		_, info_nil, err5 := session_score_sync(&sess, model.Adapter{}, nil, "", "")
		testing.expect_value(t, err5, Error.None)
		testing.expect_value(t, info_nil.status, model.Status.Invalid)
		testing.expect(t, !info_nil.used_model)
	}

	// S08b L1: validate_rank_params and clamping inside rerank_candidates / rerank_extra_candidates.
	{
		testing.expect(t, validate_rank_params(default_rank_params()))
		testing.expect(t, validate_rank_params(Rank_Params{lm_weight = MAX_RANK_WEIGHT, dict_weight = -MAX_RANK_WEIGHT, name_margin = MAX_RANK_MARGIN}))
		testing.expect(t, !validate_rank_params(Rank_Params{lm_weight = MAX_RANK_WEIGHT + 1, dict_weight = 7, name_margin = 0}))
		testing.expect(t, !validate_rank_params(Rank_Params{lm_weight = 10, dict_weight = -MAX_RANK_WEIGHT - 1, name_margin = 0}))
		testing.expect(t, !validate_rank_params(Rank_Params{lm_weight = 10, dict_weight = 7, name_margin = MAX_RANK_MARGIN + 1}))

		lp := [2]i32{-500, -100}
		ch_clamped := rerank_candidates(res.candidates[:2], lp[:], "はし", nil, MAX_RANK_WEIGHT * 10, MAX_RANK_WEIGHT * 10, MAX_RANK_MARGIN * 10)
		ch_max := rerank_candidates(res.candidates[:2], lp[:], "はし", nil, MAX_RANK_WEIGHT, MAX_RANK_WEIGHT, MAX_RANK_MARGIN)
		testing.expect_value(t, ch_clamped.found, ch_max.found)
		testing.expect_value(t, ch_clamped.idx, ch_max.idx)
		testing.expect_value(t, ch_clamped.score, ch_max.score)

		ch2_clamped := rerank_extra_candidates(res.candidates[:2], lp[:], "はし", &res.candidates[0], nil, -MAX_RANK_WEIGHT * 10, MAX_RANK_WEIGHT * 10, -MAX_RANK_MARGIN * 10)
		ch2_max := rerank_extra_candidates(res.candidates[:2], lp[:], "はし", &res.candidates[0], nil, -MAX_RANK_WEIGHT, MAX_RANK_WEIGHT, -MAX_RANK_MARGIN)
		testing.expect_value(t, ch2_clamped.found, ch2_max.found)
		testing.expect_value(t, ch2_clamped.idx, ch2_max.idx)
		testing.expect_value(t, ch2_clamped.score, ch2_max.score)
	}
}

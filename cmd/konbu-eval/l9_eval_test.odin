#+test
package konbu_eval

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import "konbu:model/gpt2"

// Build a synthetic dictionary with 18 homophone entries for "はし" ("橋00".."橋17")
// plus multi-word phrases so round-1 (max 16 candidates) leaves unseen paths for round-2.
@(private = "file")
build_l9_round2_mock_dict :: proc() -> Mock_Dict {
	Entry :: struct {
		key:   string,
		value: string,
		lid:   u16,
		rid:   u16,
		cost:  u16,
	}
	entries := make([dynamic]Entry)
	defer delete(entries)
	names := [18]string{
		"橋", "箸", "端", "嘴", "階", "梯", "柱", "走",
		"初", "始", "羽", "葉", "歯", "波", "派", "破",
		"蓮", "蓮実",
	}
	for nm, idx in names {
		append(&entries, Entry{key = "はし", value = nm, lid = 3, rid = 3, cost = u16(1000 + idx * 100)})
	}
	append(&entries, Entry{key = "を", value = "を", lid = 5, rid = 5, cost = 400})
	append(&entries, Entry{key = "わたる", value = "渡る", lid = 3, rid = 3, cost = 600})

	pos_count: u32 = 8
	m := Mock_Dict{}
	append(&m.key_offsets, 0)
	append(&m.key_tokens, 0)
	append(&m.value_offsets, 0)

	val_map := make(map[string]u32)
	defer delete(val_map)
	for e in entries {
		if _, exists := val_map[e.value]; !exists {
			idx := u32(len(m.value_offsets) - 1)
			val_map[e.value] = idx
			append(&m.value_bytes, ..transmute([]u8)e.value)
			append(&m.value_offsets, u32(len(m.value_bytes)))
		}
	}

	key_list := make([dynamic]string)
	defer delete(key_list)
	key_seen := make(map[string]bool)
	defer delete(key_seen)
	for e in entries {
		if !key_seen[e.key] {
			key_seen[e.key] = true
			append(&key_list, e.key)
		}
	}

	for k in key_list {
		enc, _ := dictfile.encode_key_alloc(k)
		defer delete(enc)
		append(&m.key_bytes, ..enc)
		append(&m.key_offsets, u32(len(m.key_bytes)))

		ktoks := make([dynamic]Entry)
		defer delete(ktoks)
		for e in entries {
			if e.key == k do append(&ktoks, e)
		}
		slice.sort_by(ktoks[:], proc(a, b: Entry) -> bool { return a.cost < b.cost })
		for e in ktoks {
			vidx := val_map[e.value]
			raw := dict.pack_token(dict.Token{lid = e.lid, rid = e.rid, cost = e.cost, value_idx = vidx})
			append(&m.tokens, raw)
		}
		append(&m.key_tokens, u32(len(m.tokens)))
	}

	n_keys := len(m.key_offsets) - 1
	k_cap := 16
	for k_cap < (n_keys + 1) * 2 do k_cap *= 2
	m.key_slots = make([]u32, k_cap)
	kmask := u32(k_cap - 1)
	for ki in 0 ..< n_keys {
		kb := m.key_bytes[m.key_offsets[ki]:m.key_offsets[ki + 1]]
		pos := dict.key_hash(kb) & kmask
		for m.key_slots[pos] != 0 do pos = (pos + 1) & kmask
		m.key_slots[pos] = u32(ki + 1)
	}

	n_vals := len(m.value_offsets) - 1
	v_cap := 16
	for v_cap < (n_vals + 1) * 2 do v_cap *= 2
	m.value_slots = make([]u32, v_cap)
	vmask := u32(v_cap - 1)
	for vi in 0 ..< n_vals {
		vb := m.value_bytes[m.value_offsets[vi]:m.value_offsets[vi + 1]]
		pos := dict.key_hash(vb) & vmask
		for m.value_slots[pos] != 0 do pos = (pos + 1) & vmask
		m.value_slots[pos] = u32(vi + 1)
	}

	m.value_tok_offsets = make([]u32, n_vals + 1)
	counts := make([]u32, n_vals)
	defer delete(counts)
	for raw in m.tokens {
		tok := dict.unpack_token(raw)
		counts[tok.value_idx] += 1
	}
	acc: u32 = 0
	for vi in 0 ..< n_vals {
		m.value_tok_offsets[vi] = acc
		acc += counts[vi]
	}
	m.value_tok_offsets[n_vals] = acc
	m.value_tok_indices = make([]u32, len(m.tokens))
	cursors := make([]u32, n_vals)
	defer delete(cursors)
	copy(cursors, m.value_tok_offsets[:n_vals])
	for raw, ti in m.tokens {
		tok := dict.unpack_token(raw)
		m.value_tok_indices[cursors[tok.value_idx]] = u32(ti)
		cursors[tok.value_idx] += 1
	}

	m.connections = make([]i16, int(pos_count * pos_count))
	m.segmenter_bits = make([]u8, (int(pos_count * pos_count) + 7) / 8)
	m.penalties = make([]u16, int(pos_count * 2))
	m.pos_classes = make([]u64, int(pos_count))

	m.view = dictfile.View{
		pos_count         = pos_count,
		key_bytes         = m.key_bytes[:],
		key_offsets       = m.key_offsets[:],
		key_slots         = m.key_slots,
		key_tokens        = m.key_tokens[:],
		tokens            = m.tokens[:],
		value_bytes       = m.value_bytes[:],
		value_offsets     = m.value_offsets[:],
		value_slots       = m.value_slots,
		value_tok_offsets = m.value_tok_offsets,
		value_tok_indices = m.value_tok_indices,
		connections       = m.connections,
		segmenter_bits    = m.segmenter_bits,
		penalties         = m.penalties,
		pos_classes       = m.pos_classes,
		pos_rules         = dictfile.Pos_Rules_View{
			entries    = m.pos_rule_entries[:],
			name_bytes = m.pos_rule_names[:],
		},
	}
	return m
}

// ---------------------------------------------------------------------------
// LE3: Live vs Classic equivalence requires actual model scoring on both sides
// ---------------------------------------------------------------------------

@(test)
test_le3_live_vs_classic_rejects_fallback_asymmetric_and_failed_final_gen :: proc(t: ^testing.T) {
	md := build_eval_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := engine.init(md.view)
	if !testing.expect(t, err == .None) {
		return
	}
	defer engine.destroy(&eng)

	rows := []Context_Row{
		{pair_id = "p001", is_right = false, left = "豆をつかむ", reading = "はし", right = "", expected = "箸"},
		{pair_id = "p001", is_right = false, left = "川にかかる", reading = "はし", right = "", expected = "橋"},
	}

	// Case 1: Always-failing adapter (identical dictionary fallback on both sides).
	// Previously matched 2/2 and passed! Must now record 0 scored/matched and FAIL gate.
	{
		fail_calls := 0
		adp := model.Adapter{
			name = "always-fail",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = r
				_ = cancel
				_ = out
				(^int)(h)^ += 1
				return .Failed
			},
		}
		lc := verify_live_vs_classic(rows, &eng, adp, model.Handle(&fail_calls), engine.default_rank_params())
		testing.expect(t, fail_calls > 0)
		testing.expect_value(t, lc.total, 2)
		testing.expect_value(t, lc.scored_both, 0)
		testing.expect_value(t, lc.matched, 0)
		testing.expect_value(t, lc.incomplete, 2)
		testing.expect_value(t, lc.final_gen_unscored, 2)
		testing.expect(t, lc.live_scoring_failures > 0)
		testing.expect(t, lc.classic_scoring_failures > 0)
		testing.expect(t, !live_classic_gate_passed(lc))
	}

	// Case 2: Identical successful scoring (including legitimately preserving the dictionary top-1).
	{
		ok_calls := 0
		adp := model.Adapter{
			name = "always-ok-preserve-dict",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = cancel
				(^int)(h)^ += 1
				for i in 0 ..< len(r.candidates) {
					// Preserve dictionary order (candidate 0 best).
					out[i] = model.Score{log_prob = -0.5 - f32(i) * 2.0, diverge_at = -1}
				}
				return .Done
			},
		}
		lc := verify_live_vs_classic(rows, &eng, adp, model.Handle(&ok_calls), engine.default_rank_params())
		testing.expect(t, ok_calls >= 4)
		testing.expect_value(t, lc.total, 2)
		testing.expect_value(t, lc.scored_both, 2)
		testing.expect_value(t, lc.matched, 2)
		testing.expect_value(t, lc.mismatches, 0)
		testing.expect_value(t, lc.incomplete, 0)
		testing.expect_value(t, lc.final_gen_unscored, 0)
		testing.expect_value(t, lc.live_scoring_failures, 0)
		testing.expect_value(t, lc.classic_scoring_failures, 0)
		testing.expect(t, live_classic_gate_passed(lc))
	}

	// Case 3: Asymmetric failure — live succeeds (preserving dict top-1), classic fails -> strings match,
	//         but classic was never scored! Gate MUST fail.
	{
		Asym_State :: struct {
			call_idx: int,
		}
		asym_adp := model.Adapter{
			name = "asymmetric-fail",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = cancel
				st := (^Asym_State)(h)
				st.call_idx += 1
				// Odd calls = live ("はし" has 1 request at kana 2), even calls = classic.
				if (st.call_idx & 1) == 0 {
					return .Failed
				}
				for i in 0 ..< len(r.candidates) {
					out[i] = model.Score{log_prob = -0.5 - f32(i) * 2.0, diverge_at = -1}
				}
				return .Done
			},
		}
		as := Asym_State{}
		lc := verify_live_vs_classic(rows, &eng, asym_adp, model.Handle(&as), engine.default_rank_params())
		testing.expect_value(t, lc.total, 2)
		testing.expect_value(t, lc.scored_both, 0)
		testing.expect_value(t, lc.matched, 0)
		testing.expect_value(t, lc.incomplete, 2)
		testing.expect_value(t, lc.live_scored_ok, 2)
		testing.expect_value(t, lc.live_scoring_failures, 0)
		testing.expect_value(t, lc.classic_scored_ok, 0)
		testing.expect_value(t, lc.classic_scoring_failures, 2)
		testing.expect_value(t, lc.final_gen_unscored, 2)
		testing.expect(t, !live_classic_gate_passed(lc))
	}

	// Case 4: Failed final generation — 3-kana reading "きょう": generation at kana 2 ("きょ") succeeds
	//         on BOTH sides, but final generation at kana 3 ("きょう") fails on BOTH sides.
	//         Strings match via fallback, yet final generation was unscored! Gate MUST fail.
	{
		rows3 := []Context_Row{
			{pair_id = "p002", is_right = false, left = "昨日は", reading = "きょう", right = "", expected = "今日"},
		}
		Final_Fail_State :: struct {
			calls: int,
		}
		ff_adp := model.Adapter{
			name = "final-gen-fail",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = cancel
				(^Final_Fail_State)(h).calls += 1
				if r.reading == "きょう" {
					return .Failed
				}
				for i in 0 ..< len(r.candidates) {
					out[i] = model.Score{log_prob = -0.5 - f32(i) * 2.0, diverge_at = -1}
				}
				return .Done
			},
		}
		fs := Final_Fail_State{}
		lc := verify_live_vs_classic(rows3, &eng, ff_adp, model.Handle(&fs), engine.default_rank_params())
		testing.expect_value(t, lc.total, 1)
		testing.expect_value(t, lc.live_requests, 2)
		testing.expect_value(t, lc.live_scored_ok, 1)
		testing.expect_value(t, lc.live_scoring_failures, 1)
		testing.expect_value(t, lc.classic_requests, 2)
		testing.expect_value(t, lc.classic_scored_ok, 1)
		testing.expect_value(t, lc.classic_scoring_failures, 1)
		testing.expect_value(t, lc.final_gen_unscored, 1)
		testing.expect_value(t, lc.scored_both, 0)
		testing.expect_value(t, lc.matched, 0)
		testing.expect_value(t, lc.incomplete, 1)
		testing.expect(t, !live_classic_gate_passed(lc))
	}
}

// ---------------------------------------------------------------------------
// LE5: Top-1 optimality certificate checks in dict evaluation
// ---------------------------------------------------------------------------

@(test)
test_le5_eval_certifies_optimal_top1_and_detects_forged_results :: proc(t: ^testing.T) {
	md := build_eval_mock_dict()
	defer mock_dict_destroy(&md)

	e_full, err1 := engine.init(md.view)
	if !testing.expect(t, err1 == .None) { return }
	defer engine.destroy(&e_full)
	e_inc, err2 := engine.init(md.view)
	if !testing.expect(t, err2 == .None) { return }
	defer engine.destroy(&e_inc)

	rows := []Eval_Row{
		{reading = "はしをわたる", expected = "箸を渡る", is_test = false},
		{reading = "きょうのかいぎ", expected = "今日の会議", is_test = true},
	}
	st := evaluate_set("mock", rows, &e_full, &e_inc)
	testing.expect_value(t, st.feasible_failures, 0)
	testing.expect_value(t, st.optimal_cert_failures, 0)
	testing.expect_value(t, st.path_ok_failures, 0)
	testing.expect_value(t, st.incremental_mismatches, 0)
	testing.expect(t, st.prefixes_checked > 0)

	// Verify swapped order, forged cost, and mismatched surface fail the certificate used by evaluate_set.
	engine.reset(&e_full)
	res, cerr := engine.convert(&e_full, "はし", nil, 0, engine.MAX_CANDIDATES, true)
	if !testing.expect(t, cerr == .None) { return }
	defer engine.free_convert_result(&res)
	testing.expect(t, res.optimal_certified)
	testing.expect_value(t, engine.verify_top1_certificate(&e_full, res), engine.Top1_Cert_Status.Certified)

	// Swapped order.
	swapped := res
	scands := [2]engine.Candidate_Output{res.candidates[1], res.candidates[0]}
	swapped.candidates = scands[:]
	testing.expect_value(t, engine.verify_top1_certificate(&e_full, swapped), engine.Top1_Cert_Status.Not_Optimal)

	// Forged cost.
	forged := res
	fcands := [1]engine.Candidate_Output{res.candidates[0]}
	fcands[0].cost -= 5
	forged.candidates = fcands[:]
	testing.expect_value(t, engine.verify_top1_certificate(&e_full, forged), engine.Top1_Cert_Status.Cost_Mismatch)

	// Surface of another path.
	surf_bad := res
	mcands := [1]engine.Candidate_Output{res.candidates[0]}
	mcands[0].surface = res.candidates[1].surface
	surf_bad.candidates = mcands[:]
	testing.expect_value(t, engine.verify_top1_certificate(&e_full, surf_bad), engine.Top1_Cert_Status.Surface_Mismatch)
}

// ---------------------------------------------------------------------------
// LE6 & LE11: Round-2 path_ok propagation, per-request timing & late round-2
// ---------------------------------------------------------------------------

@(test)
test_le6_round2_path_ok_failure_counted_once_and_round1_kept :: proc(t: ^testing.T) {
	md := build_l9_round2_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := engine.init(md.view)
	if !testing.expect(t, err == .None) { return }
	defer engine.destroy(&eng)

	// Inject invalid continuation path during round-1 adapter callback:
	// 1) Invalid FIRST continuation path ("蓮" cost 2600 is 17th cand, outside round 1's 16).
	// 2) Invalid SUBSEQUENT continuation path ("蓮" valid 1st, "蓮実" cost 2700 corrupted 2nd).
	Inject_State :: struct {
		eng:          ^engine.Engine,
		corrupt_cost: u16,
		calls:        int,
	}
	inject_adp := model.Adapter{
		name = "inject-r2-path-ok",
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = cancel
			s := (^Inject_State)(h)
			s.calls += 1
			// Corrupt the target node right before round-2 continuation runs.
			for nid := s.eng.end_offsets[2]; nid < s.eng.end_offsets[3]; nid += 1 {
				if s.eng.nodes[nid].start == 0 && s.eng.nodes[nid].wcost == s.corrupt_cost {
					s.eng.nodes[nid].end = 99
					break
				}
			}
			for i in 0 ..< len(r.candidates) {
				sc := model.Score{log_prob = -1.0 - f32(i) * 2.0, diverge_at = 0}
				w := "蓮"
				copy(sc.wanted[:len(w)], transmute([]u8)w)
				sc.wanted_len = u8(len(w))
				out[i] = sc
			}
			return .Done
		},
	}

	// Both invalid first (wcost=2600) and invalid subsequent (wcost=2700) continuation paths:
	// - round-1 result ("橋") is kept and matches expected
	// - path_ok_failures == 1 and round2_path_ok_failures == 1 (counted exactly once!)
	for bad_cost in ([2]u16{2600, 2700}) {
		ist := Inject_State{eng = &eng, corrupt_cost = bad_cost}
		timing: Model_Timing_Collector
		model_timing_collector_init(&timing, 8)
		defer model_timing_collector_destroy(&timing)

		mrows := []Eval_Row{{reading = "はし", expected = "橋", is_test = false}}
		ms := evaluate_mozc_with_model(mrows, &eng, inject_adp, model.Handle(&ist), engine.default_rank_params(), 0, false, &timing)
		testing.expect_value(t, ms.model_top1_hits, 1)
		testing.expect_value(t, ms.path_ok_failures, 1)
		testing.expect_value(t, ms.round2_path_ok_failures, 1)
		testing.expect_value(t, ms.round2_wanted, 1)
		testing.expect_value(t, ms.round2_ran, 0)
		testing.expect_value(t, ms.optimal_cert_failures, 0)
		testing.expect_value(t, len(timing.request_ns), 1)
		testing.expect_value(t, len(timing.ranking_op_ns), 1)

		// Also verify through `evaluate_context_with_model`.
		ist2 := Inject_State{eng = &eng, corrupt_cost = bad_cost}
		crows := []Context_Row{
			{pair_id = "p1", left = "川", reading = "はし", right = "", expected = "橋"},
		}
		cs := evaluate_context_with_model(crows, &eng, inject_adp, model.Handle(&ist2), engine.default_rank_params(), 0, false, &timing)
		testing.expect_value(t, cs.model_top1_hits, 1)
		testing.expect_value(t, cs.path_ok_failures, 1)
		testing.expect_value(t, cs.round2_path_ok_failures, 1)
		testing.expect_value(t, cs.round2_wanted, 1)
		testing.expect_value(t, cs.round2_ran, 0)
	}
}

@(test)
test_le11_per_request_timing_and_outcome_counts :: proc(t: ^testing.T) {
	md := build_l9_round2_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := engine.init(md.view)
	if !testing.expect(t, err == .None) { return }
	defer engine.destroy(&eng)

	Scenario :: enum {
		Single_Done,
		Two_Done,
		R2_Deadline,
		R2_Failed,
		R2_Budget_Exhausted,
	}
	Scen_State :: struct {
		scen:  Scenario,
		calls: int,
	}
	scen_adp := model.Adapter{
		name = "le11-scen",
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = cancel
			s := (^Scen_State)(h)
			s.calls += 1
			if s.calls == 1 {
				if s.scen == .R2_Budget_Exhausted {
					time.sleep(5 * time.Millisecond)
				}
				for i in 0 ..< len(r.candidates) {
					if s.scen == .Single_Done {
						out[i] = model.Score{log_prob = -1.0 - f32(i), diverge_at = -1}
					} else {
						sc := model.Score{log_prob = -3.0 - f32(i), diverge_at = 0}
						w := "蓮"
						copy(sc.wanted[:len(w)], transmute([]u8)w)
						sc.wanted_len = u8(len(w))
						out[i] = sc
					}
				}
				return .Done
			}
			#partial switch s.scen {
			case .Two_Done:
				for i in 0 ..< len(r.candidates) {
					out[i] = model.Score{log_prob = -0.1 - f32(i), diverge_at = -1}
				}
				return .Done
			case .R2_Deadline:
				return .Deadline
			case .R2_Failed:
				return .Failed
			}
			return .Failed
		},
	}

	rows := []Eval_Row{{reading = "はし", expected = "橋", is_test = false}}

	// Run all 5 scenarios into one timing collector and verify exact per-row & aggregate counts.
	timing: Model_Timing_Collector
	model_timing_collector_init(&timing, 16)
	defer model_timing_collector_destroy(&timing)

	// 1. Single_Done: 1 request (r1 .Done), 1 ranking op.
	{
		ss := Scen_State{scen = .Single_Done}
		ms := evaluate_mozc_with_model(rows, &eng, scen_adp, model.Handle(&ss), engine.default_rank_params(), 0, false, &timing)
		testing.expect_value(t, ms.round1_requests, 1)
		testing.expect_value(t, ms.round1_done, 1)
		testing.expect_value(t, ms.round2_wanted, 0)
		testing.expect_value(t, ms.round2_ran, 0)
	}

	// 2. Two_Done: 2 requests (r1 .Done, r2 .Done), 1 ranking op.
	{
		ss := Scen_State{scen = .Two_Done}
		ms := evaluate_mozc_with_model(rows, &eng, scen_adp, model.Handle(&ss), engine.default_rank_params(), 0, false, &timing)
		testing.expect_value(t, ms.round1_requests, 1)
		testing.expect_value(t, ms.round1_done, 1)
		testing.expect_value(t, ms.round2_wanted, 1)
		testing.expect_value(t, ms.round2_ran, 1)
		testing.expect_value(t, ms.round2_done, 1)
		testing.expect_value(t, ms.round2_changed, 1)
		testing.expect_value(t, ms.round2_deadline, 0)
		testing.expect_value(t, ms.round2_dropped_time, 0)
	}

	// 3. R2_Deadline: 2 requests (r1 .Done, r2 .Deadline), 1 ranking op, round2_deadline == 1, round2_dropped_time == 0.
	{
		ss := Scen_State{scen = .R2_Deadline}
		ms := evaluate_mozc_with_model(rows, &eng, scen_adp, model.Handle(&ss), engine.default_rank_params(), 0, false, &timing)
		testing.expect_value(t, ms.round1_done, 1)
		testing.expect_value(t, ms.round2_ran, 1)
		testing.expect_value(t, ms.round2_done, 0)
		testing.expect_value(t, ms.round2_deadline, 1)
		testing.expect_value(t, ms.round2_failed, 0)
		testing.expect_value(t, ms.round2_dropped_time, 0)
		testing.expect_value(t, ms.model_top1_hits, 1) // round 1 kept!
	}

	// 4. R2_Failed: 2 requests (r1 .Done, r2 .Failed), 1 ranking op, round2_failed == 1, round2_deadline == 0.
	{
		ss := Scen_State{scen = .R2_Failed}
		ms := evaluate_mozc_with_model(rows, &eng, scen_adp, model.Handle(&ss), engine.default_rank_params(), 0, false, &timing)
		testing.expect_value(t, ms.round1_done, 1)
		testing.expect_value(t, ms.round2_ran, 1)
		testing.expect_value(t, ms.round2_failed, 1)
		testing.expect_value(t, ms.round2_deadline, 0)
		testing.expect_value(t, ms.round2_dropped_time, 0)
		testing.expect_value(t, ms.model_top1_hits, 1)
	}

	// 5. R2_Budget_Exhausted (deadline_ms=20 < 25ms threshold): 1 request (r1 .Done), round2_dropped_time == 1, round2_ran == 0.
	{
		ss := Scen_State{scen = .R2_Budget_Exhausted}
		ms := evaluate_mozc_with_model(rows, &eng, scen_adp, model.Handle(&ss), engine.default_rank_params(), 20, false, &timing)
		testing.expect_value(t, ms.round1_done, 1)
		testing.expect_value(t, ms.round2_wanted, 1)
		testing.expect_value(t, ms.round2_ran, 0)
		testing.expect_value(t, ms.round2_dropped_time, 1)
		testing.expect_value(t, ms.round2_deadline, 0)
		testing.expect_value(t, ms.round2_failed, 0)
	}

	// Aggregate collector checks across all 5 rows:
	// 5 round-1 calls + 3 dispatched round-2 calls = 8 total requests, 5 whole ranking operations.
	testing.expect_value(t, len(timing.records), 8)
	testing.expect_value(t, len(timing.request_ns), 8)
	testing.expect_value(t, len(timing.round1_ns), 5)
	testing.expect_value(t, len(timing.round2_ns), 3)
	testing.expect_value(t, len(timing.ranking_op_ns), 5)
	testing.expect_value(t, timing.round1_done, 5)
	testing.expect_value(t, timing.round1_deadline, 0)
	testing.expect_value(t, timing.round1_failed, 0)
	testing.expect_value(t, timing.round2_done, 1)
	testing.expect_value(t, timing.round2_deadline, 1)
	testing.expect_value(t, timing.round2_failed, 1)
	testing.expect_value(t, timing.round2_dropped_time, 1)
}

// ---------------------------------------------------------------------------
// LE12: Strict TSV loading — malformed rows, empty sets, canonical row counts
// ---------------------------------------------------------------------------

@(test)
test_le12_strict_tsv_loading_rejects_malformed_empty_and_wrong_counts :: proc(t: ^testing.T) {
	tmp_dir, tmp_err := os.make_directory_temp("", "konbu-eval-le12-*", context.allocator)
	testing.expect_value(t, tmp_err, nil)
	defer delete(tmp_dir)
	defer _ = os.remove_all(tmp_dir)

	// 1. Malformed rows (missing tab, extra tab, empty column) report exact path and line.
	{
		p_missing, _ := filepath.join({tmp_dir, "missing_tab.tsv"}, context.allocator)
		defer delete(p_missing)
		_ = os.write_entire_file(p_missing, transmute([]u8)string("# header\nあ\tあ\nbroken_no_tab\n"))

		diag: Tsv_Load_Diagnostic
		r, b, ok := load_tsv(p_missing, 0, &diag)
		defer { delete(r); delete(b) }
		testing.expect(t, !ok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.path, p_missing)
		testing.expect_value(t, diag.line, 3)

		tr, tb, tok := load_typing_tsv(p_missing, 0, &diag)
		defer { delete(tr); delete(tb) }
		testing.expect(t, !tok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.line, 3)

		p_extra, _ := filepath.join({tmp_dir, "extra_tab.tsv"}, context.allocator)
		defer delete(p_extra)
		_ = os.write_entire_file(p_extra, transmute([]u8)string("あ\tあ\textra\n"))

		r2, b2, ok2 := load_tsv(p_extra, 0, &diag)
		defer { delete(r2); delete(b2) }
		testing.expect(t, !ok2)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.line, 1)

		tr2, tb2, tok2 := load_typing_tsv(p_extra, 0, &diag)
		defer { delete(tr2); delete(tb2) }
		testing.expect(t, !tok2)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.line, 1)

		p_empty_col, _ := filepath.join({tmp_dir, "empty_col.tsv"}, context.allocator)
		defer delete(p_empty_col)
		_ = os.write_entire_file(p_empty_col, transmute([]u8)string("あ\t   \n"))

		r3, b3, ok3 := load_tsv(p_empty_col, 0, &diag)
		defer { delete(r3); delete(b3) }
		testing.expect(t, !ok3)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.line, 1)
	}

	// 2. Empty and comment-only files fail with .Empty_Set in ALL loaders.
	{
		p_empty, _ := filepath.join({tmp_dir, "empty.tsv"}, context.allocator)
		defer delete(p_empty)
		_ = os.write_entire_file(p_empty, transmute([]u8)string("# comment only\n\n"))

		diag: Tsv_Load_Diagnostic
		r, b, ok := load_tsv(p_empty, 0, &diag)
		defer { delete(r); delete(b) }
		testing.expect(t, !ok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Empty_Set)
		testing.expect_value(t, diag.path, p_empty)

		tr, tb, tok := load_typing_tsv(p_empty, 0, &diag)
		defer { delete(tr); delete(tb) }
		testing.expect(t, !tok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Empty_Set)

		cr, cb, cok := load_and_validate_context_tsv(p_empty, false, &diag)
		defer { delete(cr); delete(cb) }
		testing.expect(t, !cok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Empty_Set)

		crr, crb, crok := load_correct_tsv(p_empty, 0, &diag)
		defer { delete(crr); delete(crb) }
		testing.expect(t, !crok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Empty_Set)

		pr, pb, pok := load_planted_tsv(p_empty, 0, &diag)
		defer { free_planted_rows(&pr); delete(pb) }
		testing.expect(t, !pok)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Empty_Set)
	}

	// 3. Truncated corpora fail canonical row-count checks with .Row_Count_Mismatch,
	//    while explicit experimental mode (`expected_rows == 0` / `canonical == false`) accepts valid small sets.
	{
		p_short, _ := filepath.join({tmp_dir, "short_valid.tsv"}, context.allocator)
		defer delete(p_short)
		_ = os.write_entire_file(p_short, transmute([]u8)string("あ\tあ\nい\tい\n"))

		diag: Tsv_Load_Diagnostic
		r_can, b_can, ok_can := load_tsv(p_short, CANONICAL_MOZC_ROWS, &diag)
		defer { delete(r_can); delete(b_can) }
		testing.expect(t, !ok_can)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Row_Count_Mismatch)
		testing.expect_value(t, diag.expected_rows, CANONICAL_MOZC_ROWS)
		testing.expect_value(t, diag.actual_rows, 2)
		testing.expect_value(t, diag.path, p_short)
		testing.expect_value(t, diag.line, 2)

		r_exp, b_exp, ok_exp := load_tsv(p_short, 0, &diag)
		defer { delete(r_exp); delete(b_exp) }
		testing.expect(t, ok_exp)
		testing.expect_value(t, len(r_exp), 2)

		// Typing canonical count check.
		tr_can, tb_can, tok_can := load_typing_tsv(p_short, CANONICAL_TYPING_ROWS, &diag)
		defer { delete(tr_can); delete(tb_can) }
		testing.expect(t, !tok_can)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Row_Count_Mismatch)
		testing.expect_value(t, diag.expected_rows, CANONICAL_TYPING_ROWS)
		testing.expect_value(t, diag.actual_rows, 2)

		// Context canonical vs experimental check (1 valid pair = 2 rows != 230).
		p_ctx, _ := filepath.join({tmp_dir, "small_ctx.tsv"}, context.allocator)
		defer delete(p_ctx)
		_ = os.write_entire_file(p_ctx, transmute([]u8)string(
			"p001\tleft\t豆をつかむ\tはし\t\t箸\n" +
			"p001\tleft\t川にかかる\tはし\t\t橋\n",
		))
		cr_can, cb_can, cok_can := load_and_validate_context_tsv(p_ctx, true, &diag)
		defer { delete(cr_can); delete(cb_can) }
		testing.expect(t, !cok_can)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Row_Count_Mismatch)
		testing.expect_value(t, diag.expected_rows, CANONICAL_CONTEXT_ROWS)
		testing.expect_value(t, diag.actual_rows, 2)

		cr_exp, cb_exp, cok_exp := load_and_validate_context_tsv(p_ctx, false, &diag)
		defer { delete(cr_exp); delete(cb_exp) }
		testing.expect(t, cok_exp)
		testing.expect_value(t, len(cr_exp), 2)

		// Correct and planted canonical row counts.
		p_cor, _ := filepath.join({tmp_dir, "small_cor.tsv"}, context.allocator)
		defer delete(p_cor)
		_ = os.write_entire_file(p_cor, transmute([]u8)string("c001\t今日は良い天気です。\n"))
		crr_can, crb_can, crok_can := load_correct_tsv(p_cor, CANONICAL_CORRECT_ROWS, &diag)
		defer { delete(crr_can); delete(crb_can) }
		testing.expect(t, !crok_can)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Row_Count_Mismatch)
		testing.expect_value(t, diag.expected_rows, CANONICAL_CORRECT_ROWS)

		p_pl, _ := filepath.join({tmp_dir, "small_pl.tsv"}, context.allocator)
		defer delete(p_pl)
		_ = os.write_entire_file(p_pl, transmute([]u8)string("e001\t貴重な機械を逃した。\t3:機械->機会\n"))
		pr_can, pb_can, pok_can := load_planted_tsv(p_pl, CANONICAL_PLANTED_ROWS, &diag)
		defer { free_planted_rows(&pr_can); delete(pb_can) }
		testing.expect(t, !pok_can)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Row_Count_Mismatch)
		testing.expect_value(t, diag.expected_rows, CANONICAL_PLANTED_ROWS)

		// Whitespace-only columns in correct.tsv and planted.tsv must be rejected as malformed.
		p_ws_cor, _ := filepath.join({tmp_dir, "ws_cor.tsv"}, context.allocator)
		defer delete(p_ws_cor)
		_ = os.write_entire_file(p_ws_cor, transmute([]u8)string("c001\t   \n"))
		crr_ws, crb_ws, crok_ws := load_correct_tsv(p_ws_cor, 0, &diag)
		defer { delete(crr_ws); delete(crb_ws) }
		testing.expect(t, !crok_ws)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.line, 1)

		p_ws_pl, _ := filepath.join({tmp_dir, "ws_pl.tsv"}, context.allocator)
		defer delete(p_ws_pl)
		_ = os.write_entire_file(p_ws_pl, transmute([]u8)string("   \t貴重な機械を逃した。\t3:機械->機会\n"))
		pr_ws, pb_ws, pok_ws := load_planted_tsv(p_ws_pl, 0, &diag)
		defer { free_planted_rows(&pr_ws); delete(pb_ws) }
		testing.expect(t, !pok_ws)
		testing.expect_value(t, diag.kind, Tsv_Load_Error_Kind.Malformed_Row)
		testing.expect_value(t, diag.line, 1)
	}

	// 4. Verify all checked-in canonical corpora load cleanly with exact canonical counts.
	{
		canon_2col := [4]struct { file: string, count: int }{
			{"eval/mozc.tsv", CANONICAL_MOZC_ROWS},
			{"eval/names.tsv", CANONICAL_NAMES_ROWS},
			{"eval/mixed.tsv", CANONICAL_MIXED_ROWS},
			{"eval/short.tsv", CANONICAL_SHORT_ROWS},
		}
		for c in canon_2col {
			diag: Tsv_Load_Diagnostic
			r, b, ok := load_tsv(c.file, c.count, &diag)
			defer { delete(r); delete(b) }
			testing.expect(t, ok, fmt.tprintf("expected canonical %s (%d rows) to load cleanly", c.file, c.count))
			testing.expect_value(t, len(r), c.count)
		}
		{
			diag: Tsv_Load_Diagnostic
			tr, tb, ok := load_typing_tsv("eval/typing.tsv", CANONICAL_TYPING_ROWS, &diag)
			defer { delete(tr); delete(tb) }
			testing.expect(t, ok)
			testing.expect_value(t, len(tr), CANONICAL_TYPING_ROWS)
		}
		{
			diag: Tsv_Load_Diagnostic
			cr, cb, ok := load_and_validate_context_tsv("eval/context.tsv", true, &diag)
			defer { delete(cr); delete(cb) }
			testing.expect(t, ok)
			testing.expect_value(t, len(cr), CANONICAL_CONTEXT_ROWS)
		}
		{
			diag: Tsv_Load_Diagnostic
			crr, crb, ok := load_correct_tsv("eval/correct.tsv", CANONICAL_CORRECT_ROWS, &diag)
			defer { delete(crr); delete(crb) }
			testing.expect(t, ok)
			testing.expect_value(t, len(crr), CANONICAL_CORRECT_ROWS)
		}
		{
			diag: Tsv_Load_Diagnostic
			pr, pb, ok := load_planted_tsv("eval/planted.tsv", CANONICAL_PLANTED_ROWS, &diag)
			defer { free_planted_rows(&pr); delete(pb) }
			testing.expect(t, ok)
			testing.expect_value(t, len(pr), CANONICAL_PLANTED_ROWS)
		}
	}
	_ = strings.has_prefix
}

// G4 cross-package invariant: the Self-LM single-survivor skip threshold in model/gpt2
// must strictly cover engine's beam-generation mass threshold so Pass 1 can never skip
// Self-LM on a call that subsequently triggers 5-beam generation (preserving score scale).
@(test)
test_g4_self_lm_skip_threshold_exceeds_beam_mass_threshold :: proc(t: ^testing.T) {
	skip_mass := math.exp(f64(gpt2.SELF_LM_SKIP_MIN_KKC_LP))
	beam_mass := f64(engine.DEFAULT_BEAM_MASS_THRESHOLD)
	testing.expectf(
		t,
		skip_mass >= beam_mass,
		"exp(SELF_LM_SKIP_MIN_KKC_LP)=%.6f must be >= DEFAULT_BEAM_MASS_THRESHOLD=%.6f",
		skip_mass,
		beam_mass,
	)
}

// U3 (S13 low 1): `konbu-eval context --second-model` prints the second model's gates and targets
// (>=85% / >=87%, latency and memory reported-only without default-model FAIL labels).
@(test)
test_u3_second_model_summary_labels :: proc(t: ^testing.T) {
	metrics := Process_Metrics{load_1m = 1.5, load_5m = 2.0, load_15m = 2.5}
	fp := Footprint_Eval{
		available            = true,
		phys_footprint_bytes = 220_000_000,
		phys_footprint_mb    = 220.0,
		rss_bytes            = 240_000_000,
		rss_mb               = 240.0,
		gate_passed          = false,
		target_met           = false,
	}

	sec := format_context_summary_labels(
		second_model = true,
		gate_mozc_79 = true, target_mozc_82 = true, gate_mozc_85 = true, target_mozc_87 = true,
		req_count = 100, r1_count = 90, r2_count = 10,
		r1_dl = 0, r1_fail = 0, r2_dl = 0, r2_fail = 0, r2_dropped = 0,
		req_p50_ms = 24.5, req_p95_ms = 55.0, req_p99_ms = 70.0,
		gate_req_p50 = false, target_req_p50 = false, target_req_p95 = false,
		op_count = 90,
		op_p50_ms = 25.0, op_p95_ms = 60.0, op_p99_ms = 75.0, op_mean_ms = 28.0,
		gate_ranking_op_p50 = false,
		metrics = metrics,
		fp = fp,
	)
	defer destroy_context_summary_labels(&sec)

	testing.expect(t, strings.contains(sec.mozc_tag, "gate >=85%: PASS"), sec.mozc_tag)
	testing.expect(t, strings.contains(sec.mozc_tag, "target >=87%: met"), sec.mozc_tag)
	testing.expect(t, !strings.contains(sec.mozc_tag, "79%"), sec.mozc_tag)
	testing.expect(t, strings.contains(sec.req_timing_line, "second model: reported"), sec.req_timing_line)
	testing.expect(t, !strings.contains(sec.req_timing_line, "FAIL"), sec.req_timing_line)
	testing.expect(t, !strings.contains(sec.req_timing_line, "gate<=20ms"), sec.req_timing_line)
	testing.expect(t, strings.contains(sec.op_timing_line, "second model: reported"), sec.op_timing_line)
	testing.expect(t, !strings.contains(sec.op_timing_line, "FAIL"), sec.op_timing_line)
	testing.expect(t, strings.contains(sec.memory_line, "second model: reported"), sec.memory_line)
	testing.expect(t, !strings.contains(sec.memory_line, "gate<=160"), sec.memory_line)

	// Default model keeps default gates (>=79% / >=82%, <=20ms, <=160 MB).
	def := format_context_summary_labels(
		second_model = false,
		gate_mozc_79 = true, target_mozc_82 = true, gate_mozc_85 = false, target_mozc_87 = false,
		req_count = 100, r1_count = 90, r2_count = 10,
		r1_dl = 0, r1_fail = 0, r2_dl = 0, r2_fail = 0, r2_dropped = 0,
		req_p50_ms = 12.0, req_p95_ms = 22.0, req_p99_ms = 26.0,
		gate_req_p50 = true, target_req_p50 = false, target_req_p95 = true,
		op_count = 90,
		op_p50_ms = 12.5, op_p95_ms = 23.0, op_p99_ms = 27.0, op_mean_ms = 13.0,
		gate_ranking_op_p50 = true,
		metrics = metrics,
		fp = fp,
	)
	defer destroy_context_summary_labels(&def)

	testing.expect(t, strings.contains(def.mozc_tag, "gate >=79%: PASS"), def.mozc_tag)
	testing.expect(t, strings.contains(def.mozc_tag, "target >=82%: met"), def.mozc_tag)
	testing.expect(t, strings.contains(def.req_timing_line, "gate<=20ms: PASS"), def.req_timing_line)
	testing.expect(t, strings.contains(def.op_timing_line, "gate<=20ms: PASS"), def.op_timing_line)
	testing.expect(t, strings.contains(def.memory_line, "gate<=160 MB:"), def.memory_line)
}

// U3: Long-text evaluation formats both the 120 ms product-budget and unlimited 2,000-char times
// with both named clearly in JSON and stdout.
@(test)
test_u3_long_2000_comparison_reporting :: proc(t: ^testing.T) {
	md := build_eval_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := engine.init(md.view)
	if !testing.expect(t, err == .None) { return }
	defer engine.destroy(&eng)

	params := engine.default_rank_params()
	cmp := Long_2000_Comparison{
		budget_120ms = Long_2000_Pair{
			deadline_ms = PRODUCT_LONG_BUDGET_MS,
			punct       = run_one_long_stress_case(&eng, model.Adapter{}, nil, params, 2000, true, PRODUCT_LONG_BUDGET_MS),
			unpunct     = run_one_long_stress_case(&eng, model.Adapter{}, nil, params, 2000, false, PRODUCT_LONG_BUDGET_MS),
		},
		unlimited = Long_2000_Pair{
			deadline_ms = 0,
			punct       = run_one_long_stress_case(&eng, model.Adapter{}, nil, params, 2000, true, 0),
			unpunct     = run_one_long_stress_case(&eng, model.Adapter{}, nil, params, 2000, false, 0),
		},
	}
	defer {
		delete(cmp.budget_120ms.punct.name)
		delete(cmp.budget_120ms.unpunct.name)
		delete(cmp.unlimited.punct.name)
		delete(cmp.unlimited.unpunct.name)
	}

	testing.expect(t, long_stress_case_ok(cmp.budget_120ms.punct))
	testing.expect(t, long_stress_case_ok(cmp.budget_120ms.unpunct))
	testing.expect(t, long_stress_case_ok(cmp.unlimited.punct))
	testing.expect(t, long_stress_case_ok(cmp.unlimited.unpunct))

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)
	format_long_2000_comparison_json(&jb, cmp)
	js := strings.to_string(jb)
	testing.expect(t, strings.contains(js, `"stress_2000_comparison"`), js)
	testing.expect(t, strings.contains(js, `"budget_120ms"`), js)
	testing.expect(t, strings.contains(js, `"deadline_ms": 120`), js)
	testing.expect(t, strings.contains(js, `"unlimited"`), js)
	testing.expect(t, strings.contains(js, `"deadline_ms": 0`), js)
	testing.expect(t, strings.contains(js, `"2000_punct"`), js)
	testing.expect(t, strings.contains(js, `"2000_unpunct"`), js)

	txt := format_long_2000_comparison_text(cmp)
	defer delete(txt)
	testing.expect(t, strings.contains(txt, "budget_120ms (120 ms product budget)"), txt)
	testing.expect(t, strings.contains(txt, "unlimited (no deadline limit)"), txt)
	testing.expect(t, strings.contains(txt, "2000_punct="), txt)
	testing.expect(t, strings.contains(txt, "2000_unpunct="), txt)
}

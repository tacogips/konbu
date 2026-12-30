#+test
package konbu_eval

import "core:slice"
import "core:strings"
import "core:testing"
import "konbu:correct"
import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:model"

@(private = "file")
Mock_Entry :: struct {
	key:   string,
	value: string,
	lid:   u16,
	rid:   u16,
	cost:  u16,
}

@(private)
Mock_Dict :: struct {
	view:              dictfile.View,
	key_bytes:         [dynamic]u8,
	key_offsets:       [dynamic]u32,
	key_slots:         []u32,
	key_tokens:        [dynamic]u32,
	tokens:            [dynamic]u64,
	value_bytes:       [dynamic]u8,
	value_offsets:     [dynamic]u32,
	value_slots:       []u32,
	value_tok_offsets: []u32,
	value_tok_indices: []u32,
	connections:       []i16,
	segmenter_bits:    []u8,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rule_entries:  [dynamic]dictfile.Pos_Rule_Entry,
	pos_rule_names:    [dynamic]u8,
}

@(private)
mock_dict_destroy :: proc(m: ^Mock_Dict) {
	delete(m.key_bytes)
	delete(m.key_offsets)
	delete(m.key_slots)
	delete(m.key_tokens)
	delete(m.tokens)
	delete(m.value_bytes)
	delete(m.value_offsets)
	delete(m.value_slots)
	delete(m.value_tok_offsets)
	delete(m.value_tok_indices)
	delete(m.connections)
	delete(m.segmenter_bits)
	delete(m.penalties)
	delete(m.pos_classes)
	delete(m.pos_rule_entries)
	delete(m.pos_rule_names)
}

@(private = "file")
next_pow2_min :: proc(n: int) -> int {
	p := 16
	for p < n * 2 {
		p *= 2
	}
	return p
}

@(private)
build_eval_mock_dict :: proc() -> Mock_Dict {
	entries := []Mock_Entry{
		{"きちょう", "貴重", 3, 3, 3800},
		{"な", "な", 5, 5, 1000},
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"きかい", "奇怪", 3, 3, 5500},
		{"を", "を", 5, 5, 1000},
		{"のがさ", "逃さ", 3, 3, 3500},
		{"ない", "ない", 5, 5, 1000},
		{"のがし", "逃し", 3, 3, 3500},
		{"た", "た", 5, 5, 1000},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4100},
		{"わたる", "渡る", 3, 3, 3500},
		{"きょう", "今日", 3, 3, 3500},
		{"の", "の", 5, 5, 1000},
		{"かいぎ", "会議", 3, 3, 3500},
		{"しりょう", "資料", 3, 3, 3500},
		{"。", "。", 5, 5, 500},
	}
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

		ktoks := make([dynamic]Mock_Entry)
		defer delete(ktoks)
		for e in entries {
			if e.key == k {
				append(&ktoks, e)
			}
		}
		slice.sort_by(ktoks[:], proc(a, b: Mock_Entry) -> bool {
			return a.cost < b.cost
		})
		for e in ktoks {
			vidx := val_map[e.value]
			raw := dict.pack_token(dict.Token{
				lid       = e.lid,
				rid       = e.rid,
				cost      = e.cost,
				value_idx = vidx,
			})
			append(&m.tokens, raw)
		}
		append(&m.key_tokens, u32(len(m.tokens)))
	}

	n_keys := len(m.key_offsets) - 1
	k_cap := next_pow2_min(n_keys + 1)
	m.key_slots = make([]u32, k_cap)
	kmask := u32(k_cap - 1)
	for ki in 0 ..< n_keys {
		kb := m.key_bytes[m.key_offsets[ki]:m.key_offsets[ki + 1]]
		pos := dict.key_hash(kb) & kmask
		for m.key_slots[pos] != 0 {
			pos = (pos + 1) & kmask
		}
		m.key_slots[pos] = u32(ki + 1)
	}

	n_vals := len(m.value_offsets) - 1
	v_cap := next_pow2_min(n_vals + 1)
	m.value_slots = make([]u32, v_cap)
	vmask := u32(v_cap - 1)
	for vi in 0 ..< n_vals {
		vb := m.value_bytes[m.value_offsets[vi]:m.value_offsets[vi + 1]]
		pos := dict.key_hash(vb) & vmask
		for m.value_slots[pos] != 0 {
			pos = (pos + 1) & vmask
		}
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
		pos := cursors[tok.value_idx]
		m.value_tok_indices[pos] = u32(ti)
		cursors[tok.value_idx] = pos + 1
	}

	pos_sq := int(pos_count * pos_count)
	m.connections = make([]i16, pos_sq)
	m.segmenter_bits = make([]u8, (pos_sq + 7) / 8)
	m.penalties = make([]u16, int(pos_count) * 2)
	m.pos_classes = make([]u64, int(pos_count))

	rules := [2]struct {
		name: string,
		id:   u16,
	}{
		{"Unknown", 1},
		{"Number", 2},
	}
	for r, idx in rules {
		off := u32(len(m.pos_rule_names))
		append(&m.pos_rule_names, ..transmute([]u8)r.name)
		append(&m.pos_rule_entries, dictfile.Pos_Rule_Entry{
			name_off = u32le(off),
			name_len = u16le(len(r.name)),
			first_id = u16le(r.id),
		})
		if int(r.id) < len(m.pos_classes) {
			m.pos_classes[r.id] |= u64(1) << u64(idx)
		}
	}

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

@(private = "file")
Eval_Test_Adapter_Mode :: enum {
	All_Pass,
	Fail_All,
	LE1_Broken_Correct_And_Doc2k,
	Zero_Emoji_Finding,
}

@(private = "file")
Eval_Test_Model :: struct {
	mode:  Eval_Test_Adapter_Mode,
	calls: int,
}

@(private = "file")
eval_test_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name = "eval-test",
		info = proc(h: model.Handle) -> model.Info {
			_ = h
			return model.Info{name = "eval-test", max_tokens = 256, backend = "fake", rank_deadline_ms = 60}
		},
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = cancel
			m := (^Eval_Test_Model)(h)
			m.calls += 1
			switch m.mode {
			case .Fail_All:
				return .Failed
			case .LE1_Broken_Correct_And_Doc2k:
				if r.deadline._nsec != 0 {
					return .Deadline
				}
				// Recognize planted targets (機械->機会, 箸->橋), fail correct-only rows.
				is_planted := false
				for c in r.candidates {
					if strings.contains(c, "機会") || strings.contains(c, "橋") {
						is_planted = true
						break
					}
				}
				if !is_planted {
					return .Failed
				}
				if len(r.candidates) > 0 && strings.contains(r.candidates[0], "橋") {
					// Correct sentence already has 橋 -> fail it like LE1!
					return .Failed
				}
				for i in 0 ..< len(r.candidates) {
					lp := f32(-10.0)
					if i > 0 && (strings.contains(r.candidates[i], "機会") || strings.contains(r.candidates[i], "橋")) {
						lp = -3.0
					}
					out[i] = model.Score{log_prob = lp, diverge_at = -1}
				}
				return .Done
			case .Zero_Emoji_Finding:
				is_emoji := len(r.candidates) > 0 && strings.contains(r.candidates[0], "😀")
				for i in 0 ..< len(r.candidates) {
					lp := f32(-10.0)
					if !is_emoji && i > 0 && (strings.contains(r.candidates[i], "機会") || strings.contains(r.candidates[i], "橋")) {
						lp = -3.0
					}
					out[i] = model.Score{log_prob = lp, diverge_at = -1}
				}
				return .Done
			case .All_Pass:
				for i in 0 ..< len(r.candidates) {
					lp := f32(-10.0)
					if i > 0 && (strings.contains(r.candidates[i], "機会") || strings.contains(r.candidates[i], "橋")) {
						if len(r.candidates[0]) == 0 || (!strings.contains(r.candidates[0], "機会") && !strings.contains(r.candidates[0], "橋")) {
							lp = -3.0
						}
					}
					out[i] = model.Score{log_prob = lp, diverge_at = -1}
				}
				return .Done
			}
			return .Failed
		},
	}
}

@(test)
test_le1_failing_adapter_and_empty_emoji_fail_eval_check :: proc(t: ^testing.T) {
	md := build_eval_mock_dict()
	defer mock_dict_destroy(&md)

	c_rows := []Correct_Row{
		{id = "c1", text = "橋を渡る。", chars = 5, is_test = false},
		{id = "c2", text = "橋を渡る。", chars = 5, is_test = true},
	}
	pe0 := make([dynamic]Planted_Error)
	defer delete(pe0)
	append(&pe0, Planted_Error{rune_start = 0, byte_start = 0, byte_end = 6, original = "機械", expected = "機会"})
	pe1 := make([dynamic]Planted_Error)
	defer delete(pe1)
	append(&pe1, Planted_Error{rune_start = 0, byte_start = 0, byte_end = 3, original = "箸", expected = "橋"})
	p_rows := []Planted_Row{
		{id = "p1", text = "機械を逃した。", is_test = false, errors = pe0},
		{id = "p2", text = "箸を渡る。", is_test = true, errors = pe1},
	}
	adp := eval_test_adapter()
	thr := correct.default_thresholds()

	// 1. Adapter that fails EVERY batch must exit with error (code != 0) and fail completeness, doc2k, and emoji.
	m_fail := Eval_Test_Model{mode = .Fail_All}
	s_fail := evaluate_check_all(md.view, adp, model.Handle(&m_fail), c_rows, p_rows, thr, false)
	testing.expect(t, !s_fail.all_gates_pass, "all-failing adapter must fail all_gates_pass")
	testing.expect(t, !s_fail.gate_completeness, "all-failing adapter must fail completeness")
	testing.expect(t, !s_fail.doc2k_ok, "all-failing adapter must fail doc2k_ok")
	testing.expect(t, !s_fail.emoji_ok, "all-failing adapter must fail emoji_ok")
	testing.expect(t, s_fail.cs.batches_failed > 0, "expected failed batches on correct set")
	testing.expect(t, s_fail.ps.batches_failed > 0, "expected failed batches on planted set")
	exit_fail := run_check_eval_with_adapter(md.view, adp, model.Handle(&m_fail), "mock", c_rows, p_rows, "", thr, false, false, false)
	testing.expect(t, exit_fail != 0, "eval:check must exit non-zero when adapter fails every batch")

	// 2. LE1 broken adapter: fails every correct-text batch and times out doc2k, yet passes planted!
	m_le1 := Eval_Test_Model{mode = .LE1_Broken_Correct_And_Doc2k}
	s_le1 := evaluate_check_all(md.view, adp, model.Handle(&m_le1), c_rows, p_rows, thr, false)
	testing.expect(t, !s_le1.all_gates_pass, "LE1 broken adapter must fail all_gates_pass")
	testing.expect(t, !s_le1.gate_correct_complete, "LE1 broken adapter must fail correct completeness")
	testing.expect(t, !s_le1.doc2k_ok, "LE1 timed-out doc2k must fail doc2k_ok")

	// 3. Adapter that succeeds everywhere EXCEPT produces 0 findings on emoji case must fail emoji_ok.
	m_emo := Eval_Test_Model{mode = .Zero_Emoji_Finding}
	s_emo := evaluate_check_all(md.view, adp, model.Handle(&m_emo), c_rows, p_rows, thr, false)
	testing.expect(t, !s_emo.emoji_ok, "emoji case with 0 findings must fail emoji_ok")
	testing.expect_value(t, s_emo.emoji_findings, 0)
	testing.expect(t, !s_emo.all_gates_pass, "emoji case with 0 findings must fail all_gates_pass")

	// 4. Incomplete corpus (canonical_corpus = true on tiny set) must fail completeness.
	m_canon := Eval_Test_Model{mode = .All_Pass}
	s_canon := evaluate_check_all(md.view, adp, model.Handle(&m_canon), c_rows, p_rows, thr, false, true)
	testing.expect(t, !s_canon.gate_completeness, "truncated corpus must fail canonical completeness")
	testing.expect(t, !s_canon.all_gates_pass, "truncated corpus must fail all_gates_pass")

	// 5. Succeeding control adapter with complete split passes all gates and returns exit code 0.
	m_ok := Eval_Test_Model{mode = .All_Pass}
	s_ok := evaluate_check_all(md.view, adp, model.Handle(&m_ok), c_rows, p_rows, thr, false, false)
	testing.expect(t, s_ok.gate_completeness, "control adapter must pass completeness")
	testing.expect(t, s_ok.doc2k_ok, "control adapter must pass doc2k_ok")
	testing.expect(t, s_ok.no_model_ok, "control adapter must pass no_model_ok")
	testing.expect(t, s_ok.over_token_ok, "control adapter must pass over_token_ok")
	testing.expect(t, s_ok.emoji_ok, "control adapter must pass emoji_ok")
	testing.expect(t, s_ok.emoji_findings >= 1, "control adapter must produce emoji finding")
	testing.expect(t, s_ok.all_gates_pass, "control adapter must pass all gates")
	exit_ok := run_check_eval_with_adapter(md.view, adp, model.Handle(&m_ok), "mock", c_rows, p_rows, "", thr, false, false, false)
	testing.expect_value(t, exit_ok, 0)
}

@(test)
test_le14_grouped_sweep_matches_and_counts_preparations :: proc(t: ^testing.T) {
	md := build_eval_mock_dict()
	defer mock_dict_destroy(&md)

	c_rows := []Correct_Row{
		{id = "c_tune_1", text = "橋を渡る。", chars = 5, is_test = false},
		{id = "c_tune_2", text = "貴重な機会を逃さない。", chars = 11, is_test = false},
		{id = "c_test_1", text = "橋を渡る。", chars = 5, is_test = true},
	}
	pe0 := make([dynamic]Planted_Error)
	defer delete(pe0)
	append(&pe0, Planted_Error{rune_start = 0, byte_start = 0, byte_end = 6, original = "機械", expected = "機会"})
	pe1 := make([dynamic]Planted_Error)
	defer delete(pe1)
	append(&pe1, Planted_Error{rune_start = 0, byte_start = 0, byte_end = 3, original = "箸", expected = "橋"})
	p_rows := []Planted_Row{
		{id = "p_tune_1", text = "機械を逃した。", is_test = false, errors = pe0},
		{id = "p_test_1", text = "箸を渡る。", is_test = true, errors = pe1},
	}

	adp := eval_test_adapter()
	m := Eval_Test_Model{mode = .All_Pass}
	cells, row_preps, all_complete := run_sweep_eval(
		md.view,
		adp,
		model.Handle(&m),
		c_rows,
		p_rows,
		DEFAULT_SWEEP_POINTS[:],
	)
	defer delete(cells)

	// 3 tune rows (2 correct + 1 planted), 2 distinct prep groups (pure_hira=true and pure_hira=false)
	// => grouped sweep must prepare 2 * 3 = 6 rows (NOT 16 * 3 = 48 rows!).
	testing.expect(t, all_complete, "sweep should complete")
	testing.expect_value(t, len(cells), len(DEFAULT_SWEEP_POINTS))
	testing.expect_value(t, row_preps, 2 * 3)

	// Compare EVERY cell against direct ungrouped evaluation and verify test rows were never evaluated.
	for cell, idx in cells {
		pt := DEFAULT_SWEEP_POINTS[idx]
		thr := correct.default_thresholds()
		thr.dict_weight = pt.dict_w
		thr.check_pure_hiragana = pt.pure_hira
		thr.suggest_gain = pt.suggest
		thr.auto_gain = pt.auto_g
		thr.auto_dict_limit = pt.auto_dict
		thr.name_margin = pt.name_margin

		m_dir := Eval_Test_Model{mode = .All_Pass}
		cs_dir := evaluate_correct_set(md.view, adp, model.Handle(&m_dir), c_rows, thr, true, false)
		ps_dir := evaluate_planted_set(md.view, adp, model.Handle(&m_dir), p_rows, thr, true, false)

		testing.expect(t, cell.complete, "cell should be complete")
		testing.expect_value(t, cell.correct_stats.test_rows, 0)
		testing.expect_value(t, cell.planted_stats.test_rows, 0)
		testing.expect_value(t, cell.correct_stats, cs_dir)
		testing.expect_value(t, cell.planted_stats, ps_dir)
	}

	// Verify incomplete scoring invalidates ALL dependent sweep points and fails sweep exit code.
	m_fail := Eval_Test_Model{mode = .Fail_All}
	f_cells, _, f_complete := run_sweep_eval(md.view, adp, model.Handle(&m_fail), c_rows, p_rows, DEFAULT_SWEEP_POINTS[:])
	defer delete(f_cells)
	testing.expect(t, !f_complete, "sweep with failing adapter must not be complete")
	for fc in f_cells {
		testing.expect(t, !fc.complete, "every dependent point must be invalidated on failed group")
	}
	exit_sweep_fail := run_check_eval_with_adapter(md.view, adp, model.Handle(&m_fail), "mock", c_rows, p_rows, "", correct.default_thresholds(), true, false, false)
	testing.expect(t, exit_sweep_fail != 0, "tune sweep must exit non-zero when scoring is incomplete")
}

#+test
package correct

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/text"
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
build_mock_dict :: proc(pos_count: u32, entries: []Mock_Entry) -> Mock_Dict {
	// POS IDs: 0=BOS/EOS, 1=Unknown, 2=Number, 3=Noun, 4=FirstName, 5=Particle
	m := Mock_Dict{}
	append(&m.key_offsets, 0)
	append(&m.key_tokens, 0)
	append(&m.value_offsets, 0)

	// Collect unique values.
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

	// Collect unique keys in order.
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

	// Populate keys and tokens grouped by key, sorted by cost.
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

	// Build key hash table.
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

	// Build value hash table.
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

	// Build reverse index: value -> token indices.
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

	// Connections, penalties, segmenter bits, POS rules.
	pos_sq := int(pos_count * pos_count)
	m.connections = make([]i16, pos_sq)
	m.segmenter_bits = make([]u8, (pos_sq + 7) / 8)
	m.penalties = make([]u16, int(pos_count) * 2)
	m.pos_classes = make([]u64, int(pos_count))

	rules := [3]struct {
		name: string,
		id:   u16,
	}{
		{"Unknown", 1},
		{"Number", 2},
		{"FirstName", 4},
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
Test_Model :: struct {
	max_tokens:     int,
	calls:          int,
	fail_on_call:   int, // 1-based; 0 = never fail
	nan_on_call:    int, // 1-based; 0 = never NaN
	boost_subs:     []struct {
		needle: string,
		delta:  f32,
	},
	last_readings:  [dynamic]string,
}

@(private = "file")
test_model_info :: proc(h: model.Handle) -> model.Info {
	tm := (^Test_Model)(h)
	return model.Info{
		name             = "test-correct",
		max_tokens       = tm.max_tokens,
		backend          = "fake",
		rank_deadline_ms = 60,
	}
}

@(private = "file")
test_model_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = cancel
	tm := (^Test_Model)(h)
	tm.calls += 1
	if tm.last_readings != nil {
		cl, _ := strings.clone(r.reading)
		append(&tm.last_readings, cl)
	}
	if tm.fail_on_call > 0 && tm.calls == tm.fail_on_call {
		return .Failed
	}
	for i in 0 ..< len(r.candidates) {
		lp := f32(-10.0)
		for b in tm.boost_subs {
			if strings.contains(r.candidates[i], b.needle) {
				lp += b.delta
			}
		}
		if lp > 0 {
			lp = 0
		}
		if tm.nan_on_call > 0 && tm.calls == tm.nan_on_call && i == 0 {
			lp = math.nan_f32()
		}
		out[i] = model.Score{log_prob = lp, diverge_at = -1}
	}
	return .Done
}

@(private = "file")
make_test_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name  = "test-correct",
		info  = test_model_info,
		score = test_model_score,
	}
}

@(test)
test_reading_recovery_and_multiple_findings :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4200},
		{"きかい", "奇怪", 3, 3, 6000},
		{"を", "を", 5, 5, 1000},
		{"のがす", "逃す", 3, 3, 3500},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4100},
		{"はし", "端", 3, 3, 4500},
		{"わたる", "渡る", 3, 3, 3500},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.5}, // +6.5 nats -> gain = 32500 - 1400 = 31100 >= 30000 -> eligible (dict delta = 200 <= 1000)
		{"奇怪", 2.5}, // weaker alternative on same segment
		{"橋", 4.0},   // +4.0 nats -> gain = 20000 - 700 = 19300 >= 17500 -> suggested, not eligible (< 30000)
	}
	tm := Test_Model{
		max_tokens    = 256,
		boost_subs    = boosts,
		last_readings = make([dynamic]string),
	}
	defer {
		for s in tm.last_readings do delete(s)
		delete(tm.last_readings)
	}

	sel := "機械を逃す。箸を渡る。"
	chk: Checker
	err := checker_init(&chk, md.view, sel, "", "", true, 256)
	defer checker_destroy(&chk)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, chk.stats.parts_total, u16(2))
	// Lazy sentence-by-sentence: before first next_batch, no part has been analysed yet.
	testing.expect(t, !chk.has_active_part, "should not analyse any sentence until next_batch")

	adp := make_test_adapter()
	scores: [model.MAX_CANDIDATES]model.Score

	// Step batch 0 (sentence 0 only).
	b0, ok0 := next_batch(&chk)
	testing.expect(t, ok0, "expected batch 0")
	testing.expect_value(t, b0.part_idx, u16(0))
	testing.expect_value(t, b0.last_of_part, true)
	testing.expect_value(t, b0.reading, "きかいをのがす。")
	testing.expect_value(t, b0.candidates[0], "機械を逃す。")
	testing.expect_value(t, chk.next_part_idx, 1) // sentence 1 not analysed yet!
	req0 := batch_request(b0, time.Tick{})
	st0 := adp.score(model.Handle(&tm), req0, nil, scores[:b0.cand_count])
	pf0, af0 := apply_batch_result(&chk, st0, scores[:b0.cand_count])
	testing.expect(t, pf0 && !af0, "part 0 finished, part 1 remains")

	// Step batch 1 (sentence 1).
	b1, ok1 := next_batch(&chk)
	testing.expect(t, ok1, "expected batch 1")
	testing.expect_value(t, b1.part_idx, u16(1))
	testing.expect_value(t, b1.reading, "はしをわたる。")
	testing.expect_value(t, b1.candidates[0], "箸を渡る。")
	testing.expect_value(t, b1.left, "機械を逃す。")
	req1 := batch_request(b1, time.Tick{})
	st1 := adp.score(model.Handle(&tm), req1, nil, scores[:b1.cand_count])
	pf1, af1 := apply_batch_result(&chk, st1, scores[:b1.cand_count])
	testing.expect(t, pf1 && af1, "all parts finished")

	_, ok2 := next_batch(&chk)
	testing.expect(t, !ok2, "no more batches")

	flist, ferr := findings(&chk)
	defer free_findings(flist)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, len(flist), 2)

	// Finding 0: 機械 -> 機会 (eligible).
	testing.expect_value(t, flist[0].original, "機械")
	testing.expect_value(t, flist[0].reading, "きかい")
	testing.expect_value(t, flist[0].proposal, "機会")
	testing.expect_value(t, flist[0].eligible, true)
	testing.expect(t, len(flist[0].alternatives) == 2, "expected 2 scored alternatives for 機械")
	testing.expect_value(t, flist[0].alternatives[0].surface, "機会")
	testing.expect_value(t, flist[0].alternatives[1].surface, "奇怪")

	// Finding 1: 箸 -> 橋 (suggested, not auto-eligible).
	testing.expect_value(t, flist[1].original, "箸")
	testing.expect_value(t, flist[1].reading, "はし")
	testing.expect_value(t, flist[1].proposal, "橋")
	testing.expect_value(t, flist[1].eligible, false)
	testing.expect(t, flist[0].byte_end <= flist[1].byte_start, "findings must be non-overlapping and in text order")
}

@(test)
test_no_model_and_empty_dict :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	// Without a model: run_sync reports .No_Model and offers nothing.
	res, err := run_sync(md.view, model.Adapter{}, nil, "機械。")
	defer free_result(&res)
	testing.expect_value(t, err, Error.No_Model)
	testing.expect_value(t, res.stats.no_model, true)
	testing.expect_value(t, len(res.findings), 0)
	msg, merr := status_message(res.stats, len(res.findings))
	defer delete(msg)
	testing.expect_value(t, merr, runtime.Allocator_Error.None)
	testing.expect(t, strings.contains(msg, "No model"), "status message must explain no model")

	// Empty dictfile.View must fail safely with .Bad_Dict.
	tm := Test_Model{max_tokens = 256}
	res2, err2 := run_sync(dictfile.View{}, make_test_adapter(), model.Handle(&tm), "機械。")
	defer free_result(&res2)
	testing.expect_value(t, err2, Error.Bad_Dict)
	testing.expect_value(t, len(res2.findings), 0)
}

@(test)
test_failed_batch_and_nan_scores :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4000},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4000},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.0},
		{"橋", 6.0},
	}

	// Batch 1 fails (.Failed); batch 2 succeeds.
	tm := Test_Model{max_tokens = 256, fail_on_call = 1, boost_subs = boosts}
	res, err := run_sync(md.view, make_test_adapter(), model.Handle(&tm), "機械。箸。", "", "", default_thresholds(), false)
	defer free_result(&res)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.stats.batches_failed, u32(1))
	testing.expect_value(t, res.stats.batches_done, u32(1))
	testing.expect_value(t, len(res.findings), 1)
	testing.expect_value(t, res.findings[0].proposal, "橋")

	// Batch 1 returns NaN log_prob -> quantized rejection -> counted as failed batch.
	tm2 := Test_Model{max_tokens = 256, nan_on_call = 1, boost_subs = boosts}
	res2, err2 := run_sync(md.view, make_test_adapter(), model.Handle(&tm2), "機械。箸。", "", "", default_thresholds(), false)
	defer free_result(&res2)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, res2.stats.batches_failed, u32(1))
	testing.expect_value(t, res2.stats.batches_done, u32(1))
	testing.expect_value(t, len(res2.findings), 1)
	testing.expect_value(t, res2.findings[0].proposal, "橋")
}

@(test)
test_sentence_over_token_limit :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4000},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4000},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	// Sentence 1: 10 repetitions of 機械 + 。 = 21 runes (reading 31 runes => 31+21+3 = 55 > 32).
	// Sentence 2: 箸。 = 2 runes (reading 3 runes => 3+2+3 = 8 <= 32).
	sel := "機械機械機械機械機械機械機械機械機械機械。箸。"
	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.0},
		{"橋", 6.0},
	}
	tm := Test_Model{max_tokens = 32, boost_subs = boosts}
	res, err := run_sync(md.view, make_test_adapter(), model.Handle(&tm), sel, "", "", default_thresholds(), false)
	defer free_result(&res)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.stats.parts_total, u16(2))
	testing.expect_value(t, res.stats.parts_skipped_tokens, u16(1))
	testing.expect_value(t, res.stats.parts_checked, u16(1))
	testing.expect_value(t, tm.calls, 1) // skipped sentence never invoked model
	testing.expect_value(t, len(res.findings), 1)
	testing.expect_value(t, res.findings[0].proposal, "橋")
}

@(test)
test_more_than_32_batches_capped :: proc(t: ^testing.T) {
	// 1-char kanji "木" with 4 alternatives -> 130 segments * 4 alts = 520 alts -> 35 batches -> capped at 32 (480 alts, 40 dropped).
	entries := []Mock_Entry{
		{"き", "木", 3, 3, 4000},
		{"き", "気", 3, 3, 4100},
		{"き", "記", 3, 3, 4200},
		{"き", "機", 3, 3, 4300},
		{"き", "期", 3, 3, 4400},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	for _ in 0 ..< 130 {
		strings.write_string(&sb, "木")
	}
	sel := strings.to_string(sb)

	tm := Test_Model{max_tokens = 1024}
	chk: Checker
	err := checker_init(&chk, md.view, sel, "", "", true, 1024)
	defer checker_destroy(&chk)
	testing.expect_value(t, err, Error.None)

	adp := make_test_adapter()
	scores: [model.MAX_CANDIDATES]model.Score
	batch_count := 0
	last_seen := false
	for {
		b, ok := next_batch(&chk)
		if !ok do break
		batch_count += 1
		if b.last_of_part {
			last_seen = true
			testing.expect_value(t, b.in_part_idx, u8(MAX_BATCHES_PER_PART - 1))
		}
		req := batch_request(b, time.Tick{})
		st := adp.score(model.Handle(&tm), req, nil, scores[:b.cand_count])
		apply_batch_result(&chk, st, scores[:b.cand_count])
	}

	testing.expect_value(t, batch_count, MAX_BATCHES_PER_PART)
	testing.expect(t, last_seen, "last_of_part must fire on batch 32")
	testing.expect_value(t, chk.stats.batches_built, u32(MAX_BATCHES_PER_PART))
	testing.expect_value(t, chk.stats.batches_done, u32(MAX_BATCHES_PER_PART))
	testing.expect_value(t, chk.stats.alts_dropped_cap, u32(520 - MAX_BATCHES_PER_PART * MAX_ALTS_PER_BATCH))
}

@(test)
test_emoji_and_non_bmp_utf16_offsets :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"を", "を", 5, 5, 1000},
		{"のがす", "逃す", 3, 3, 3500},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	// U+1F600 (😀, 4 UTF-8 bytes, 2 UTF-16 units), U+1F389 (🎉, 4 UTF-8 bytes, 2 UTF-16 units),
	// U+2000B (𠀋, non-BMP CJK Ext B, 4 UTF-8 bytes, 2 UTF-16 units).
	sel := "😀🎉機械を逃す𠀋。"
	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.0},
	}
	tm := Test_Model{max_tokens = 256, boost_subs = boosts}
	res, err := run_sync(md.view, make_test_adapter(), model.Handle(&tm), sel, "", "", default_thresholds(), false)
	defer free_result(&res)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(res.findings), 1)

	f := res.findings[0]
	testing.expect_value(t, f.original, "機械")
	testing.expect_value(t, f.proposal, "機会")
	testing.expect_value(t, sel[f.byte_start:f.byte_end], "機械")
	testing.expect_value(t, f.byte_start, u32(8))  // 4 + 4 bytes for 😀🎉
	testing.expect_value(t, f.byte_end, u32(14))   // + 6 bytes for 機械
	testing.expect_value(t, f.utf16_start, u32(4)) // 2 + 2 UTF-16 units for 😀🎉
	testing.expect_value(t, f.utf16_len, u32(2))   // 2 UTF-16 units for 機械
	testing.expect_value(t, f.utf16_start, text.utf16_of_byte(transmute([]u8)sel, f.byte_start))
	testing.expect(t, res.stats.skipped_chars >= 3, "emoji and non-BMP chars must be counted as skipped")
}

@(test)
test_2000_char_selection_and_top32_cap :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4000},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4000},
		{"を", "を", 5, 5, 1000},
		{"のがす", "逃す", 3, 3, 3500},
		{"わたる", "渡る", 3, 3, 3500},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	// Build an exact 2,000-rune multi-sentence text: 200 sentences of 10 runes each ("機械を逃す。箸を渡る" = 10 runes, wait: "機械を逃す。" is 6 runes; "機械を逃す。箸渡る。" is 10 runes).
	// Use 200 sentences of "機械を逃す箸を渡る。" (10 runes each => 2,000 runes, 400 planted errors -> capped to top 32).
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	for _ in 0 ..< 200 {
		strings.write_string(&sb, "機械を逃す箸を渡る。")
	}
	sel := strings.to_string(sb)
	testing.expect_value(t, utf8.rune_count_in_string(sel), MAX_SELECTION_RUNES)

	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.0},
		{"橋", 4.0},
	}
	tm := Test_Model{max_tokens = 256, boost_subs = boosts}
	res, err := run_sync(md.view, make_test_adapter(), model.Handle(&tm), sel, "", "", default_thresholds(), false)
	defer free_result(&res)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.stats.parts_total, u16(200))
	testing.expect_value(t, res.stats.parts_checked, u16(200))
	testing.expect_value(t, len(res.findings), MAX_FINDINGS)

	// Top-32 must pick the higher-gain "機会" findings over "橋" and present them in ascending text order.
	for i in 0 ..< len(res.findings) {
		testing.expect_value(t, res.findings[i].proposal, "機会")
		if i > 0 {
			testing.expect(t, res.findings[i - 1].byte_end <= res.findings[i].byte_start, "must be sorted in text order")
		}
	}

	// 2,001 runes must be rejected with .Text_Too_Long.
	strings.write_string(&sb, "。")
	sel_over := strings.to_string(sb)
	testing.expect_value(t, utf8.rune_count_in_string(sel_over), MAX_SELECTION_RUNES + 1)
	res_over, err_over := run_sync(md.view, make_test_adapter(), model.Handle(&tm), sel_over, "", "", default_thresholds(), false)
	defer free_result(&res_over)
	testing.expect_value(t, err_over, Error.Text_Too_Long)
}

@(test)
test_cut_and_auto_eligibility_and_name_margin :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 5500}, // dict_cost_delta = 1500 (> 1000 auto_dict_limit, <= 3000 alt_cost_limit)
		{"たろう", "太郎", 4, 4, 4000}, // FirstName (proper noun)
		{"たろう", "多郎", 4, 4, 4000},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 8.5}, // gain = 10*4250 - 7*1500 = 32000 >= 30000, but dict delta 1500 > 1000 => NOT eligible!
		{"多郎", 4.0}, // gain = 20000; with name_margin = 15000, eff_gain = 5000 < 17500 => suppressed!
	}

	// 1. Cut after part 0 of 2 preserves part 0 finding and reports "1 of 2 parts checked".
	tm := Test_Model{max_tokens = 256, boost_subs = boosts}
	thr := default_thresholds()
	chk: Checker
	err := checker_init(&chk, md.view, "機械。太郎。", "", "", true, 256, thr)
	defer checker_destroy(&chk)
	testing.expect_value(t, err, Error.None)

	adp := make_test_adapter()
	scores: [model.MAX_CANDIDATES]model.Score
	b0, ok0 := next_batch(&chk)
	testing.expect(t, ok0, "expected batch 0")
	req0 := batch_request(b0, time.Tick{})
	st0 := adp.score(model.Handle(&tm), req0, nil, scores[:b0.cand_count])
	apply_batch_result(&chk, st0, scores[:b0.cand_count])
	cut(&chk)

	_, ok_after := next_batch(&chk)
	testing.expect(t, !ok_after, "no batches after cut")

	flist, ferr := findings(&chk)
	defer free_findings(flist)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, len(flist), 1)
	testing.expect_value(t, flist[0].proposal, "機会")
	testing.expect_value(t, flist[0].eligible, false) // dict_cost_delta 1500 > 1000 prevents auto-correction

	msg, merr := status_message(chk.stats, len(flist))
	defer delete(msg)
	testing.expect_value(t, merr, runtime.Allocator_Error.None)
	testing.expect(t, strings.contains(msg, "1 of 2 parts checked"), "cut status should report checked parts")

	// 2. Without cut, proper noun "太郎" is protected by name_margin=10000.
	tm2 := Test_Model{max_tokens = 256, boost_subs = boosts}
	res2, err2 := run_sync(md.view, adp, model.Handle(&tm2), "太郎。", "", "", thr, false)
	defer free_result(&res2)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, len(res2.findings), 0)
}

@(test)
test_lt13_failed_cancelled_late_batches_incomplete :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"きかい", "器械", 3, 3, 4200},
		{"きかい", "奇怪", 3, 3, 4300},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4100},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	// 1. Single part with .Deadline, .Cancelled, .Failed: must NOT be counted as checked,
	//    and status_message must report incomplete (not "No findings (0 skipped characters)").
	for st_kind in ([3]model.Status{.Deadline, .Cancelled, .Failed}) {
		Status_Model :: struct {
			status: model.Status,
		}
		sm := Status_Model{status = st_kind}
		adp := model.Adapter{
			name = "status-fail",
			info = proc(h: model.Handle) -> model.Info {
				_ = h
				return model.Info{name = "status-fail", max_tokens = 256, backend = "fake", rank_deadline_ms = 60}
			},
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = r
				_ = cancel
				_ = out
				return (^Status_Model)(h).status
			},
		}
		res, err := run_sync(md.view, adp, model.Handle(&sm), "機械", "", "", default_thresholds(), false)
		defer free_result(&res)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, res.stats.parts_total, u16(1))
		testing.expect_value(t, res.stats.parts_checked, u16(0))
		testing.expect_value(t, res.stats.parts_partial, u16(0))
		testing.expect_value(t, res.stats.parts_failed, u16(1))
		testing.expect_value(t, res.stats.batches_done, u32(0))
		testing.expect_value(t, res.stats.batches_failed, u32(1))
		testing.expect(t, check_is_incomplete(res.stats), "check_is_incomplete must be true")
		msg, merr := status_message(res.stats, len(res.findings))
		defer delete(msg)
		testing.expect_value(t, merr, runtime.Allocator_Error.None)
		testing.expect(t, strings.contains(strings.to_lower(msg, context.temp_allocator), "incomplete"), "status must report incomplete on failed/cancelled/deadline batch")
		testing.expect(t, !strings.has_prefix(msg, "No findings ("), "failed check must not report clean No findings")
	}

	// 2. Mixed-success multi-batch sentence (1 part, 2 batches: batch 0 succeeds, batch 1 fails).
	//    6 occurrences of 機械 -> 6 * 3 = 18 alternatives -> 2 batches (15 + 3).
	sel := "機械機械機械機械機械機械"
	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.0},
	}
	tm := Test_Model{max_tokens = 256, fail_on_call = 2, boost_subs = boosts}
	res_mix, err_mix := run_sync(md.view, make_test_adapter(), model.Handle(&tm), sel, "", "", default_thresholds(), false)
	defer free_result(&res_mix)
	testing.expect_value(t, err_mix, Error.None)
	testing.expect_value(t, res_mix.stats.parts_total, u16(1))
	testing.expect_value(t, res_mix.stats.parts_checked, u16(0))
	testing.expect_value(t, res_mix.stats.parts_partial, u16(1))
	testing.expect_value(t, res_mix.stats.parts_failed, u16(0))
	testing.expect_value(t, res_mix.stats.batches_done, u32(1))
	testing.expect_value(t, res_mix.stats.batches_failed, u32(1))
	testing.expect(t, check_is_incomplete(res_mix.stats), "mixed-success check must be incomplete")
	testing.expect(t, len(res_mix.findings) >= 1, "findings from succeeded batch must stay")
	msg_mix, _ := status_message(res_mix.stats, len(res_mix.findings))
	defer delete(msg_mix)
	testing.expect(t, strings.contains(strings.to_lower(msg_mix, context.temp_allocator), "incomplete"), "mixed-success part status must say incomplete")
}

@(test)
test_lt14_exact_token_budget_bmp_emoji_and_boundaries :: proc(t: ^testing.T) {
	// Synthetic variable-width tokenizer model:
	//   '☃' (U+2603, BMP) = 2 tokens; '😀' (U+1F600, non-BMP) = 1 token; all other runes = 1 token;
	//   compulsory prompt markers (EE00 + EE01) = 6 tokens.
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"ながい", "長", 3, 3, 4000},
		{"ながい", "長い長い", 3, 3, 4100}, // replacement is +3 tokens longer than original!
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	Var_Tok_Model :: struct {
		max_tokens: int,
		calls:      int,
	}
	count_var_toks :: proc(s: string) -> int {
		n := 0
		for r in s {
			if r == '☃' {
				n += 2
			} else {
				n += 1
			}
		}
		return n
	}
	var_fits_req :: proc(max_tokens: int, r: model.Request) -> bool {
		prompt_min := 6 + count_var_toks(r.reading)
		max_c := 0
		for c in r.candidates {
			cn := count_var_toks(c)
			if cn > max_c do max_c = cn
		}
		return prompt_min + max_c <= max_tokens
	}
	vtm := Var_Tok_Model{max_tokens = 256}
	vadp := model.Adapter{
		name = "var-tok",
		info = proc(h: model.Handle) -> model.Info {
			return model.Info{name = "var-tok", max_tokens = (^Var_Tok_Model)(h).max_tokens, backend = "fake", rank_deadline_ms = 60}
		},
		fits = proc(h: model.Handle, r: model.Request) -> bool {
			return var_fits_req((^Var_Tok_Model)(h).max_tokens, r)
		},
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = cancel
			m := (^Var_Tok_Model)(h)
			m.calls += 1
			if !var_fits_req(m.max_tokens, r) {
				return .Failed
			}
			for i in 0 ..< len(r.candidates) {
				lp := f32(-10.0)
				if strings.contains(r.candidates[i], "機会") {
					lp = -4.0
				}
				out[i] = model.Score{log_prob = lp, diverge_at = -1}
			}
			return .Done
		},
	}

	// Case A: 70 copies of BMP '☃' (2 tokens each) + 機械 (reading きかい = 3 toks, cand 機械 = 2 toks)
	//   prompt_min = 6 + 140 + 3 = 149; cand = 140 + 2 = 142; total = 291 > 256 -> MUST skip as unchecked, 0 score calls!
	sb_bmp: strings.Builder
	strings.builder_init(&sb_bmp)
	defer strings.builder_destroy(&sb_bmp)
	for _ in 0 ..< 70 {
		strings.write_string(&sb_bmp, "☃")
	}
	strings.write_string(&sb_bmp, "機械")
	res_bmp, err_bmp := run_sync(md.view, vadp, model.Handle(&vtm), strings.to_string(sb_bmp), "", "", default_thresholds(), false)
	defer free_result(&res_bmp)
	testing.expect_value(t, err_bmp, Error.None)
	testing.expect_value(t, res_bmp.stats.parts_skipped_tokens, u16(1))
	testing.expect_value(t, res_bmp.stats.parts_checked, u16(0))
	testing.expect_value(t, res_bmp.stats.batches_built, u32(0))
	testing.expect_value(t, res_bmp.stats.batches_failed, u32(0))
	testing.expect_value(t, vtm.calls, 0)

	// Case B: 40 copies of non-BMP '😀' (1 token each) + 機械
	//   prompt_min = 6 + 40 + 3 = 49; cand = 40 + 2 = 42; total = 91 <= 256 -> MUST fit and find 機械 -> 機会!
	sb_emo: strings.Builder
	strings.builder_init(&sb_emo)
	defer strings.builder_destroy(&sb_emo)
	for _ in 0 ..< 40 {
		strings.write_string(&sb_emo, "😀")
	}
	strings.write_string(&sb_emo, "機械")
	res_emo, err_emo := run_sync(md.view, vadp, model.Handle(&vtm), strings.to_string(sb_emo), "", "", default_thresholds(), false)
	defer free_result(&res_emo)
	testing.expect_value(t, err_emo, Error.None)
	testing.expect_value(t, res_emo.stats.parts_skipped_tokens, u16(0))
	testing.expect_value(t, res_emo.stats.parts_checked, u16(1))
	testing.expect_value(t, res_emo.stats.batches_done, u32(1))
	testing.expect_value(t, len(res_emo.findings), 1)
	if len(res_emo.findings) == 1 {
		testing.expect_value(t, res_emo.findings[0].proposal, "機会")
	}

	// Case C: Exact 255 / 256 / 257 boundaries using 'a' (1 tok) and '☃' (2 toks) + "機械" (reading 3, cand 2 -> 6+3+2 = 11 base).
	//   With k 'a' (each adds 1 to reading + 1 to cand = +2 tokens):
	//   122 'a' + 機械 -> 11 + 244 = 255 tokens (fits!)
	//   With "長" -> "長い長い" (reading "ながい" = 3, orig "長" = 1, alt "長い長い" = 4 -> base with longest alt = 6 + 3 + 4 = 13):
	//   121 'a' + 長 -> 13 + 242 = 255 tokens (fits!)
	//   121 'a' + 1 '☃' (no, '☃' adds 4) -> instead check 122 'a' + 長:
	//     orig alone: 6 + (122 + 3) + (122 + 1) = 254 <= 256,
	//     longest replacement "長い長い": 6 + (122 + 3) + (122 + 4) = 257 > 256 -> MUST skip!
	vtm.calls = 0
	s255 := strings.concatenate({strings.repeat("a", 122, context.temp_allocator), "機械"}, context.temp_allocator)
	r255, e255 := run_sync(md.view, vadp, model.Handle(&vtm), s255, "", "", default_thresholds(), false)
	defer free_result(&r255)
	testing.expect_value(t, e255, Error.None)
	testing.expect_value(t, r255.stats.parts_checked, u16(1))
	testing.expect_value(t, r255.stats.parts_skipped_tokens, u16(0))
	testing.expect_value(t, vtm.calls, 1)

	// Exact 256: "長" with 121 'a' -> reading 124, longest alt "長い長い" 125 -> 6 + 124 + 125 = 255;
	// add one "き" -> no, use 122 'a' + "長" with max_tokens = 257 -> 257 fits, max_tokens = 256 -> 257 rejected!
	s_rep_long := strings.concatenate({strings.repeat("a", 122, context.temp_allocator), "長"}, context.temp_allocator)
	// Total with replacement "長い長い" = 6 + 125 + 126 = 257 tokens (orig is 254 tokens!).
	vtm.max_tokens = 256
	vtm.calls = 0
	r257, e257 := run_sync(md.view, vadp, model.Handle(&vtm), s_rep_long, "", "", default_thresholds(), false)
	defer free_result(&r257)
	testing.expect_value(t, e257, Error.None)
	testing.expect_value(t, r257.stats.parts_skipped_tokens, u16(1))
	testing.expect_value(t, r257.stats.parts_checked, u16(0))
	testing.expect_value(t, vtm.calls, 0)

	// Exact 256 boundary with max_tokens = 257 (so 257 == max_tokens fits!) and max_tokens = 258 (257 < max_tokens fits!).
	// Even better: exact 256 tokens at max_tokens = 256 using "機械" + 122 'a' + 1 'a' in reading? Use max_tokens = 256:
	// "機械" (2 runes) + "長" (1 rune, reading 3) + 118 'a':
	//   reading = 118 + 3 + 3 = 124, orig = 118 + 2 + 1 = 121, longest alt ("長い長い") = 118 + 2 + 4 = 124 -> 6 + 124 + 124 = 254.
	//   With 119 'a': reading = 125, longest alt = 125 -> 6 + 125 + 125 = 256 EXACTLY!
	s256 := strings.concatenate({strings.repeat("a", 119, context.temp_allocator), "機械長"}, context.temp_allocator)
	vtm.max_tokens = 256
	vtm.calls = 0
	r256, e256 := run_sync(md.view, vadp, model.Handle(&vtm), s256, "", "", default_thresholds(), false)
	defer free_result(&r256)
	testing.expect_value(t, e256, Error.None)
	testing.expect_value(t, r256.stats.parts_skipped_tokens, u16(0))
	testing.expect_value(t, r256.stats.parts_checked, u16(1))
	testing.expect_value(t, vtm.calls, 1)

	// Case D: Async worker Too_Long path via apply_batch_over_budget marks entire sentence skipped (not failed/checked).
	chk_async: Checker
	cerr_a := checker_init(&chk_async, md.view, "機械。機械。", "", "", true, 256)
	defer checker_destroy(&chk_async)
	testing.expect_value(t, cerr_a, Error.None)
	b0, ok0 := next_batch(&chk_async)
	testing.expect(t, ok0 && b0.part_idx == 0, "expected batch 0")
	pf0, af0 := apply_batch_over_budget(&chk_async)
	testing.expect(t, pf0 && !af0, "part 0 skipped over budget, part 1 remains")
	testing.expect_value(t, chk_async.stats.parts_skipped_tokens, u16(1))
	testing.expect_value(t, chk_async.stats.parts_checked, u16(0))
	testing.expect_value(t, chk_async.stats.batches_failed, u32(0))
}

@(test)
test_lt16_linear_utf16_and_left_context_work :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	measure_dots :: proc(v: dictfile.View, count: int) -> (u64, u64, int) {
		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		for _ in 0 ..< count {
			strings.write_string(&sb, "。")
		}
		sel := strings.to_string(sb)
		chk: Checker
		_ = checker_init(&chk, v, sel, "", "", true, 256)
		defer checker_destroy(&chk)
		for {
			_, ok := next_batch(&chk)
			if !ok do break
		}
		return chk.work.utf16_bytes_visited, chk.work.left_ctx_runes_read, len(sel)
	}

	u16_500, lctx_500, bytes_500 := measure_dots(md.view, 500)
	u16_1000, lctx_1000, bytes_1000 := measure_dots(md.view, 1000)
	u16_2000, lctx_2000, bytes_2000 := measure_dots(md.view, 2000)

	// Linear bound: each byte of selection is visited at most twice (once for parts, once for segments),
	// and left context reads at most DEFAULT_CONTEXT_RANGE (80) runes per part.
	testing.expect(t, u16_500 <= u64(bytes_500) * 2, "500 parts UTF-16 work linear")
	testing.expect(t, u16_1000 <= u64(bytes_1000) * 2, "1000 parts UTF-16 work linear")
	testing.expect(t, u16_2000 <= u64(bytes_2000) * 2, "2000 parts UTF-16 work linear")
	testing.expect(t, lctx_500 <= u64(500 * model.DEFAULT_CONTEXT_RANGE), "500 parts left context work linear")
	testing.expect(t, lctx_2000 <= u64(2000 * model.DEFAULT_CONTEXT_RANGE), "2000 parts left context work linear")
	// Scaling check from 1000 -> 2000 parts: linear is <= 2.2x, quadratic is ~4.0x.
	testing.expect(t, u16_1000 > 0 && u16_2000 * 10 <= u16_1000 * 22, "UTF-16 work must scale linearly from 1000 to 2000 parts")
	testing.expect(t, lctx_1000 > 0 && lctx_2000 * 10 <= lctx_1000 * 22, "left context work must scale linearly from 1000 to 2000 parts")

	// Exact parity check against text.utf16_of_byte and forward left-context on mixed BMP,
	// supplementary emoji/CJK Ext B, whitespace, and paragraph boundaries.
	mixed_left := "前段落\n左文脈😀123"
	mixed_sel := "  😀🎉機械。　\n\t𠀋機械！  機械？"
	parts, _, serr := split_sentences(mixed_sel)
	defer delete(parts)
	testing.expect_value(t, serr, Error.None)
	sel_raw := transmute([]u8)mixed_sel
	for p, pi in parts {
		exp_u16_s := text.utf16_of_byte(sel_raw, p.byte_start)
		exp_u16_e := text.utf16_of_byte(sel_raw, p.byte_end)
		testing.expect_value(t, p.utf16_start, exp_u16_s)
		testing.expect_value(t, p.utf16_len, exp_u16_e - exp_u16_s)

		a, aerr := analyse_sentence(md.view, mixed_sel, p, u16(pi), mixed_left, "", default_thresholds())
		defer sentence_analysis_destroy(&a)
		testing.expect_value(t, aerr, Error.None)
		for sg in a.segs {
			exp_s := text.utf16_of_byte(sel_raw, sg.sel_byte_start)
			exp_e := text.utf16_of_byte(sel_raw, sg.sel_byte_end)
			testing.expect_value(t, sg.utf16_start, exp_s)
			testing.expect_value(t, sg.utf16_len, exp_e - exp_s)
		}
		if pi == 0 {
			testing.expect_value(t, a.left_ctx, "左文脈😀123  ")
		} else if pi == 1 {
			testing.expect_value(t, a.left_ctx, "\t")
		}
	}
}

@(test)
test_scored_check_rescore_matches_run_sync :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4200},
		{"きかい", "奇怪", 3, 3, 5500},
		{"はし", "箸", 3, 3, 4000},
		{"はし", "橋", 3, 3, 4100},
		{"たろう", "太郎", 4, 4, 4000},
		{"たろう", "多郎", 4, 4, 4000},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	boosts := []struct {
		needle: string,
		delta:  f32,
	}{
		{"機会", 6.5},
		{"奇怪", 2.5},
		{"橋", 4.0},
		{"多郎", 4.5},
	}
	tm := Test_Model{max_tokens = 256, boost_subs = boosts}
	sel := "機械。箸。太郎。"
	sc, serr := run_sync_scored(md.view, make_test_adapter(), model.Handle(&tm), sel, "", "", default_thresholds(), false)
	defer free_scored_check(&sc)
	testing.expect_value(t, serr, Error.None)

	variants := []Thresholds{
		{10, 0, 3000, 10000, 25000, 1000, 15000, false},
		{10, 0, 3000, 15000, 30000, 1000, 15000, false},
		{10, 7, 3000, 10000, 25000, 1000, 0, false},
		{10, 3, 3000, 12500, 25000, 1000, 15000, false},
	}
	for thr in variants {
		f_rescore, rerr := rescore_findings(&sc, thr)
		defer free_findings(f_rescore)
		testing.expect_value(t, rerr, Error.None)

		tm_direct := Test_Model{max_tokens = 256, boost_subs = boosts}
		r_direct, derr := run_sync(md.view, make_test_adapter(), model.Handle(&tm_direct), sel, "", "", thr, false)
		defer free_result(&r_direct)
		testing.expect_value(t, derr, Error.None)

		testing.expect_value(t, len(f_rescore), len(r_direct.findings))
		for i in 0 ..< min(len(f_rescore), len(r_direct.findings)) {
			a := f_rescore[i]
			b := r_direct.findings[i]
			testing.expect_value(t, a.byte_start, b.byte_start)
			testing.expect_value(t, a.byte_end, b.byte_end)
			testing.expect_value(t, a.original, b.original)
			testing.expect_value(t, a.proposal, b.proposal)
			testing.expect_value(t, a.gain, b.gain)
			testing.expect_value(t, a.eligible, b.eligible)
			testing.expect_value(t, len(a.alternatives), len(b.alternatives))
		}
	}
}

@(test)
test_lm3_run_sync_rejects_late_batch_returning_done :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	// Adapter that ignores its deadline, sleeps past BATCH_DEADLINE_MS (500 ms), and wrongly returns .Done.
	Late_Model :: struct {
		calls: int,
	}
	lm := Late_Model{}
	adp := model.Adapter{
		name = "late-done",
		info = proc(h: model.Handle) -> model.Info {
			_ = h
			return model.Info{name = "late-done", max_tokens = 256, backend = "fake", rank_deadline_ms = 60}
		},
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = cancel
			m := (^Late_Model)(h)
			m.calls += 1
			// Sleep until after req.deadline has passed, then wrongly return .Done.
			for r.deadline._nsec != 0 && time.tick_diff(time.tick_now(), r.deadline) > 0 {
				time.sleep(10 * time.Millisecond)
			}
			time.sleep(10 * time.Millisecond)
			for cand, i in r.candidates {
				out[i] = model.Score{
					log_prob   = -0.2 if strings.contains(cand, "機会") else -6.0,
					diverge_at = -1,
				}
			}
			return .Done
		},
	}

	res, err := run_sync(md.view, adp, model.Handle(&lm), "機械。", "", "", default_thresholds(), true)
	defer free_result(&res)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, lm.calls, 1)
	testing.expect_value(t, res.stats.batches_done, u32(0))
	testing.expect_value(t, res.stats.batches_failed, u32(1))
	testing.expect_value(t, len(res.findings), 0)
}

@(test)
test_s08c_correct_context_range_numeric_and_line :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{"きかい", "機械", 3, 3, 4000},
		{"きかい", "機会", 3, 3, 4100},
		{"。", "。", 5, 5, 500},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)

	left_long := strings.repeat("あ", 70)
	defer delete(left_long)
	right_multi := "前の文です。次の文に続く。\n改行後。"

	// Numeric 20: left capped at 20 runes, right stops at first sentence end.
	cr20, _ := model.context_range_chars(20)
	l20, err1 := build_trimmed_left_context(left_long, "", context.allocator, nil, cr20)
	defer delete(l20)
	testing.expect_value(t, err1, runtime.Allocator_Error.None)
	testing.expect_value(t, utf8.rune_count_in_string(l20), 20)
	r20, err2 := build_trimmed_right_context("", right_multi, context.allocator, cr20)
	defer delete(r20)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	testing.expect_value(t, r20, "前の文です。")

	// Numeric 80: left keeps all 70 runes, right still stops at sentence end.
	cr80, _ := model.context_range_chars(80)
	l80, _ := build_trimmed_left_context(left_long, "", context.allocator, nil, cr80)
	defer delete(l80)
	testing.expect_value(t, utf8.rune_count_in_string(l80), 70)
	r80, _ := build_trimmed_right_context("", right_multi, context.allocator, cr80)
	defer delete(r80)
	testing.expect_value(t, r80, "前の文です。")

	// Line mode: right crosses sentence end up to '\n', and batch_request propagates context_range.
	cr_line := model.context_range_line()
	r_line, _ := build_trimmed_right_context("", right_multi, context.allocator, cr_line)
	defer delete(r_line)
	testing.expect_value(t, r_line, "前の文です。次の文に続く。")

	chk: Checker
	ierr := checker_init(&chk, md.view, "機械。", left_long, right_multi, true, 256, default_thresholds(), context.allocator, nil, nil, false, cr_line)
	defer checker_destroy(&chk)
	testing.expect_value(t, ierr, Error.None)
	b, ok := next_batch(&chk)
	testing.expect(t, ok && b != nil)
	if ok && b != nil {
		req := batch_request(b, time.Tick{})
		testing.expect_value(t, req.context_range, cr_line)
		testing.expect_value(t, utf8.rune_count_in_string(req.left), 70)
		testing.expect_value(t, req.right, "前の文です。次の文に続く。")
	}
}

@(test)
test_u1_ui_status_message_japanese :: proc(t: ^testing.T) {
	// No model
	m_no, e0 := ui_status_message(Check_Stats{no_model = true}, 0)
	defer delete(m_no)
	testing.expect_value(t, e0, runtime.Allocator_Error.None)
	testing.expect_value(t, m_no, "モデルがないため確認できません")

	// Complete with findings (exact owner example)
	m_ok, e1 := ui_status_message(Check_Stats{parts_total = 2, parts_checked = 2}, 1)
	defer delete(m_ok)
	testing.expect_value(t, e1, runtime.Allocator_Error.None)
	testing.expect_value(t, m_ok, "1件の候補（2/2区間を確認）")

	// Complete with 0 findings
	m_zero, e2 := ui_status_message(Check_Stats{parts_total = 2, parts_checked = 2, skipped_chars = 12}, 0)
	defer delete(m_zero)
	testing.expect_value(t, e2, runtime.Allocator_Error.None)
	testing.expect_value(t, m_zero, "修正候補なし（12文字を除外）")

	// Cut early with findings & partial/failed details
	m_cut, e3 := ui_status_message(Check_Stats{cut = true, parts_total = 3, parts_checked = 1, parts_partial = 1}, 2)
	defer delete(m_cut)
	testing.expect_value(t, e3, runtime.Allocator_Error.None)
	testing.expect_value(t, m_cut, "中断: 2件の候補（1/3区間を確認、1区間一部）")

	// Cut early with 0 findings
	m_cut0, e4 := ui_status_message(Check_Stats{cut = true, parts_total = 3, parts_checked = 1}, 0)
	defer delete(m_cut0)
	testing.expect_value(t, e4, runtime.Allocator_Error.None)
	testing.expect_value(t, m_cut0, "確認を中断（1/3区間を確認）")

	// Incomplete (failed batch + over token limit) with 3-digit counts
	m_inc, e5 := ui_status_message(Check_Stats{
		parts_total          = 456,
		parts_checked        = 123,
		parts_partial        = 100,
		batches_failed       = 234,
		parts_skipped_tokens = 111,
	}, 128)
	defer delete(m_inc)
	testing.expect_value(t, e5, runtime.Allocator_Error.None)
	testing.expect_value(t, m_inc, "未完了: 128件の候補（123/456区間を確認、100区間一部、234件失敗、111区間上限超過）")

	// Incomplete with 0 findings
	m_inc0, e6 := ui_status_message(Check_Stats{parts_total = 3, parts_checked = 0, batches_failed = 1}, 0)
	defer delete(m_inc0)
	testing.expect_value(t, e6, runtime.Allocator_Error.None)
	testing.expect_value(t, m_inc0, "未完了: 候補なし（0/3区間を確認、1件失敗）")
}

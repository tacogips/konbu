#+test
package engine

import "core:strings"
import "core:testing"
import "konbu:core/lattice"

@(test)
test_settle_wait_requires_an_offered_compound_and_counter :: proc(t: ^testing.T) {
	nodes := [?]lattice.Node{
		{start = 0, end = 3, lid = 1, rid = 1},
		{start = 3, end = 7, lid = 1, rid = 1},
		{start = 7, end = 9, lid = 2, rid = 2},
	}
	surfaces := [?]u32{0, len("三万"), len("三万二千"), len("三万二千冊")}
	classes := [?]u64{0, 1, 2}
	eng := Engine{numeral_mask = 1, counter_mask = 2}
	eng.dict.pos_classes = classes[:]
	eng.nodes = nodes[:]
	eng.surf_offsets = surfaces[:]
	eng.has_lattice = true
	eng.lattice_epoch = 1
	eng.prev_rune_count = 25

	s := Session{eng = &eng}
	s.comp.reading = eng.prev_rune_count
	display := [?]Session_Segment{
		{start = 0, end = 1, unchanged_count = 1},
		{start = 1, end = 3, unchanged_count = 1, surface = "散漫"},
		{start = 3, end = 7, unchanged_count = 1},
		{start = 7, end = 9, unchanged_count = 1, surface = "冊"},
		{start = 9, end = 25},
	}
	cands := [?]Candidate_Output{{path_len = 3}}
	cands[0].path[1] = 1
	cands[0].path[2] = 2
	// Each variant has the same surface offsets. Keep the final variant for the checks below.
	variants := [?]string{"三万二百株", "八万五十本", "三万二千冊", "三億二千冊", "三兆二千冊"}
	for surface in variants {
		eng.surf_bytes = transmute([]u8)surface
		testing.expectf(t, session_settle_boundary(&s, display[:], cands[:], 1) == 0,
			"an offered %s should block early settling", surface)
	}
	testing.expect_value(t, session_settle_boundary(&s, display[:], nil, 1), u16(9))
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 0), u16(9))

	for i in 0 ..< 4 do display[i].model_covered = true
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	for i in 0 ..< 4 do display[i].model_covered = false

	eng.prev_rune_count -= 1
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	eng.prev_rune_count += 1
	s.model_off = true
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	s.model_off = false

	nodes[0].flags = lattice.NODE_FLAG_FIXED
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	nodes[0].flags = 0
	s.settled_end = 1
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	s.settled_end = 0
	nodes[2].rid = 0
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	nodes[2].rid = 2

	display[1].surface = "三万"
	display[2].surface = "に千"
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(0))
	display[1].surface = "3万"
	display[2].surface = "に線"
	testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(0))
	spelled_forms := [?]string{"二千", "2000", "２０００"}
	for spelled in spelled_forms {
		display[2].surface = spelled
		testing.expect_value(t, session_settle_boundary(&s, display[:], cands[:], 1), u16(9))
	}
}

@(test)
test_live_compound_wait_through_typing_voicing_and_scores :: proc(t: ^testing.T) {
	check_live_compound_wait(t, 7, false) // KanjiNumber
}

@(test)
test_live_compound_wait_with_number_pos :: proc(t: ^testing.T) {
	check_live_compound_wait(t, 2, false) // Number
}

@(test)
test_live_compound_voicing_uses_prepared_candidates :: proc(t: ^testing.T) {
	check_live_compound_wait(t, 7, true) // KanjiNumber
}

@(private = "file")
check_live_compound_wait :: proc(t: ^testing.T, numeral_pos: u16, clear_candidates_before_voicing: bool) {
	entries := [?]Mock_Entry{
		{"さんまん", "散漫", 3, 3, 1000},
		{"さんまん", "三万", numeral_pos, numeral_pos, 1200},
		{"にせん", "二線", 3, 3, 1000},
		{"にせん", "二千", numeral_pos, numeral_pos, 1200},
		{"さつ", "冊", 8, 8, 1000},
		{"いいてんき", "いい天気", 3, 3, 1000},
		{"か", "か", 5, 5, 1000},
		{"が", "が", 5, 5, 1000},
	}
	md := build_mock_dict(9, entries[:], with_counter_rules = true)
	defer mock_dict_destroy(&md)
	e, err := init(md.view)
	if !testing.expect(t, err == .None) do return
	defer destroy(&e)
	s, serr := session_init(&e, live = true, model_off = false)
	if !testing.expect(t, serr == .None) do return
	defer session_destroy(&s)

	for r in "さんまんにせんさついいてんきいいてんきいいてんきか" {
		_, kerr := session_key(&s, Key{kind = .Char, r = r})
		if !testing.expect_value(t, kerr, Error.None) do return
	}
	testing.expect_value(t, s.comp.reading, u16(25))
	testing.expect_value(t, s.settled_end, u16(0))
	if clear_candidates_before_voicing {
		// Keep the display and its history, but make only the prepared conversion offer candidates.
		clear_last_cands(&s)
	}
	voiced, verr := session_key(&s, Key{kind = .Char, r = '゛', jis_kana = true})
	testing.expect_value(t, verr, Error.None)
	testing.expect(t, strings.has_suffix(voiced.reading, "が"))
	testing.expect_value(t, s.settled_end, u16(0))

	cands := session_candidates(&s)
	scores: [MAX_CANDIDATES]i32
	found := false
	for c, i in cands {
		scores[i] = -20000
		if strings.has_prefix(c.surface, "三万二千冊") {
			scores[i] = 0
			found = true
		}
	}
	if !testing.expect(t, found) do return
	result, rerr := session_scores(&s, voiced.gen, true, false, scores[:len(cands)])
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, strings.has_prefix(result.marked, "三万二千冊"))
	_, kerr := session_key(&s, Key{kind = .Char, r = 'あ'})
	testing.expect_value(t, kerr, Error.None)
	testing.expect(t, s.settled_end >= 9)
}

#+test
package engine

import "base:runtime"
import "core:strings"
import "core:testing"
import "konbu:core/compose"

@(private = "file")
build_inv_test_dict :: proc() -> Sess_Mock_Dict {
	entries := [?]Sess_Mock_Entry{
		{"そせな", "蘇せな", 3, 3, 3800},
		{"おんど", "温度", 3, 3, 1800},
		{"おん", "音", 3, 3, 2200},
		{"ど", "度", 3, 3, 2200},
		{"を", "を", 5, 5, 800},
		{"はかる", "測る", 3, 3, 1800},
		{"の", "の", 5, 5, 800},
		{"これ", "これ", 3, 3, 1500},
		{"は", "は", 5, 5, 800},
		{"ほ", "穂", 3, 3, 2800},
		{"ん", "ん", 5, 5, 1200},
		{"て", "手", 3, 3, 2200},
		{"こんに", "こんに", 3, 3, 1800},
		{"ちは", "ちは", 3, 3, 1800},
		{"こんにちは", "こんにちは", 3, 3, 1200},
		{"わたし", "私", 3, 3, 1400},
		{"ねこ", "猫", 3, 3, 1400},
		{"です", "です", 5, 5, 900},
		{"。", "。", 6, 6, 500},
	}
	rom := [?]Sess_Mock_Romaji{
		{"ko", "こ", ""}, {"re", "れ", ""}, {"ha", "は", ""}, {"ho", "ほ", ""},
		{"no", "の", ""}, {"wo", "を", ""}, {"ka", "か", ""}, {"ru", "る", ""},
		{"do", "ど", ""}, {"to", "と", ""}, {"te", "て", ""}, {"de", "で", ""},
		{"se", "せ", ""}, {"o", "お", ""}, {"i", "い", ""}, {"u", "う", ""},
		{"e", "え", ""}, {"a", "あ", ""}, {"nn", "ん", ""},
		{"ca", "か", ""}, {"pa", "ぱ", ""}, {"da", "だ", ""},
		{"ma", "ま", ""}, {"tch", "っ", "ch"},
		{"ni", "に", ""}, {"ti", "ち", ""}, {"chi", "ち", ""},
		{"wa", "わ", ""}, {"ta", "た", ""}, {"si", "し", ""}, {"shi", "し", ""},
		{"ne", "ね", ""}, {"su", "す", ""}, {".", "。", ""},
	}
	return build_sess_mock_dict(entries[:], rom[:])
}

@(test)
test_session_invariant_valid_and_corrupted_states :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true

	// 1. Clean empty session passes.
	ok, err := session_check_invariant(&s)
	testing.expect(t, ok)
	testing.expect_value(t, err, Session_Invariant_Error.None)

	// 2. Empty mode with stale decided_mixed, english.visible, display_segs, or preview flags fails (Probe G6).
	s.decided_mixed_count = 1
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Empty_Mode_Dirty)
	s.decided_mixed_count = 0

	s.english.visible = true
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Empty_Mode_Dirty)
	s.english.visible = false

	s.mixed_span_preview = true
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Empty_Mode_Dirty)
	s.mixed_span_preview = false

	s.whole_comp_preview = true
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Empty_Mode_Dirty)
	s.whole_comp_preview = false

	append(&s.display_segs, Session_Segment{start = 0, end = 1})
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Empty_Mode_Dirty)
	clear(&s.display_segs)

	// 3. Type Kana "cpuのおんどをはかる" -> valid.
	kana_keys := [?]struct{ r: rune, lat: u8 }{
		{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'},
		{'お', '6'}, {'ん', 'y'}, {'と', 's'}, {'゛', '['},
		{'を', ')'}, {'は', 'f'}, {'か', 't'}, {'る', '.'},
	}
	for k in kana_keys {
		_, kerr := session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
		if !testing.expect_value(t, kerr, Error.None) do return
		ok, err = session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
	}

	// 4. Corrupt display_segs coverage (truncate last segment end).
	saved_end := s.display_segs[len(s.display_segs) - 1].end
	s.display_segs[len(s.display_segs) - 1].end -= 1
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Display_Coverage_Invalid)
	s.display_segs[len(s.display_segs) - 1].end = saved_end

	// 5. Corrupt display_segs empty surface.
	saved_surf := s.display_segs[0].surface
	s.display_segs[0].surface = ""
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Display_Empty_Surface)
	s.display_segs[0].surface = saved_surf

	// 5b. Corrupted rune_offs[n_runes] != reading_bytes fails (Probe G6).
	saved_off := s.rune_offs[s.comp.reading]
	s.rune_offs[s.comp.reading] = saved_off - 1
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Reading_Bytes_Invalid)
	s.rune_offs[s.comp.reading] = saved_off

	// 6. Valid decided_mixed span ("cpu" at [0, 3)) fails if display_segs still disagrees (Probe G7),
	//    and passes once display_segs matches it.
	sp := Mixed_Span{start = 0, end = 3, surf_len = 3}
	copy(sp.surf_buf[:3], transmute([]u8)string("cpu"))
	s.decided_mixed[0] = sp
	s.decided_mixed_count = 1
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Decided_Mixed_Display_Mismatch)
	testing.expect_value(t, run_conversion(&s, false), Error.None)
	ok, err = session_check_invariant(&s)
	testing.expect(t, ok)
	testing.expect_value(t, err, Session_Invariant_Error.None)

	// 6b. Corrupting display_segs[0].surface to "s゛" while decided_mixed[0]="cpu" fails (Probe G7).
	saved_cpu_surf := s.display_segs[0].surface
	s.display_segs[0].surface = "s゛"
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Decided_Mixed_Display_Mismatch)
	s.display_segs[0].surface = saved_cpu_surf

	// 7. Mismatched ASCII span ("xyz" at [0, 3)) fails.
	copy(s.decided_mixed[0].surf_buf[:3], transmute([]u8)string("xyz"))
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Decided_Mixed_Key_Mismatch)

	// 8. Out-of-bounds decided_mixed fails.
	copy(s.decided_mixed[0].surf_buf[:3], transmute([]u8)string("cpu"))
	s.decided_mixed[0].end = s.comp.reading + 1
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Decided_Mixed_Out_Of_Bounds)
	s.decided_mixed[0].end = 3

	// 9. Overlapping decided_mixed fails.
	s.decided_mixed[1] = Mixed_Span{start = 2, end = 4, surf_len = 2}
	copy(s.decided_mixed[1].surf_buf[:2], transmute([]u8)string("uk"))
	s.decided_mixed_count = 2
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Decided_Mixed_Overlap)
	s.decided_mixed_count = 0

	// 10. english.visible with empty english.count or invalid pair_visible bounds fails.
	s.english.visible = true
	s.english.count = 0
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.English_Word_Mismatch)
	s.english.pair_visible = true
	s.english.pair_len = 0
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.English_Word_Mismatch)
	s.english.visible = false
	s.english.pair_visible = false

	// 11. Choose-mode corrupted mixed_span_preview ("s゛") and whole_comp_preview fail (Probe G5).
	_, _ = session_key(&s, Key{kind = .Space})
	testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
	s.mixed_span_preview = true
	s.mixed_preview_len = copy(s.mixed_preview_buf[:], transmute([]u8)string("s゛"))
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Preview_State_Invalid)
	s.mixed_span_preview = false
	s.mixed_preview_len = 0

	s.whole_comp_preview = true
	saved_fc := s.focused_cand
	s.focused_cand = len(s.seg_cands) + 5
	ok, err = session_check_invariant(&s)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Session_Invariant_Error.Preview_State_Invalid)
	s.whole_comp_preview = false
	s.focused_cand = saved_fc
}

@(test)
test_commit_invariant_guard_falls_back_to_full_reading_conversion :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	// Case 1: Truncated display_segs (simulating lost prefix) -> Enter guard commits plain full reading.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true

		kana_keys := [?]struct{ r: rune, lat: u8 }{
			{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'},
			{'お', '6'}, {'ん', 'y'}, {'と', 's'}, {'゛', '['},
			{'を', ')'}, {'は', 'f'}, {'か', 't'}, {'る', '.'},
		}
		for k in kana_keys {
			_, kerr := session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		full_reading := active_reading(&s)
		testing.expect_value(t, full_reading, "そせなのおんどをはかる")

		// Corrupt display_segs by dropping the first segment so it only covers the tail.
		if testing.expect(t, len(s.display_segs) >= 2) {
			free_session_seg(&s.display_segs[0], s.allocator)
			ordered_remove(&s.display_segs, 0)
			ok, err := session_check_invariant(&s)
			testing.expect(t, !ok)
			testing.expect_value(t, err, Session_Invariant_Error.Display_Coverage_Invalid)

			out, cerr := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, cerr, Error.None)
			testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
			testing.expect(t, len(out.inserted) >= len("そせなのおん"))
			// Plain full-reading conversion must not lose the prefix "そせなのおん" / its conversion.
			testing.expect(t, out.inserted != "どをはかる")
			testing.expect(t, out.inserted != "s゛を測る")
			post_ok, post_err := session_check_invariant(&s)
			testing.expect(t, post_ok)
			testing.expect_value(t, post_err, Session_Invariant_Error.None)
		}
	}

	// Case 2: Corrupted decided_mixed surface ("xyz" instead of "cpu") -> Enter guard falls back cleanly.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true

		for k in ([?]struct{ r: rune, lat: u8 }{{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'}}) {
			_, _ = session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
		}
		sp := Mixed_Span{start = 0, end = 3, surf_len = 3}
		copy(sp.surf_buf[:3], transmute([]u8)string("xyz"))
		s.decided_mixed[0] = sp
		s.decided_mixed_count = 1
		ok, err := session_check_invariant(&s)
		testing.expect(t, !ok)
		testing.expect_value(t, err, Session_Invariant_Error.Decided_Mixed_Key_Mismatch)

		out, cerr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, len(out.inserted) > 0)
		post_ok, _ := session_check_invariant(&s)
		testing.expect(t, post_ok)
	}
}

// Probe 4a regression: erasing pending 'p' after 'c' was flushed into a raw rune by 'p'
// must preserve 'c' in `s.typed` instead of replacing it with `latin = 0`.
@(test)
test_regression_typed_keys_backspace_preserves_flushed_mixed_boundary :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = false

	// Type "korehatecp": "koreha" -> "これは" (3 runes), "te" -> "て" (4 runes),
	// 'c' -> pending 'c', 'p' -> flushes 'c' as rune 4 and leaves pending 'p' (reading=5, pending=1).
	for ch in string("korehatecp") {
		_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		if !testing.expect_value(t, kerr, Error.None) do return
		ok, err := session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
	}
	testing.expect_value(t, s.comp.reading, u16(5))
	testing.expect_value(t, s.kana_state.pending_len, u8(1))

	// Install valid decided_mixed span covering [3, 5) = "tec" and reflect it in display_segs.
	sp := Mixed_Span{start = 3, end = 5, surf_len = 3}
	copy(sp.surf_buf[:3], transmute([]u8)string("tec"))
	s.decided_mixed[0] = sp
	s.decided_mixed_count = 1
	testing.expect_value(t, run_conversion(&s, false), Error.None)
	ok, err := session_check_invariant(&s)
	testing.expect(t, ok)
	testing.expect_value(t, err, Session_Invariant_Error.None)

	// Press Backspace: erases pending 'p' only; rune 4 ('c') stays in reading and MUST stay 'c' in s.typed.
	_, berr := session_key(&s, Key{kind = .Backspace})
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, s.comp.reading, u16(5))
	testing.expect_value(t, s.kana_state.pending_len, u8(0))
	testing.expect(t, s.typed.count > 0 && s.typed.entries[s.typed.count - 1].latin == 'c')

	ok, err = session_check_invariant(&s)
	testing.expect(t, ok)
	testing.expect_value(t, err, Session_Invariant_Error.None)
}

// Probe 4b regression: flushing pending 'd' (after 'd' already flushed 'n' -> 'ん' into an active
// decided_mixed span "python") via Space or Shift+Left must preserve the exact boundary of "python".
@(test)
test_regression_typed_keys_flush_preserves_mid_boundary :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	for trigger_kind in ([2]Key_Kind{.Space, .Left}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehapython") {
			_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		if !testing.expect_value(t, merr, Error.None) do return
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはpython" {
				win_i = i
				break
			}
		}
		if !testing.expect(t, win_i >= 0) do return
		changed, aerr := session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect_value(t, aerr, Error.None)
		testing.expect(t, changed)

		// Type 'd': flushes 'n' -> 'ん' (extending decided_mixed to [3, 8) = "python") and leaves pending 'd'.
		_, derr := session_key(&s, Key{kind = .Char, r = 'd', latin = 'd'})
		testing.expect_value(t, derr, Error.None)
		ok, err := session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)

		// Trigger flush_pending_into_compose via Space or Shift+Left.
		mods: Key_Mods = {.Shift} if trigger_kind == .Left else {}
		_, ferr := session_key(&s, Key{kind = trigger_kind, mods = mods})
		testing.expect_value(t, ferr, Error.None)

		ok, err = session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect_value(t, mixed_span_surface(&s.decided_mixed[0]), "python")
	}

	// Multi-byte carried pending (`tch` -> `っ` + pending `"ch"`, old_p == 2) flushed on Space
	// must keep all `s.typed` entries monotonic so `english.visible` + `Space` + `Escape` passes.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("match") {
			_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		// Simulate model-decided English visibility before Space -> Escape.
		s.english.kana_decide = true
		s.english.visible = true
		ok, err := session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)

		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		_, eerr2 := session_key(&s, Key{kind = .Escape})
		testing.expect_value(t, eerr2, Error.None)
		testing.expect(t, s.english.visible)
		ok, err = session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
	}
}

@(test)
test_session_model_reading_and_add_generated_guards :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true

	for k in ([?]struct{ r: rune, lat: u8 }{
		{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'},
		{'お', '6'}, {'ん', 'y'}, {'と', 's'}, {'゛', '['},
	}) {
		_, _ = session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
	}

	// 1. session_model_reading ignores a corrupted decided_mixed span.
	bad_sp := Mixed_Span{start = 0, end = 3, surf_len = 3}
	copy(bad_sp.surf_buf[:3], transmute([]u8)string("xyz"))
	s.decided_mixed[0] = bad_sp
	s.decided_mixed_count = 1
	mbuf: [MAX_MIXED_SURF_BYTES]u8
	mrd := session_model_reading(&s, mbuf[:])
	testing.expect_value(t, mrd, active_reading(&s))
	s.decided_mixed_count = 0

	// 2. session_add_generated rejects a generated candidate whose reading does not match active_reading.
	gen := s.comp.gen
	rd := active_reading(&s)
	bad_bc, berr := make_beam_candidate(rd, "s゛を測る", nil, 0, context.allocator)
	if !testing.expect_value(t, berr, runtime.Allocator_Error.None) do return
	defer free_candidate_output(&bad_bc, context.allocator)
	lp := [1]i32{-10}
	cands := [1]Candidate_Output{bad_bc}
	gout, gerr := session_add_generated(&s, gen, cands[:], lp[:], default_rank_params())
	testing.expect_value(t, gerr, Error.None)
	testing.expect(t, !gout.effect.accepted)
	testing.expect_value(t, s.comp.gen, gen)
	testing.expect_value(t, len(s.scored_cands), 0)

	// 3. session_add_generated refuses when decided_mixed_count > 0.
	good_sp := Mixed_Span{start = 0, end = 3, surf_len = 3}
	copy(good_sp.surf_buf[:3], transmute([]u8)string("cpu"))
	s.decided_mixed[0] = good_sp
	s.decided_mixed_count = 1
	ok_bc, oerr := make_beam_candidate(rd, rd, nil, 0, context.allocator)
	if !testing.expect_value(t, oerr, runtime.Allocator_Error.None) do return
	defer free_candidate_output(&ok_bc, context.allocator)
	cands2 := [1]Candidate_Output{ok_bc}
	gout2, gerr2 := session_add_generated(&s, gen, cands2[:], lp[:], default_rank_params())
	testing.expect_value(t, gerr2, Error.None)
	testing.expect(t, !gout2.effect.accepted)

	// Silence unused compose import warning if needed via constant check.
	testing.expect(t, s.comp.reading <= compose.MAX_READING)
}

@(private = "file")
Inv_OOM_Alloc_State :: struct {
	backing: runtime.Allocator,
	fail:    bool,
}

@(private = "file")
inv_oom_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	st := cast(^Inv_OOM_Alloc_State)allocator_data
	if st.fail {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			return nil, .Out_Of_Memory
		}
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(test)
test_commit_invariant_guard_all_commit_paths_and_probes :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	// Probe G2: finalize_whole_commit Convert + pending branch with corrupted display_segs.
	{
		s, serr := session_init(&eng, live = false, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("konnnitiha") {
			_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.comp.mode, compose.Mode.Convert)
		// Attach pending 'n' directly (simulating Convert + pending state) and corrupt display_segs
		// so only tail "ちは" remains while full reading is "こんにちは".
		s.kana_state.pending[0] = 'n'
		s.kana_state.pending_len = 1
		if testing.expect(t, len(s.display_segs) >= 1) {
			clear_session_segs(&s.display_segs, s.allocator)
			rc, _ := strings.clone("ちは", s.allocator)
			sc, _ := strings.clone("ちは", s.allocator)
			append(&s.display_segs, Session_Segment{start = 3, end = 5, reading = rc, surface = sc})
		}
		inv_ok, inv_err := session_check_invariant(&s)
		testing.expect(t, !inv_ok)
		testing.expect_value(t, inv_err, Session_Invariant_Error.Display_Coverage_Invalid)

		out, cerr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, strings.contains(out.inserted, "こんにちは"))
		testing.expect(t, out.inserted != "ちはん")
	}

	// Probe G3: commit_prefix_boundary via sentence-end '.' rollover with corrupted display_segs.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("watasihanekodesu.") {
			_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		testing.expect(t, len(s.display_segs) >= 2)
		free_session_seg(&s.display_segs[0], s.allocator)
		ordered_remove(&s.display_segs, 0)
		inv_ok, inv_err := session_check_invariant(&s)
		testing.expect(t, !inv_ok)
		testing.expect_value(t, inv_err, Session_Invariant_Error.Display_Coverage_Invalid)

		// Next char triggers should_sentence_rollover -> commit_prefix_boundary.
		out, rerr := session_key(&s, Key{kind = .Char, r = 'a', latin = 'a'})
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, strings.contains(out.inserted, "私") || strings.contains(out.inserted, "わたし"))
		testing.expect(t, strings.contains(out.inserted, "。"))
		testing.expect(t, out.inserted != "猫です。")
	}

	// Probe G4a: feed_kana_to_compose Choose rollover on next kana-emitting char with corrupted display_segs.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("watasihanekodesu") {
			_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
		testing.expect(t, len(s.display_segs) >= 2)
		free_session_seg(&s.display_segs[0], s.allocator)
		ordered_remove(&s.display_segs, 0)

		out, rerr := session_key(&s, Key{kind = .Char, r = 'a', latin = 'a'})
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, strings.contains(out.inserted, "私") || strings.contains(out.inserted, "わたし"))
		testing.expect(t, out.inserted != "猫です")
	}

	// Probe G4b: handle_char_key Convert/Choose pending-only rollover on next pending-only char ('k').
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("watasihanekodesu") {
			_, kerr := session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			if !testing.expect_value(t, kerr, Error.None) do return
		}
		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
		testing.expect(t, len(s.display_segs) >= 2)
		free_session_seg(&s.display_segs[0], s.allocator)
		ordered_remove(&s.display_segs, 0)

		// 'k' stays pending (n_runes == 0), hitting handle_char_key's Convert/Choose rollover path.
		out, rerr := session_key(&s, Key{kind = .Char, r = 'k', latin = 'k'})
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, strings.contains(out.inserted, "私") || strings.contains(out.inserted, "わたし"))
		testing.expect(t, out.inserted != "猫です")
		testing.expect_value(t, s.kana_state.pending_len, u8(1))
	}

	// Probe G5: Choose mode with mixed_span_preview=true and corrupted mixed_preview_buf="s゛" -> Commit recovers.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true

		for k in ([?]struct{ r: rune, lat: u8 }{
			{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'},
			{'お', '6'}, {'ん', 'y'}, {'と', 's'}, {'゛', '['},
			{'を', ')'}, {'は', 'f'}, {'か', 't'}, {'る', '.'},
		}) {
			_, _ = session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
		}
		_, _ = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
		s.mixed_span_preview = true
		s.mixed_preview_len = copy(s.mixed_preview_buf[:], transmute([]u8)string("s゛"))
		inv_ok, inv_err := session_check_invariant(&s)
		testing.expect(t, !inv_ok)
		testing.expect_value(t, inv_err, Session_Invariant_Error.Preview_State_Invalid)

		out, cerr := session_key(&s, Key{kind = .Commit})
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, out.inserted != "s゛")
		testing.expect(t, strings.contains(out.inserted, "蘇せな") || strings.contains(out.inserted, "そせな"))
		testing.expect(t, strings.contains(out.inserted, "測る") || strings.contains(out.inserted, "はかる"))
	}

	// Probe G7: valid decided_mixed[0]="cpu" with corrupted display_segs[0].surface="s゛" -> Enter recovers.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true

		for k in ([?]struct{ r: rune, lat: u8 }{
			{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'},
			{'お', '6'}, {'ん', 'y'}, {'と', 's'}, {'゛', '['},
		}) {
			_, _ = session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
		}
		sp := Mixed_Span{start = 0, end = 3, surf_len = 3}
		copy(sp.surf_buf[:3], transmute([]u8)string("cpu"))
		s.decided_mixed[0] = sp
		s.decided_mixed_count = 1
		testing.expect_value(t, run_conversion(&s, false), Error.None)
		testing.expect(t, len(s.display_segs) > 0 && s.display_segs[0].surface == "cpu")
		delete(s.display_segs[0].surface, s.allocator)
		s.display_segs[0].surface, _ = strings.clone("s゛", s.allocator)

		inv_ok, inv_err := session_check_invariant(&s)
		testing.expect(t, !inv_ok)
		testing.expect_value(t, inv_err, Session_Invariant_Error.Decided_Mixed_Display_Mismatch)

		out, cerr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect(t, !strings.has_prefix(out.inserted, "s゛"))
		testing.expect(t, strings.contains(out.inserted, "蘇せな") || strings.contains(out.inserted, "そせな"))
	}

	// Probe G8: reading==0 && pending_len==1 && english.visible && english.count==0 -> Enter commits "k", not "".
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = false

		_, kerr := session_key(&s, Key{kind = .Char, r = 'k', latin = 'k'})
		testing.expect_value(t, kerr, Error.None)
		testing.expect_value(t, s.comp.reading, u16(0))
		testing.expect_value(t, s.kana_state.pending_len, u8(1))
		s.english.visible = true
		s.english.count = 0

		inv_ok, inv_err := session_check_invariant(&s)
		testing.expect(t, !inv_ok)
		testing.expect_value(t, inv_err, Session_Invariant_Error.English_Word_Mismatch)

		out, cerr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
		testing.expect_value(t, out.inserted, "k")
	}
}

@(test)
test_commit_invariant_guard_oom_fallback_emits_raw_reading :: proc(t: ^testing.T) {
	md := build_inv_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	oom_state := Inv_OOM_Alloc_State{backing = context.allocator, fail = false}
	oom_alloc := runtime.Allocator{procedure = inv_oom_alloc_proc, data = &oom_state}

	s, serr := session_init(&eng, live = true, model_off = false, allocator = oom_alloc)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer {
		oom_state.fail = false
		session_destroy(&s)
	}
	s.kana_mode = true

	for k in ([?]struct{ r: rune, lat: u8 }{
		{'そ', 'c'}, {'せ', 'p'}, {'な', 'u'}, {'の', 'k'},
		{'お', '6'}, {'ん', 'y'}, {'と', 's'}, {'゛', '['},
		{'を', ')'}, {'は', 'f'}, {'か', 't'}, {'る', '.'},
	}) {
		_, kerr := session_key(&s, Key{kind = .Char, r = k.r, latin = k.lat, jis_kana = true})
		if !testing.expect_value(t, kerr, Error.None) do return
	}
	// Pre-reserve commit output buffers so stage_prefix_text needs zero allocations while
	// session_plain_full_reading_conversion fails all allocations under OOM.
	testing.expect_value(t, reserve_commit_buffers(&s, 256, 256, true, true), runtime.Allocator_Error.None)
	testing.expect(t, len(s.display_segs) >= 2)
	free_session_seg(&s.display_segs[0], s.allocator)
	ordered_remove(&s.display_segs, 0)

	// Fail all subsequent allocations: session_plain_full_reading_conversion returns false,
	// session_guard_before_commit clears display_segs, and stage_prefix_text emits full raw reading.
	oom_state.fail = true
	out, cerr := session_key(&s, Key{kind = .Enter})
	oom_state.fail = false

	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, s.invariant_commit_fallbacks, u64(1))
	testing.expect_value(t, out.inserted, "そせなのおんどをはかる")
	post_ok, post_err := session_check_invariant(&s)
	testing.expect(t, post_ok)
	testing.expect_value(t, post_err, Session_Invariant_Error.None)
}

@(test)
test_session_predict_invariant_take_reject_and_space_list :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"かい", "貝", 3, 3, 2200},
		{"かいぎ", "会議", 3, 3, 1800},
		{"かいしゃ", "会社", 3, 3, 1900},
		{"かいせき", "解析", 3, 3, 2000},
		{"かいとう", "回答", 3, 3, 2100},
		{"かいぜん", "改善", 3, 3, 2150},
		{"かいはつ", "開発", 3, 3, 2180},
		{"かいもの", "買い物", 3, 3, 2190},
		{"か", "蚊", 3, 3, 1500},
		{"は", "は", 5, 5, 800},
		{"わたし", "私", 3, 3, 1400},
	}
	rom := [?]Sess_Mock_Romaji{
		{"ka", "か", ""}, {"i", "い", ""}, {"gi", "ぎ", ""}, {"a", "あ", ""},
		{"wa", "わ", ""}, {"ta", "た", ""}, {"si", "し", ""}, {"ha", "は", ""},
	}
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	make_pred_res :: proc(surfs: []string, reads: []string, show: bool, cert: f32) -> Predict_Result {
		cands := make([]Predict_Candidate, len(surfs))
		for i in 0 ..< len(surfs) {
			cands[i] = Predict_Candidate{
				surface      = strings.clone(surfs[i]),
				base_surface = strings.clone(surfs[i]),
				reading      = strings.clone(reads[i]),
				source       = .Dict,
				certainty    = cert if i == 0 else 0.05,
			}
		}
		return Predict_Result{
			candidates     = cands,
			show_top1      = show,
			top1_certainty = cert,
			used_model     = true,
		}
	}

	// 1. Invariant rejects empty-mode dirty prediction, stale gen, and k=1 visible prediction.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		s.predict.visible = true
		ok, err := session_check_invariant(&s)
		testing.expect(t, !ok)
		testing.expect_value(t, err, Session_Invariant_Error.Empty_Mode_Dirty)
		s.predict.visible = false

		// 1-kana "か": session_predict_set refuses show_top1 even when res.show_top1 == true.
		_, _ = session_key(&s, Key{kind = .Char, r = 'k', latin = 'k'})
		_, _ = session_key(&s, Key{kind = .Char, r = 'a', latin = 'a'})
		testing.expect_value(t, s.comp.reading, u16(1))
		pr1 := make_pred_res({"会議"}, {"かいぎ"}, true, 0.95)
		defer free_predict_result(&pr1)
		_ = session_predict_set(&s, s.comp.gen, 0, 1, 0, &pr1, true)
		testing.expect(t, !s.predict.visible)
		testing.expect(t, !s.predict.show_top1)
		// Forcing visible=true on k=1 must be caught by session_check_invariant!
		s.predict.show_top1 = true
		s.predict.visible = true
		ok, err = session_check_invariant(&s)
		testing.expect(t, !ok)
		testing.expect_value(t, err, Session_Invariant_Error.Predict_State_Invalid)
		session_predict_clear(&s)

		// Type 'i' -> "かい" (2 complete kana).
		_, _ = session_key(&s, Key{kind = .Char, r = 'i', latin = 'i'})
		testing.expect_value(t, s.comp.reading, u16(2))
		// Stale gen is rejected by session_predict_set.
		testing.expect(t, !session_predict_set(&s, s.comp.gen - 1, 0, 2, 0, &pr1, true))
		// Current gen succeeds and passes invariant.
		testing.expect(t, session_predict_set(&s, s.comp.gen, 0, 2, 0, &pr1, true))
		testing.expect(t, s.predict.visible)
		ok, err = session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)

		// Corrupt gen -> invariant fails.
		s.predict.gen -= 1
		ok, err = session_check_invariant(&s)
		testing.expect(t, !ok)
		testing.expect_value(t, err, Session_Invariant_Error.Predict_State_Invalid)
		s.predict.gen += 1

		// Return NEVER commits the visible prediction ("会議"); it commits typed conversion ("貝").
		out_ret, rerr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, out_ret.inserted, "貝")
		testing.expect(t, !s.predict.visible)
		ok, err = session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
	}

	// 2. Take_Prediction accepts and commits top visible prediction and captures chosen word;
	//    passes through untouched when no prediction is visible.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		// No composition -> Take_Prediction passes.
		out0, err0 := session_key(&s, Key{kind = .Take_Prediction})
		testing.expect_value(t, err0, Error.None)
		testing.expect(t, out0.pass)

		for ch in string("kai") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		// Composing without visible prediction -> Take_Prediction passes.
		out1, err1 := session_key(&s, Key{kind = .Take_Prediction})
		testing.expect_value(t, err1, Error.None)
		testing.expect(t, out1.pass)
		testing.expect_value(t, s.comp.reading, u16(2))

		// Install visible prediction "会社" and accept via Take_Prediction.
		pr := make_pred_res({"会社", "会議"}, {"かいしゃ", "かいぎ"}, true, 0.85)
		defer free_predict_result(&pr)
		testing.expect(t, session_predict_set(&s, s.comp.gen, 0, 2, 0, &pr, true))

		out2, err2 := session_key(&s, Key{kind = .Take_Prediction})
		testing.expect_value(t, err2, Error.None)
		testing.expect(t, !out2.pass)
		testing.expect_value(t, out2.inserted, "会社")
		testing.expect_value(t, s.comp.mode, compose.Mode.Empty)
		batch := session_take_chosen_words(&s)
		testing.expect_value(t, batch.count, 1)
		testing.expect_value(t, chosen_word_reading(&batch.items[0]), "かいしゃ")
		testing.expect_value(t, chosen_word_surface(&batch.items[0]), "会社")
		ok, err := session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
	}

	// 3. Space candidate list puts typed conversions first, then up to 5 marked .Prediction items.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		for ch in string("kai") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		pr6 := make_pred_res(
			{"会議", "会社", "解析", "回答", "改善", "開発"},
			{"かいぎ", "かいしゃ", "かいせき", "かいとう", "かいぜん", "かいはつ"},
			true, 0.80,
		)
		defer free_predict_result(&pr6)
		testing.expect(t, session_predict_set(&s, s.comp.gen, 0, 2, 0, &pr6, true))

		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
		testing.expect(t, !s.predict.visible)

		cands, focused := session_seg_candidates(&s)
		testing.expect_value(t, focused, 0)
		// Typed conversion "貝" comes first; predictions follow at the tail, capped at 5.
		testing.expect(t, len(cands) > 5)
		testing.expect_value(t, cands[0].surface, "貝")
		testing.expect(t, cands[0].kind != .Prediction)
		pred_count := 0
		first_pred_idx := -1
		for c, ci in cands {
			if c.kind == .Prediction {
				if first_pred_idx < 0 { first_pred_idx = ci }
				pred_count += 1
			} else {
				// No non-prediction may appear after predictions begin.
				testing.expect(t, first_pred_idx < 0)
			}
		}
		testing.expect_value(t, pred_count, MAX_PREDICT_LIST)
		testing.expect_value(t, cands[first_pred_idx].surface, "会議")

		// Navigating to the first prediction and pressing Return commits it cleanly.
		_, ferr := session_focus_candidate(&s, first_pred_idx)
		testing.expect_value(t, ferr, Error.None)
		out_e, eerr2 := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, eerr2, Error.None)
		testing.expect_value(t, out_e.inserted, "会議")
		ok, err := session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)
	}

	// 4. session_set_live clears active prediction state so live/classic toggle never leaves stale predictions.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		for ch in string("kai") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		pr := make_pred_res({"会社", "会議"}, {"かいしゃ", "かいぎ"}, true, 0.85)
		defer free_predict_result(&pr)
		testing.expect(t, session_predict_set(&s, s.comp.gen, 0, 2, 0, &pr, true))
		testing.expect(t, s.predict.visible)

		_, lerr := session_set_live(&s, false)
		testing.expect_value(t, lerr, Error.None)
		testing.expect(t, !s.predict.visible)
		testing.expect_value(t, len(s.predict.candidates), 0)
		ok, err := session_check_invariant(&s)
		testing.expect(t, ok)
		testing.expect_value(t, err, Session_Invariant_Error.None)

		// Take_Prediction must now pass through unchanged.
		tp_out, tp_err := session_key(&s, Key{kind = .Take_Prediction})
		testing.expect_value(t, tp_err, Error.None)
		testing.expect(t, tp_out.pass)
	}

	// 5. Multi-segment Space candidate list (`open_seg_candidate_list`) appends predictions
	//    strictly once on the last segment AFTER all typed conversions and injected typed candidates.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.word_navigation = true

		for ch in string("watasihaka") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		_, _ = session_key(&s, Key{kind = .Char, r = 'i', latin = 'i'})
		segs := session_display_segs(&s)
		if testing.expect(t, len(segs) >= 2) {
			last_sg := segs[len(segs) - 1]
			pr_m := make_pred_res({"会議", "会社", "解析"}, {"かいぎ", "かいしゃ", "かいせき"}, true, 0.82)
			defer free_predict_result(&pr_m)
			testing.expect(t, session_predict_set(&s, s.comp.gen, last_sg.start, s.comp.reading - last_sg.start, 0, &pr_m, true))

			_, sperr := session_key(&s, Key{kind = .Space})
			testing.expect_value(t, sperr, Error.None)
			testing.expect_value(t, s.comp.mode, compose.Mode.Choose)

			// Navigate right to the last segment so we inspect its candidate list.
			for s.focused_seg < len(s.display_segs) - 1 {
				_, _ = session_key(&s, Key{kind = .Right})
			}
			cands, _ := session_seg_candidates(&s)
			first_pred := -1
			pred_cnt := 0
			for cd, ci in cands {
				if cd.kind == .Prediction {
					if first_pred < 0 { first_pred = ci }
					pred_cnt += 1
				} else {
					testing.expectf(t, first_pred < 0, "non-prediction %q appeared at %d after prediction at %d", cd.surface, ci, first_pred)
				}
			}
			testing.expect_value(t, pred_cnt, 3)
			ok, err := session_check_invariant(&s)
			testing.expect(t, ok)
			testing.expect_value(t, err, Session_Invariant_Error.None)
		}
	}
}

package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:dictfile"
import "konbu:engine"

Typing_Row :: struct {
	keys:     string,
	expected: string,
}

Typing_Set_Stats :: struct {
	name:                    string,
	rows:                    int,
	exact_matches:           int,
	reading_mismatches:      int,
	protected_changed:       int,
	path_ok_failures:        int,
	total_keys:              int,
	non_final_chars_shown:   i64,
	non_final_chars_changed: i64,
	boundary_only_changes:   i64,
	changed_pct:             f64,
}

Romaji_Check_Stats :: struct {
	total_rules:   int,
	rules_passed:  int,
	edge_cases_ok: bool,
}

Fuzz_Stats :: struct {
	seed:          u64,
	keys:          int,
	typed_kana:    i64,
	inserted_kana: i64,
	erased_kana:   i64,
	restored_kana: i64,
	passed:        bool,
}

@(private)
load_typing_tsv :: proc(
	path: string,
	expected_rows: int = 0,
	diag: ^Tsv_Load_Diagnostic = nil,
) -> ([dynamic]Typing_Row, []u8, bool) {
	set_tsv_diag(diag, .None, path, 0)
	rows := make([dynamic]Typing_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
		set_tsv_diag(diag, .Read_Failed, path, 0)
		delete(rows)
		return nil, nil, false
	}
	text := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&text) {
		lineno += 1
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			continue
		}
		tab := strings.index_byte(line, '\t')
		if tab <= 0 || tab + 1 >= len(line) {
			fmt.eprintf("%s:%d: expected 2 tab-separated columns\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		rest := line[tab + 1:]
		if strings.index_byte(rest, '\t') >= 0 {
			fmt.eprintf("%s:%d: too many columns (expected 2)\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		keys := strings.trim_space(line[:tab])
		expected := strings.trim_space(rest)
		if len(keys) == 0 || len(expected) == 0 {
			fmt.eprintf("%s:%d: empty column\n", path, lineno)
			set_tsv_diag(diag, .Malformed_Row, path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		_, _ = append(&rows, Typing_Row{keys = keys, expected = expected})
	}
	if len(rows) == 0 {
		fmt.eprintf("%s:%d: empty evaluation dataset (0 rows)\n", path, lineno)
		set_tsv_diag(diag, .Empty_Set, path, lineno, expected_rows, 0)
		delete(rows)
		delete(data)
		return nil, nil, false
	}
	if expected_rows > 0 && len(rows) != expected_rows {
		fmt.eprintf("%s:%d: expected %d rows, got %d\n", path, lineno, expected_rows, len(rows))
		set_tsv_diag(diag, .Row_Count_Mismatch, path, lineno, expected_rows, len(rows))
		delete(rows)
		delete(data)
		return nil, nil, false
	}
	return rows, data, true
}

// Verify EVERY rule in Mozc's romanji-hiragana.tsv compiled into konbu.dict,
// plus pending bytes, syllabic `n`, doubled consonants, and backspace within a syllable (S04 #4).
@(private = "file")
verify_mozc_romaji_table :: proc(v: dictfile.View) -> Romaji_Check_Stats {
	st := Romaji_Check_Stats{
		total_rules = len(v.romaji.entries),
	}
	rules, err := engine.compile_kana_rules(v.romaji)
	if err != .None || len(rules) != len(v.romaji.entries) {
		return st
	}
	defer delete(rules)

	pool := v.romaji.str_bytes

	// Determine which rule inputs are strict prefixes of another rule in the table.
	is_prefix := make([]bool, len(rules))
	defer delete(is_prefix)
	for i in 0 ..< len(rules) {
		in_i, _, _, ok_i := dictfile.romaji_rule(v.romaji, i)
		if !ok_i do continue
		for j in 0 ..< len(rules) {
			if i == j do continue
			in_j, _, _, ok_j := dictfile.romaji_rule(v.romaji, j)
			if ok_j && len(in_j) > len(in_i) && strings.has_prefix(in_j, in_i) {
				is_prefix[i] = true
				break
			}
		}
	}

	// Test every single rule in the Mozc table.
	for i in 0 ..< len(rules) {
		inp, want_out, want_car, ok := dictfile.romaji_rule(v.romaji, i)
		if !ok {
			fmt.eprintf("romaji check: failed reading rule %d\n", i)
			continue
		}
		ks := kana.State{}
		emitted: strings.Builder
		strings.builder_init(&emitted)
		defer strings.builder_destroy(&emitted)

		buf: [32]u8
		for bi in 0 ..< len(inp) {
			olen, _, _ := engine.kana_feed_byte(rules, pool, &ks, inp[bi], buf[:])
			if olen > 0 {
				strings.write_bytes(&emitted, buf[:olen])
			}
		}

		if !is_prefix[i] {
			got_out := strings.to_string(emitted)
			got_car := string(ks.pending[:ks.pending_len])
			if got_out == want_out && got_car == want_car {
				st.rules_passed += 1
			} else {
				fmt.eprintf("romaji check FAIL rule %d (%q): got out=%q carry=%q, want out=%q carry=%q\n",
					i, inp, got_out, got_car, want_out, want_car)
			}
		} else {
			// Strict prefix rule (`n`, `ww`): stays pending until flush or follow-up byte.
			pend_ok := string(ks.pending[:ks.pending_len]) == inp
			flen, _, _ := engine.kana_flush_state(rules, pool, &ks, buf[:])
			if flen > 0 {
				strings.write_bytes(&emitted, buf[:flen])
			}
			want_flushed, _ := strings.concatenate({want_out, want_car})
			defer delete(want_flushed)
			if pend_ok && strings.to_string(emitted) == want_flushed && ks.pending_len == 0 {
				st.rules_passed += 1
			} else {
				fmt.eprintf("romaji check FAIL prefix rule %d (%q): pend_ok=%v flushed=%q want=%q\n",
					i, inp, pend_ok, strings.to_string(emitted), want_flushed)
			}
		}
	}

	// Check multi-step edge cases: pending bytes, syllabic `n`, doubled consonants, backspace within a syllable.
	edge_ok := true
	feed_str :: proc(rules: []kana.Rule, pool: []u8, s: string) -> string {
		ks := kana.State{}
		b: strings.Builder
		strings.builder_init(&b)
		buf: [32]u8
		for bi in 0 ..< len(s) {
			olen, _, _ := engine.kana_feed_byte(rules, pool, &ks, s[bi], buf[:])
			if olen > 0 do strings.write_bytes(&b, buf[:olen])
		}
		flen, _, _ := engine.kana_flush_state(rules, pool, &ks, buf[:])
		if flen > 0 do strings.write_bytes(&b, buf[:flen])
		return strings.to_string(b)
	}

	edge_cases := [?]struct { inp, want: string }{
		{"kantan", "かんたん"},
		{"kantann", "かんたん"},
		{"kon'ya", "こんや"},
		{"konya", "こにゃ"},
		{"hon.", "ほん。"},
		{"hon1", "ほん1"},
		{"gakkou", "がっこう"},
		{"kitte", "きって"},
		{"matcha", "まっちゃ"},
		{"wwa", "っわ"},
		{"wwwa", "wっわ"},
		{"ltsu", "っ"},
		{"xtsu", "っ"},
		{"t'yu", "てゅ"},
		{"d'yu", "でゅ"},
		{"hwyu", "ふゅ"},
		{"z/", "・"},
		{"z.", "…"},
		{"z[konbu]", "『こんぶ」"},
	}
	for ec in edge_cases {
		got := feed_str(rules, pool, ec.inp)
		if got != ec.want {
			fmt.eprintf("romaji edge case FAIL (%q): got=%q want=%q\n", ec.inp, got, ec.want)
			edge_ok = false
		}
		delete(got)
	}

	// Backspace within a 3-byte syllable (`lts` -> erase -> `lt` -> `s` -> `u` -> `っ`; `ky` -> erase -> `k` -> `a` -> `か`).
	{
		ks := kana.State{}
		buf: [32]u8
		_, _, _ = engine.kana_feed_byte(rules, pool, &ks, 'k', buf[:])
		_, _, _ = engine.kana_feed_byte(rules, pool, &ks, 'y', buf[:])
		er := kana.erase(ks)
		ks = er.next
		if !er.erased || ks.pending_len != 1 || ks.pending[0] != 'k' {
			edge_ok = false
		}
		olen, _, _ := engine.kana_feed_byte(rules, pool, &ks, 'a', buf[:])
		if string(buf[:olen]) != "か" {
			edge_ok = false
		}

		ks = kana.State{}
		_, _, _ = engine.kana_feed_byte(rules, pool, &ks, 'l', buf[:])
		_, _, _ = engine.kana_feed_byte(rules, pool, &ks, 't', buf[:])
		_, _, _ = engine.kana_feed_byte(rules, pool, &ks, 's', buf[:])
		er2 := kana.erase(ks)
		ks = er2.next
		if !er2.erased || ks.pending_len != 2 {
			edge_ok = false
		}
		_, _, _ = engine.kana_feed_byte(rules, pool, &ks, 's', buf[:])
		olen2, _, _ := engine.kana_feed_byte(rules, pool, &ks, 'u', buf[:])
		if string(buf[:olen2]) != "っ" {
			edge_ok = false
		}
	}

	if v_ok, v_reason := engine.verify_romaji_table(rules, pool); !v_ok {
		fmt.eprintf("romaji table exhaustive verification FAIL: %s\n", v_reason)
		edge_ok = false
	}

	st.edge_cases_ok = edge_ok
	return st
}

@(private)
evaluate_typing_set :: proc(
	name: string,
	rows: []Typing_Row,
	eng: ^engine.Engine,
	as_jis_kana: bool,
	check_exact: bool,
	trace_diffs: bool = false,
) -> Typing_Set_Stats {
	st := Typing_Set_Stats{name = name, rows = len(rows)}
	sess, serr := engine.session_init(eng, live = true, model_off = true)
	if serr != .None {
		st.path_ok_failures += 1
		return st
	}
	defer engine.session_destroy(&sess)

	tracker: Stability_Tracker
	stability_tracker_init(&tracker)
	defer stability_tracker_destroy(&tracker)

	for row in rows {
		engine.session_reset(&sess)
		stability_tracker_reset(&tracker)
		doc: strings.Builder
		doc_read: strings.Builder
		strings.builder_init(&doc)
		strings.builder_init(&doc_read)
		defer {
			strings.builder_destroy(&doc)
			strings.builder_destroy(&doc_read)
		}

		// Type each key in `row.keys` (JIS kana runes or ASCII romaji bytes).
		pos := 0
		key_idx := 0
		for pos < len(row.keys) {
			r: rune
			if as_jis_kana {
				w: int
				r, w = utf8.decode_rune_in_string(row.keys[pos:])
				if w <= 0 do break
				pos += w
			} else {
				r = rune(row.keys[pos])
				pos += 1
			}

			stability_tracker_capture_pre(&tracker, engine.session_display_segs(&sess))
			step, err := engine.session_key(&sess, engine.Key{kind = .Char, r = r})
			st.total_keys += 1
			key_idx += 1
			if err != .None {
				st.path_ok_failures += 1
				continue
			}
			st.path_ok_failures += int(step.path_ok_failures)
			if step.inserted_reading != "" {
				strings.write_string(&doc, step.inserted)
				strings.write_string(&doc_read, step.inserted_reading)
				if !engine.verify_protected_spans(step.inserted_reading, step.inserted) {
					st.protected_changed += 1
				}
				stability_tracker_record_commit(&tracker, step.inserted, step.inserted_reading)
			}
			// Sample non-final segments whenever kana was emitted (avoiding pending-consonant repetition).
			stability_tracker_sample(&tracker, engine.session_display_segs(&sess), step.pending, key_idx)
		}

		// Final Enter commits the remaining composition.
		stability_tracker_capture_pre(&tracker, engine.session_display_segs(&sess))
		fin, ferr := engine.session_key(&sess, engine.Key{kind = .Enter})
		if ferr != .None {
			st.path_ok_failures += 1
		} else {
			st.path_ok_failures += int(fin.path_ok_failures)
			if fin.inserted_reading != "" {
				strings.write_string(&doc, fin.inserted)
				strings.write_string(&doc_read, fin.inserted_reading)
				if !engine.verify_protected_spans(fin.inserted_reading, fin.inserted) {
					st.protected_changed += 1
				}
				stability_tracker_record_commit(&tracker, fin.inserted, fin.inserted_reading)
			}
		}

		// Verify reading preservation against independent kana conversion of `row.keys`.
		if as_jis_kana {
			if strings.to_string(doc_read) != row.keys {
				st.reading_mismatches += 1
			}
		} else {
			ks := kana.State{}
			want_read: strings.Builder
			strings.builder_init(&want_read)
			defer strings.builder_destroy(&want_read)
			kbuf: [32]u8
			for bi in 0 ..< len(row.keys) {
				olen, _, _ := engine.kana_feed_byte(sess.kana_rules, sess.kana_pool, &ks, row.keys[bi], kbuf[:])
				if olen > 0 do strings.write_bytes(&want_read, kbuf[:olen])
			}
			flen, _, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &ks, kbuf[:])
			if flen > 0 do strings.write_bytes(&want_read, kbuf[:flen])
			if strings.to_string(doc_read) != strings.to_string(want_read) {
				st.reading_mismatches += 1
			}
		}

		final_text := strings.to_string(doc)
		if final_text == row.expected {
			st.exact_matches += 1
		} else if check_exact {
			fmt.eprintf("typing.tsv mismatch: keys=%q got=%q want=%q\n", row.keys, final_text, row.expected)
		}

		// Measure displayed characters changed later, outside the last segment (design 16, P7, LE13).
		counts: Stability_Counts
		if trace_diffs {
			traces := make([dynamic]Sample_Diff_Trace)
			defer free_sample_diff_traces(&traces)
			leg: i64
			counts, leg = stability_tracker_diff_traces(&tracker, &traces)
			if len(traces) > 0 {
				fmt.printf("  [diff %s row=%q final=%q] new=%d legacy=%d shown=%d (%d differing samples)\n",
					name, row.keys, final_text, counts.chars_changed, leg, counts.chars_shown, len(traces))
				for tr in traces {
					fmt.printf("    key=%d [%d,%d) shown=[%s] final=[%s] new=%d old=%d boundary_only=%v\n",
						tr.key_index, tr.abs_start, tr.abs_end, tr.shown_segs, tr.final_segs,
						tr.new_changed, tr.legacy_changed, tr.boundary_only)
				}
			}
		} else {
			counts = stability_tracker_finish(&tracker)
		}
		st.non_final_chars_shown += counts.chars_shown
		st.non_final_chars_changed += counts.chars_changed
		st.boundary_only_changes += counts.boundary_changes
	}

	if st.non_final_chars_shown > 0 {
		st.changed_pct = (f64(st.non_final_chars_changed) * 100.0) / f64(st.non_final_chars_shown)
	}
	return st
}

@(private = "file")
Fuzz_Rng :: struct {
	state: u64,
}

@(private = "file")
fuzz_next :: proc(r: ^Fuzz_Rng) -> u64 {
	x := r.state
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.state = x
	return x * 2685821657736338717
}

@(private = "file")
fuzz_intn :: proc(r: ^Fuzz_Rng, n: int) -> int {
	return int(fuzz_next(r) % u64(n))
}

@(private = "file")
pop_last_rune_builder :: proc(b: ^strings.Builder) {
	s := strings.to_string(b^)
	if len(s) == 0 do return
	i := len(s) - 1
	for i > 0 && (s[i] & 0xC0) == 0x80 {
		i -= 1
	}
	resize(&b.buf, i)
}

// 100,000-key randomized reading-preservation test against the real konbu.dict (S04 #3).
@(private = "file")
run_real_dict_100k_fuzz :: proc(eng: ^engine.Engine) -> Fuzz_Stats {
	SEED :: u64(0x5EED_C0DE_2026_1004)
	NUM_KEYS :: 100_000
	fs := Fuzz_Stats{seed = SEED, keys = NUM_KEYS}

	sess, serr := engine.session_init(eng, live = true, model_off = true)
	if serr != .None do return fs
	defer engine.session_destroy(&sess)

	rng := Fuzz_Rng{state = SEED}
	oracle_doc: strings.Builder
	oracle_active: strings.Builder
	oracle_last_commit: strings.Builder
	actual_doc_reading: strings.Builder
	strings.builder_init_len_cap(&oracle_doc, 0, 131072)
	strings.builder_init_len_cap(&oracle_active, 0, 256)
	strings.builder_init_len_cap(&oracle_last_commit, 0, 256)
	strings.builder_init_len_cap(&actual_doc_reading, 0, 131072)
	defer {
		strings.builder_destroy(&oracle_doc)
		strings.builder_destroy(&oracle_active)
		strings.builder_destroy(&oracle_last_commit)
		strings.builder_destroy(&actual_doc_reading)
	}

	oracle_kana := kana.State{}
	ascii_pool := "aiueokstnhmyrwgzdbp.,-12A!?"
	jis_pool := [?]rune{'あ', 'い', 'う', 'か', 'き', 'く', 'ん', '。'}

	for step_idx in 0 ..< NUM_KEYS {
		roll := fuzz_intn(&rng, 100)
		key: engine.Key
		is_mode_toggle := false
		if roll < 64 {
			key = engine.Key{kind = .Char, r = rune(ascii_pool[fuzz_intn(&rng, len(ascii_pool))])}
		} else if roll < 70 {
			key = engine.Key{kind = .Char, r = jis_pool[fuzz_intn(&rng, len(jis_pool))]}
		} else if roll < 78 {
			key = engine.Key{kind = .Backspace}
		} else if roll < 84 {
			key = engine.Key{kind = .Enter}
		} else if roll < 89 {
			key = engine.Key{kind = .Space}
		} else if roll < 92 {
			key = engine.Key{kind = .Escape}
		} else if roll < 94 {
			key = engine.Key{kind = .Left, mods = {.Shift} if fuzz_intn(&rng, 2) == 0 else {}}
		} else if roll < 96 {
			key = engine.Key{kind = .Right, mods = {.Shift} if fuzz_intn(&rng, 2) == 0 else {}}
		} else if roll < 97 {
			key = engine.Key{kind = .Down}
		} else if roll < 98 {
			key = engine.Key{kind = .Undo}
		} else if roll < 99 {
			key = engine.Key{kind = .Commit}
		} else {
			is_mode_toggle = true
		}

		prev_mode := sess.comp.mode
		prev_live := sess.comp.live
		prev_escaped := sess.comp.escaped
		prev_reading_len := sess.comp.reading
		prev_undo := sess.comp.undo
		prev_pending_len := oracle_kana.pending_len
		prev_has_seg_cands := len(sess.seg_cands) > 0

		st: engine.Step_Output
		err: engine.Error
		if is_mode_toggle {
			st, err = engine.session_set_live(&sess, !prev_live)
		} else {
			st, err = engine.session_key(&sess, key)
		}
		if err != .None || st.path_ok_failures != 0 {
			fmt.eprintf("real-dict fuzz FAIL at step %d: err=%v path_ok_fail=%d\n", step_idx, err, st.path_ok_failures)
			return fs
		}

		if !is_mode_toggle {
			switch key.kind {
			case .Char:
				if !(prev_mode == .Choose && key.r >= '1' && key.r <= '9' && prev_has_seg_cands) {
					if prev_live && prev_mode == .Edit && !prev_escaped && prev_pending_len == 0 && len(strings.to_string(oracle_active)) > 0 {
						act_s := strings.to_string(oracle_active)
						if strings.has_suffix(act_s, "。") || strings.has_suffix(act_s, "！") ||
						   strings.has_suffix(act_s, "？") || strings.has_suffix(act_s, "!") ||
						   strings.has_suffix(act_s, "?") {
							strings.write_string(&oracle_doc, act_s)
							fs.inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
							prev_reading_len = 0
							prev_mode = .Empty
						}
					}
					if key.r >= 0 && key.r < 0x80 {
						buf: [32]u8
						olen, n_r, _ := engine.kana_feed_byte(sess.kana_rules, sess.kana_pool, &oracle_kana, u8(key.r), buf[:])
						if prev_mode == .Convert || prev_mode == .Choose {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							fs.inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
							prev_reading_len = 0
						}
						if n_r > 0 {
							if u16(n_r) > compose.MAX_READING - prev_reading_len {
								strings.write_string(&oracle_doc, strings.to_string(oracle_active))
								fs.inserted_kana += i64(prev_reading_len)
								strings.builder_reset(&oracle_active)
							}
							strings.write_bytes(&oracle_active, buf[:olen])
							fs.typed_kana += i64(n_r)
						}
					} else {
						if oracle_kana.pending_len > 0 {
							fbuf: [32]u8
							flen, fr, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
							if fr > 0 {
								if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
									strings.write_string(&oracle_doc, strings.to_string(oracle_active))
									fs.inserted_kana += i64(prev_reading_len)
									strings.builder_reset(&oracle_active)
									prev_reading_len = 0
									prev_mode = .Edit
								}
								strings.write_bytes(&oracle_active, fbuf[:flen])
								fs.typed_kana += i64(fr)
								prev_reading_len += u16(fr)
							}
						}
						rb, rl := utf8.encode_rune(key.r)
						if prev_mode == .Convert || prev_mode == .Choose || 1 > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							fs.inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, rb[:rl])
						fs.typed_kana += 1
					}
				}
			case .Backspace:
				if prev_pending_len > 0 {
					er := kana.erase(oracle_kana)
					oracle_kana = er.next
				} else if prev_mode != .Empty {
					pop_last_rune_builder(&oracle_active)
					fs.erased_kana += 1
				}
			case .Enter:
				if prev_mode != .Choose {
					if oracle_kana.pending_len > 0 {
						fbuf: [32]u8
						flen, fr, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
						if fr > 0 {
							if prev_mode == .Convert || u16(fr) > compose.MAX_READING - prev_reading_len {
								strings.write_string(&oracle_doc, strings.to_string(oracle_active))
								fs.inserted_kana += i64(prev_reading_len)
								strings.builder_reset(&oracle_active)
								prev_reading_len = 0
							}
							strings.write_bytes(&oracle_active, fbuf[:flen])
							fs.typed_kana += i64(fr)
							prev_reading_len += u16(fr)
						}
					}
					if prev_reading_len > 0 {
						act := strings.to_string(oracle_active)
						strings.builder_reset(&oracle_last_commit)
						strings.write_string(&oracle_last_commit, act)
						strings.write_string(&oracle_doc, act)
						fs.inserted_kana += i64(prev_reading_len)
						strings.builder_reset(&oracle_active)
					}
				}
			case .Space:
				if oracle_kana.pending_len > 0 {
					fbuf: [32]u8
					flen, fr, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							fs.inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						fs.typed_kana += i64(fr)
					}
				}
			case .Escape:
				oracle_kana = kana.State{}
				if prev_mode == .Edit && (!prev_live || prev_escaped) {
					fs.erased_kana += i64(prev_reading_len)
					strings.builder_reset(&oracle_active)
				}
			case .Left, .Right:
				if .Shift in key.mods && prev_mode != .Empty && !(prev_mode == .Edit && (!prev_live || prev_escaped)) && oracle_kana.pending_len > 0 {
					fbuf: [32]u8
					flen, fr, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							fs.inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						fs.typed_kana += i64(fr)
					}
				}
			case .Commit:
				if oracle_kana.pending_len > 0 {
					fbuf: [32]u8
					flen, fr, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							fs.inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						fs.typed_kana += i64(fr)
					}
				}
				if len(strings.to_string(oracle_active)) > 0 {
					act := strings.to_string(oracle_active)
					strings.write_string(&oracle_doc, act)
					fs.inserted_kana += i64(utf8.rune_count_in_string(act))
					strings.builder_reset(&oracle_active)
				}
				strings.builder_reset(&oracle_last_commit)
			case .Undo:
				if prev_mode == .Empty && prev_pending_len == 0 && prev_undo > 0 {
					lc := strings.to_string(oracle_last_commit)
					od := strings.to_string(oracle_doc)
					if strings.has_suffix(od, lc) do resize(&oracle_doc.buf, len(od) - len(lc))
					ad := strings.to_string(actual_doc_reading)
					if strings.has_suffix(ad, lc) do resize(&actual_doc_reading.buf, len(ad) - len(lc))
					strings.write_string(&oracle_active, lc)
					fs.restored_kana += i64(prev_undo)
					strings.builder_reset(&oracle_last_commit)
				}
			case .Up, .Down, .Page_Up, .Page_Down, .Pass_Mod:
			}
		}

		if st.inserted_reading != "" {
			strings.write_string(&actual_doc_reading, st.inserted_reading)
		}
		if len(strings.to_string(oracle_active)) > len(st.reading) {
			extra := len(strings.to_string(oracle_active)) - len(st.reading)
			act_s := strings.to_string(oracle_active)
			strings.write_string(&oracle_doc, act_s[:extra])
			fs.inserted_kana += i64(utf8.rune_count_in_string(act_s[:extra]))
			rem := act_s[extra:]
			copy(oracle_active.buf[:len(rem)], transmute([]u8)rem)
			resize(&oracle_active.buf, len(rem))
		}

		if strings.to_string(actual_doc_reading) != strings.to_string(oracle_doc) ||
		   st.reading != strings.to_string(oracle_active) ||
		   oracle_kana.pending_len != sess.kana_state.pending_len ||
		   fs.typed_kana + fs.restored_kana != fs.inserted_kana + fs.erased_kana + i64(sess.comp.reading) {
			fmt.eprintf("real-dict fuzz FAIL at step %d: reading mismatch (act=%q want=%q)\n",
				step_idx, st.reading, strings.to_string(oracle_active))
			return fs
		}
	}

	fin, ferr := engine.session_key(&sess, engine.Key{kind = .Commit})
	if ferr != .None do return fs
	if fin.inserted_reading != "" {
		strings.write_string(&actual_doc_reading, fin.inserted_reading)
	}
	if oracle_kana.pending_len > 0 {
		fbuf: [32]u8
		flen, _, _ := engine.kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
		strings.write_bytes(&oracle_active, fbuf[:flen])
	}
	strings.write_string(&oracle_doc, strings.to_string(oracle_active))
	fs.passed = (strings.to_string(actual_doc_reading) == strings.to_string(oracle_doc))
	return fs
}

run_typing_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	eval_dir := "eval"
	out_path := ".raven/eval/typing.json"
	trace_diffs := false
	experimental := false

	i := 0
	for i < len(args) {
		switch args[i] {
		case "--dict":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			dict_path = args[i + 1]
			i += 2
		case "--eval-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			eval_dir = args[i + 1]
			i += 2
		case "--out":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			out_path = args[i + 1]
			i += 2
		case "--trace-stability":
			trace_diffs = true
			i += 1
		case "--experimental":
			experimental = true
			i += 1
		case:
			print_usage()
			os.exit(2)
		}
	}

	// Validate evaluation datasets before opening dictionary or publishing reports (LE12).
	typing_path, jerr1 := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	if jerr1 != .None { os.exit(1) }
	defer delete(typing_path)
	want_typing_rows := 0 if experimental else CANONICAL_TYPING_ROWS
	typing_rows, typing_buf, tok := load_typing_tsv(typing_path, want_typing_rows)
	if !tok {
		os.exit(1)
	}
	defer {
		delete(typing_rows)
		delete(typing_buf)
	}

	mozc_path, jerr2 := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	if jerr2 != .None { os.exit(1) }
	defer delete(mozc_path)
	want_mozc_rows := 0 if experimental else CANONICAL_MOZC_ROWS
	mozc_rows, mozc_buf, mok := load_typing_tsv(mozc_path, want_mozc_rows)
	if !mok {
		os.exit(1)
	}
	defer {
		delete(mozc_rows)
		delete(mozc_buf)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		os.exit(1)
	}
	defer dictfile.close(&df)

	eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("engine.init failed: %v\n", eerr)
		os.exit(1)
	}
	defer engine.destroy(&eng)

	// 1. Full Mozc romaji table verification.
	rom_stats := verify_mozc_romaji_table(df.v)

	// 2. Evaluate eval/typing.tsv (romaji live conversion).
	typing_stats := evaluate_typing_set("typing", typing_rows[:], &eng, false, true, trace_diffs)

	// 3. Also measure live conversion stability across all 307 Mozc evaluation rows (JIS kana input).
	mozc_stats := evaluate_typing_set("mozc_live", mozc_rows[:], &eng, true, false, trace_diffs)

	// 4. 100,000-key randomized reading-preservation fuzz on the real konbu.dict.
	fuzz_stats := run_real_dict_100k_fuzz(&eng)

	// 5. Evaluate gates & targets (design 16, S04 acceptance criteria).
	gate_romaji := rom_stats.total_rules > 0 && rom_stats.rules_passed == rom_stats.total_rules && rom_stats.edge_cases_ok
	gate_exact := typing_stats.rows > 0 && typing_stats.exact_matches == typing_stats.rows
	gate_stability := typing_stats.non_final_chars_shown > 0 && typing_stats.changed_pct <= 10.0
	target_stability := typing_stats.non_final_chars_shown > 0 && typing_stats.changed_pct <= 5.0
	gate_zero_reading := typing_stats.reading_mismatches == 0 && mozc_stats.reading_mismatches == 0
	gate_zero_protected := typing_stats.protected_changed == 0 && mozc_stats.protected_changed == 0
	gate_zero_path_ok := typing_stats.path_ok_failures == 0 && mozc_stats.path_ok_failures == 0
	gate_fuzz := fuzz_stats.passed

	all_passed := gate_romaji && gate_exact && gate_stability &&
		gate_zero_reading && gate_zero_protected && gate_zero_path_ok && gate_fuzz

	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)

	dataset_mode := "experimental" if experimental else "canonical"
	fmt.sbprintln(&jb, "{")
	fmt.sbprintf(&jb, "  \"dataset_mode\": \"%s\",\n", dataset_mode)
	fmt.sbprintf(&jb, "  \"dict_path\": \"%s\",\n", dict_path)
	fmt.sbprintln(&jb, "  \"romaji\": {")
	fmt.sbprintf(&jb, "    \"total_rules\": %d,\n", rom_stats.total_rules)
	fmt.sbprintf(&jb, "    \"rules_passed\": %d,\n", rom_stats.rules_passed)
	fmt.sbprintf(&jb, "    \"edge_cases_ok\": %v\n", rom_stats.edge_cases_ok)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"typing\": {")
	fmt.sbprintf(&jb, "    \"rows\": %d,\n", typing_stats.rows)
	fmt.sbprintf(&jb, "    \"exact_matches\": %d,\n", typing_stats.exact_matches)
	fmt.sbprintf(&jb, "    \"total_keys\": %d,\n", typing_stats.total_keys)
	fmt.sbprintf(&jb, "    \"non_final_chars_shown\": %d,\n", typing_stats.non_final_chars_shown)
	fmt.sbprintf(&jb, "    \"non_final_chars_changed\": %d,\n", typing_stats.non_final_chars_changed)
	fmt.sbprintf(&jb, "    \"boundary_only_changes\": %d,\n", typing_stats.boundary_only_changes)
	fmt.sbprintf(&jb, "    \"changed_pct\": %.2f,\n", typing_stats.changed_pct)
	fmt.sbprintf(&jb, "    \"reading_mismatches\": %d,\n", typing_stats.reading_mismatches)
	fmt.sbprintf(&jb, "    \"protected_changed\": %d,\n", typing_stats.protected_changed)
	fmt.sbprintf(&jb, "    \"path_ok_failures\": %d\n", typing_stats.path_ok_failures)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"mozc_live\": {")
	fmt.sbprintf(&jb, "    \"rows\": %d,\n", mozc_stats.rows)
	fmt.sbprintf(&jb, "    \"total_keys\": %d,\n", mozc_stats.total_keys)
	fmt.sbprintf(&jb, "    \"non_final_chars_shown\": %d,\n", mozc_stats.non_final_chars_shown)
	fmt.sbprintf(&jb, "    \"non_final_chars_changed\": %d,\n", mozc_stats.non_final_chars_changed)
	fmt.sbprintf(&jb, "    \"boundary_only_changes\": %d,\n", mozc_stats.boundary_only_changes)
	fmt.sbprintf(&jb, "    \"changed_pct\": %.2f,\n", mozc_stats.changed_pct)
	fmt.sbprintf(&jb, "    \"reading_mismatches\": %d,\n", mozc_stats.reading_mismatches)
	fmt.sbprintf(&jb, "    \"protected_changed\": %d,\n", mozc_stats.protected_changed)
	fmt.sbprintf(&jb, "    \"path_ok_failures\": %d\n", mozc_stats.path_ok_failures)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"fuzz_100k\": {")
	fmt.sbprintf(&jb, "    \"seed\": \"0x%x\",\n", fuzz_stats.seed)
	fmt.sbprintf(&jb, "    \"keys\": %d,\n", fuzz_stats.keys)
	fmt.sbprintf(&jb, "    \"typed_kana\": %d,\n", fuzz_stats.typed_kana)
	fmt.sbprintf(&jb, "    \"inserted_kana\": %d,\n", fuzz_stats.inserted_kana)
	fmt.sbprintf(&jb, "    \"erased_kana\": %d,\n", fuzz_stats.erased_kana)
	fmt.sbprintf(&jb, "    \"restored_kana\": %d,\n", fuzz_stats.restored_kana)
	fmt.sbprintf(&jb, "    \"passed\": %v\n", fuzz_stats.passed)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"gates\": {")
	fmt.sbprintf(&jb, "    \"romaji_all_rules_pass\": %v,\n", gate_romaji)
	fmt.sbprintf(&jb, "    \"typing_tsv_exact_match\": %v,\n", gate_exact)
	fmt.sbprintf(&jb, "    \"live_changed_le_10pct\": %v,\n", gate_stability)
	fmt.sbprintf(&jb, "    \"live_changed_target_5pct\": \"%s\",\n", "met" if target_stability else "missed")
	fmt.sbprintf(&jb, "    \"zero_reading_mismatch\": %v,\n", gate_zero_reading)
	fmt.sbprintf(&jb, "    \"zero_protected_changed\": %v,\n", gate_zero_protected)
	fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", gate_zero_path_ok)
	fmt.sbprintf(&jb, "    \"fuzz_100k_passed\": %v,\n", gate_fuzz)
	fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_passed)
	fmt.sbprintln(&jb, "  }")
	fmt.sbprintln(&jb, "}")

	json_str := strings.to_string(jb)
	if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
		fmt.eprintf("failed to write report %s: %v\n", out_path, werr)
		os.exit(1)
	}

	fmt.printf("dataset_mode: %s\n", dataset_mode)
	fmt.printf("romaji table: %d/%d rules passed, edge_cases=%v\n",
		rom_stats.rules_passed, rom_stats.total_rules, rom_stats.edge_cases_ok)
	fmt.printf("eval/typing.tsv: %d/%d exact, keys=%d, non-final changed=%d/%d (%.2f%%; gate <= 10%%: %s; target <= 5%%: %s)\n",
		typing_stats.exact_matches, typing_stats.rows, typing_stats.total_keys,
		typing_stats.non_final_chars_changed, typing_stats.non_final_chars_shown, typing_stats.changed_pct,
		"PASS" if gate_stability else "FAIL", "met" if target_stability else "missed")
	fmt.printf("eval/mozc.tsv (live kana, info): rows=%d, keys=%d, non-final changed=%d/%d (%.2f%%)\n",
		mozc_stats.rows, mozc_stats.total_keys,
		mozc_stats.non_final_chars_changed, mozc_stats.non_final_chars_shown, mozc_stats.changed_pct)
	fmt.printf("fuzz 100k (real dict): seed=0x%x keys=%d typed=%d inserted=%d erased=%d restored=%d passed=%v\n",
		fuzz_stats.seed, fuzz_stats.keys, fuzz_stats.typed_kana, fuzz_stats.inserted_kana,
		fuzz_stats.erased_kana, fuzz_stats.restored_kana, fuzz_stats.passed)
	fmt.printf("report written: %s\n", out_path)

	if !all_passed {
		os.exit(1)
	}
}

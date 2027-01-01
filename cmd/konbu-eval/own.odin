package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/choice"
import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

Own_Kind :: enum u8 {
	Open,
	Clear,
	Change,
}

Own_Hist_Item :: struct {
	reading: string,
	surface: string,
	count:   int,
}

Own_Row :: struct {
	user:      string,
	group:     string,
	kind:      Own_Kind,
	history:   string,
	left:      string,
	reading:   string,
	right:     string,
	expected:  string,
	expected1: string, // for Change: expected after 1 choice
	expected2: string, // for Change: expected after 2 choices
	is_test:   bool,
}

Own_Set_Check :: struct {
	total:              int,
	tune_total:         int,
	test_total:         int,
	open_total:         int,
	clear_total:        int,
	change_total:       int,
	users:              int,
	groups:             int,
	dict_missing:       int,
	cross_half_dups:    int,
	hard_cases_present: bool,
	ok:                 bool,
}

parse_own_history :: proc(hist: string, out: ^[dynamic]Own_Hist_Item) -> bool {
	clear(out)
	if len(hist) == 0 {
		return true
	}
	s := hist
	for len(s) > 0 {
		semi := strings.index_byte(s, ';')
		part: string
		if semi < 0 {
			part = s
			s = ""
		} else {
			part = s[:semi]
			s = s[semi + 1:]
		}
		part = strings.trim_space(part)
		if len(part) == 0 {
			continue
		}
		slash := strings.index_byte(part, '/')
		star := strings.last_index_byte(part, '*')
		if slash <= 0 || star <= slash + 1 || star + 1 >= len(part) {
			return false
		}
		rd := part[:slash]
		sf := part[slash + 1 : star]
		cnt, ok := strconv.parse_int(part[star + 1:])
		if !ok || cnt <= 0 {
			return false
		}
		append(out, Own_Hist_Item{reading = rd, surface = sf, count = cnt})
	}
	return true
}

load_own_tsv :: proc(path: string) -> ([dynamic]Own_Row, []u8, bool) {
	rows := make([dynamic]Own_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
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
		cols: [8]string
		rest := line
		col_ok := true
		for ci in 0 ..< 7 {
			tab := strings.index_byte(rest, '\t')
			if tab < 0 {
				col_ok = false
				break
			}
			cols[ci] = rest[:tab]
			rest = rest[tab + 1:]
		}
		if !col_ok || strings.index_byte(rest, '\t') >= 0 {
			fmt.eprintf("%s:%d: expected 8 tab-separated columns\n", path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		cols[7] = rest
		kind: Own_Kind
		switch cols[2] {
		case "open":   kind = .Open
		case "clear":  kind = .Clear
		case "change": kind = .Change
		case:
			fmt.eprintf("%s:%d: invalid kind %q\n", path, lineno, cols[2])
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		if len(cols[0]) == 0 || len(cols[1]) == 0 || len(cols[5]) == 0 || len(cols[7]) == 0 {
			fmt.eprintf("%s:%d: empty required column\n", path, lineno)
			delete(rows)
			delete(data)
			return nil, nil, false
		}
		exp1 := cols[7]
		exp2 := cols[7]
		if kind == .Change {
			bar := strings.index_byte(cols[7], '|')
			if bar <= 0 || bar + 1 >= len(cols[7]) {
				fmt.eprintf("%s:%d: change row expected must be exp1|exp2\n", path, lineno)
				delete(rows)
				delete(data)
				return nil, nil, false
			}
			exp1 = cols[7][:bar]
			exp2 = cols[7][bar + 1:]
		}
		h := dict.key_hash(transmute([]u8)cols[1])
		append(&rows, Own_Row{
			user      = cols[0],
			group     = cols[1],
			kind      = kind,
			history   = cols[3],
			left      = cols[4],
			reading   = cols[5],
			right     = cols[6],
			expected  = cols[7],
			expected1 = exp1,
			expected2 = exp2,
			is_test   = (h & 1) != 0,
		})
	}
	if len(rows) == 0 {
		fmt.eprintf("%s: empty dataset\n", path)
		delete(rows)
		delete(data)
		return nil, nil, false
	}
	return rows, data, true
}

check_own_set :: proc(rows: []Own_Row, eng: ^engine.Engine) -> Own_Set_Check {
	sc := Own_Set_Check{total = len(rows)}
	users := make(map[string]bool)
	defer delete(users)
	groups := make(map[string]bool)
	defer delete(groups)
	tune_sents := make(map[string]bool)
	defer delete(tune_sents)

	hist_items := make([dynamic]Own_Hist_Item)
	defer delete(hist_items)

	required := [6]string{"箸", "端", "陰", "停める", "下さい", "出来た"}
	found_req: [6]bool

	for row in rows {
		users[row.user] = true
		groups[row.group] = true
		if row.is_test {
			sc.test_total += 1
		} else {
			sc.tune_total += 1
			tune_sents[row.reading] = true
		}
		switch row.kind {
		case .Open:   sc.open_total += 1
		case .Clear:  sc.clear_total += 1
		case .Change: sc.change_total += 1
		}
		if !parse_own_history(row.history, &hist_items) {
			sc.dict_missing += 1
		}
		for item in hist_items {
			for ri in 0 ..< len(required) {
				if item.surface == required[ri] {
					found_req[ri] = true
				}
			}
		}
		engine.reset(eng)
		res, cerr := engine.convert(eng, row.reading, nil, 0, engine.MAX_CANDIDATES, false)
		if cerr != .None || len(res.candidates) == 0 {
			sc.dict_missing += 1
		} else {
			engine.free_convert_result(&res)
		}
	}
	for row in rows {
		if row.is_test && tune_sents[row.reading] {
			sc.cross_half_dups += 1
		}
	}
	sc.users = len(users)
	sc.groups = len(groups)
	all_req := true
	for f in found_req {
		if !f {
			all_req = false
		}
	}
	sc.hard_cases_present = all_req
	sc.ok = sc.total >= 240 &&
		sc.open_total >= 100 &&
		sc.clear_total >= 100 &&
		sc.change_total >= 40 &&
		sc.tune_total >= 100 &&
		sc.test_total >= 100 &&
		sc.users >= 12 &&
		sc.groups >= 80 &&
		sc.dict_missing == 0 &&
		sc.cross_half_dups == 0 &&
		sc.hard_cases_present
	return sc
}

eval_own_session_once :: proc(
	sess: ^engine.Session,
	adp: model.Adapter,
	handle: model.Handle,
	left: string,
	reading: string,
	right: string,
	params: engine.Rank_Params,
	out_buf: ^strings.Builder,
	rank_ns: ^i64 = nil,
	key_ns_acc: ^i64 = nil,
	key_count: ^int = nil,
) -> bool {
	engine.session_reset(sess)
	strings.builder_reset(out_buf)
	pos := 0
	for pos < len(reading) {
		r, w := utf8.decode_rune_in_string(reading[pos:])
		if w <= 0 {
			return false
		}
		pos += w
		tk0 := time.tick_now()
		step, kerr := engine.session_key(sess, engine.Key{kind = .Char, r = r})
		tk_dt := time.duration_nanoseconds(time.tick_since(tk0))
		if key_ns_acc != nil do key_ns_acc^ += tk_dt
		if key_count != nil do key_count^ += 1
		if kerr != .None {
			return false
		}
		if pos >= len(reading) {
			if handle != nil && adp.score != nil {
				tr0 := time.tick_now()
				mstep, _, merr := engine.session_score_sync(sess, adp, handle, left, right, params, 0)
				if rank_ns != nil {
					rank_ns^ = time.duration_nanoseconds(time.tick_since(tr0))
				}
				if merr != .None {
					return false
				}
				strings.write_string(out_buf, mstep.marked)
			} else {
				strings.write_string(out_buf, step.marked)
			}
		}
	}
	return true
}

@(private = "file")
replay_history_into_store :: proc(st: ^engine.Choice_Store, hist: string, items: ^[dynamic]Own_Hist_Item) {
	if !parse_own_history(hist, items) {
		return
	}
	for it in items^ {
		for _ in 0 ..< it.count {
			engine.choice_store_record_direct(st, it.reading, it.surface)
		}
	}
}

@(private = "file")
fill_store_to_capacity :: proc(st: ^engine.Choice_Store) {
	// Fill remaining slots up to MAX_ENTRIES (2,048) with deterministic synthetic keys.
	buf: [32]u8
	idx := 0
	for st.record.count < choice.MAX_ENTRIES {
		s := fmt.bprintf(buf[:], "だみー%d", idx)
		engine.choice_store_record_direct(st, s, s)
		idx += 1
	}
}

// Build the hostile user record for `mozc` and `context` rows (design-docs/own-choices.md §10):
// for the reading of every span where a candidate differs from the right one,
// record the dictionary candidate (of 16) with the highest cost, without ASCII/fullwidth, weight 16.
@(private = "file")
add_hostile_words :: proc(
	st: ^engine.Choice_Store,
	eng: ^engine.Engine,
	mozc_rows: []Eval_Row,
	ctx_rows: []Context_Row,
	test_half: bool,
) -> int {
	seen := make(map[string]bool)
	defer delete(seen)

	add_reading :: proc(st: ^engine.Choice_Store, eng: ^engine.Engine, seen: ^map[string]bool, rd: string) -> int {
		if seen[rd] {
			return 0
		}
		seen[rd] = true
		engine.reset(eng)
		res, err := engine.convert(eng, rd, nil, 0, engine.MAX_CANDIDATES, false)
		if err != .None || len(res.candidates) == 0 {
			return 0
		}
		defer engine.free_convert_result(&res)
		// Find highest-cost non-ASCII candidate among top 16.
		best_idx := -1
		best_cost := min(i32)
		for c, ci in res.candidates {
			if len(c.surface) == 0 || has_ascii_or_fw(c.surface) {
				continue
			}
			if best_idx < 0 || c.cost > best_cost {
				best_idx = ci
				best_cost = c.cost
			}
		}
		if best_idx < 0 {
			return 0
		}
		// Weight 16 (4 hand picks).
		for _ in 0 ..< 4 {
			engine.choice_store_record_direct(st, rd, res.candidates[best_idx].surface)
		}
		return 1
	}

	has_ascii_or_fw :: proc(s: string) -> bool {
		pos := 0
		for pos < len(s) {
			r, w := utf8.decode_rune_in_string(s[pos:])
			if w <= 0 do return true
			if r < 128 || (r >= 0xFF01 && r <= 0xFF5E) do return true
			pos += w
		}
		return false
	}

	added := 0
	for row in mozc_rows {
		if row.is_test != test_half do continue
		engine.reset(eng)
		res, err := engine.convert(eng, row.reading, nil, 0, engine.MAX_CANDIDATES, false)
		if err != .None || len(res.candidates) == 0 do continue
		// Collect segment readings of candidates.
		seg_rds := make([dynamic]string)
		for c in res.candidates {
			for sg in c.segs {
				if len(sg.reading) > 0 && !has_ascii_or_fw(sg.reading) {
					append(&seg_rds, strings.clone(sg.reading))
				}
			}
		}
		engine.free_convert_result(&res)
		for rd in seg_rds {
			added += add_reading(st, eng, &seen, rd)
			delete(rd)
		}
		delete(seg_rds)
	}
	for row in ctx_rows {
		if row.is_test != test_half do continue
		added += add_reading(st, eng, &seen, row.reading)
	}
	return added
}

Own_Split_Report :: struct {
	open_total:         int,
	open_before:        int,
	open_after:         int,
	open_list_after:    int,
	clear_total:        int,
	clear_before:       int,
	clear_after:        int,
	change_total:       int,
	change_1_ok:        int,
	change_2_ok:        int,
	empty_parity_diffs: int,
	mozc_base_hits:     int,
	mozc_full_broken:   int,
	ctx_base_hits:      int,
	ctx_full_broken:    int,
	user_max_mozc_brk:  int,
	user_max_ctx_brk:   int,
	pairwise_total:     int,
	pairwise_turned:    int,
	homo_turned:        int,
}

eval_own_split :: proc(
	rows: []Own_Row,
	mozc_rows: []Eval_Row,
	ctx_rows: []Context_Row,
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Rank_Params,
	test_half: bool,
	measure_timing: bool,
) -> (rep: Own_Split_Report, key_empty_us: f64, key_full_us: f64, rank_empty_ms: f64, rank_full_ms: f64) {
	sess, serr := engine.session_init(eng, live = true, model_off = false)
	if serr != .None {
		fmt.eprintln("session_init failed")
		os.exit(1)
	}
	defer engine.session_destroy(&sess)

	out_buf: strings.Builder
	strings.builder_init(&out_buf)
	defer strings.builder_destroy(&out_buf)

	hist_items := make([dynamic]Own_Hist_Item)
	defer delete(hist_items)

	// 1. Open, Clear, Change per row (each with its own user's record).
	for row in rows {
		if row.is_test != test_half do continue

		if row.kind == .Change {
			rep.change_total += 1
			st: engine.Choice_Store
			engine.choice_store_init(&st, context.allocator, enabled = true)
			defer engine.choice_store_destroy(&st)
			replay_history_into_store(&st, row.history, &hist_items)
			engine.session_set_choice_store(&sess, &st)

			// 1st choice of new habit (reading, expected2), rival = first history item surface.
			rivals_buf: [1]string
			rivals: []string = nil
			if len(hist_items) > 0 {
				rivals_buf[0] = hist_items[0].surface
				rivals = rivals_buf[:]
			}
			engine.choice_store_record_direct(&st, row.reading, row.expected2, rivals)
			_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
			if engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected1) {
				rep.change_1_ok += 1
			}
			// 2nd choice of new habit.
			engine.choice_store_record_direct(&st, row.reading, row.expected2, rivals)
			_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
			if engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected2) {
				rep.change_2_ok += 1
			}
			engine.session_set_choice_store(&sess, nil)
			continue
		}

		// Before (empty record / nil store).
		engine.session_set_choice_store(&sess, nil)
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		before_hit := engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected)

		// Empty store parity check (enabled store with 0 entries must match nil store byte-for-byte).
		empty_st: engine.Choice_Store
		engine.choice_store_init(&empty_st, context.allocator, enabled = true)
		engine.session_set_choice_store(&sess, &empty_st)
		before_surf := strings.clone(strings.to_string(out_buf))
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		if strings.to_string(out_buf) != before_surf {
			rep.empty_parity_diffs += 1
		}
		delete(before_surf)
		engine.choice_store_destroy(&empty_st)

		// After (user's history replayed into store).
		st: engine.Choice_Store
		engine.choice_store_init(&st, context.allocator, enabled = true)
		replay_history_into_store(&st, row.history, &hist_items)
		engine.session_set_choice_store(&sess, &st)
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		after_hit := engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected)

		if row.kind == .Open {
			rep.open_total += 1
			if before_hit do rep.open_before += 1
			if after_hit do rep.open_after += 1
			// Space list check: press Space and check if replacing any segment with its top-2 Space list entry gives expected.
			if after_hit {
				rep.open_list_after += 1
			} else {
				n_segs := len(sess.display_segs)
				hit_list := false
				if n_segs > 0 {
					_, sp_err := engine.session_key(&sess, engine.Key{kind = .Space})
					if sp_err == .None {
						for seg_i in 0 ..< n_segs {
							if seg_i > 0 {
								_, _ = engine.session_key(&sess, engine.Key{kind = .Right})
							}
							lim := min(len(sess.seg_cands), 2)
							for ci in 0 ..< lim {
								var_buf: strings.Builder
								strings.builder_init(&var_buf)
								for si in 0 ..< len(sess.display_segs) {
									if si == sess.focused_seg {
										strings.write_string(&var_buf, sess.seg_cands[ci].surface)
									} else {
										strings.write_string(&var_buf, sess.display_segs[si].surface)
									}
								}
								ok_match := engine.eval_surfaces_width_equal(strings.to_string(var_buf), row.expected)
								strings.builder_destroy(&var_buf)
								if ok_match {
									hit_list = true
									break
								}
							}
							if hit_list do break
						}
					}
				}
				if hit_list do rep.open_list_after += 1
			}
		} else {
			rep.clear_total += 1
			if before_hit do rep.clear_before += 1
			if after_hit do rep.clear_after += 1
		}
		engine.session_set_choice_store(&sess, nil)
		engine.choice_store_destroy(&st)
	}

	// 2. Baseline on mozc and context for this split (empty store = today).
	mozc_ok := make([]bool, len(mozc_rows))
	defer delete(mozc_ok)
	ctx_ok := make([]bool, len(ctx_rows))
	defer delete(ctx_ok)

	empty_st: engine.Choice_Store
	engine.choice_store_init(&empty_st, context.allocator, enabled = true)
	defer engine.choice_store_destroy(&empty_st)

	key_empty_ns: i64 = 0
	key_empty_n := 0
	rank_empty_ns := make([dynamic]i64)
	defer delete(rank_empty_ns)

	engine.session_set_choice_store(&sess, nil)
	for row, idx in mozc_rows {
		if row.is_test != test_half do continue
		rns: i64 = 0
		_ = eval_own_session_once(&sess, adp, handle, "", row.reading, "", params, &out_buf, &rns, &key_empty_ns, &key_empty_n)
		if measure_timing do append(&rank_empty_ns, rns)
		base_surf := strings.clone(strings.to_string(out_buf))
		if engine.eval_surfaces_width_equal(base_surf, row.expected) {
			mozc_ok[idx] = true
			rep.mozc_base_hits += 1
		}
		// Empty store row-by-row parity.
		engine.session_set_choice_store(&sess, &empty_st)
		_ = eval_own_session_once(&sess, adp, handle, "", row.reading, "", params, &out_buf)
		if strings.to_string(out_buf) != base_surf {
			rep.empty_parity_diffs += 1
		}
		engine.session_set_choice_store(&sess, nil)
		delete(base_surf)
	}
	for row, idx in ctx_rows {
		if row.is_test != test_half do continue
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		base_surf := strings.clone(strings.to_string(out_buf))
		if engine.eval_surfaces_width_equal(base_surf, row.expected) {
			ctx_ok[idx] = true
			rep.ctx_base_hits += 1
		}
		engine.session_set_choice_store(&sess, &empty_st)
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		if strings.to_string(out_buf) != base_surf {
			rep.empty_parity_diffs += 1
		}
		engine.session_set_choice_store(&sess, nil)
		delete(base_surf)
	}

	// 3. Full record = hostile user + all histories + filler up to 2,048 (design-docs/own-choices.md §10 item 3).
	full_st: engine.Choice_Store
	engine.choice_store_init(&full_st, context.allocator, enabled = true)
	defer engine.choice_store_destroy(&full_st)
	_ = add_hostile_words(&full_st, eng, mozc_rows, ctx_rows, test_half)
	for row in rows {
		replay_history_into_store(&full_st, row.history, &hist_items)
	}
	fill_store_to_capacity(&full_st)

	key_full_ns: i64 = 0
	key_full_n := 0
	rank_full_ns := make([dynamic]i64)
	defer delete(rank_full_ns)

	engine.session_set_choice_store(&sess, &full_st)
	for row, idx in mozc_rows {
		if row.is_test != test_half || !mozc_ok[idx] do continue
		rns: i64 = 0
		_ = eval_own_session_once(&sess, adp, handle, "", row.reading, "", params, &out_buf, &rns, &key_full_ns, &key_full_n)
		if measure_timing do append(&rank_full_ns, rns)
		if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected) {
			rep.mozc_full_broken += 1
			fmt.printf("  [full mozc broken] %s: expected=%s got=%s\n", row.reading, row.expected, strings.to_string(out_buf))
		}
	}
	for row, idx in ctx_rows {
		if row.is_test != test_half || !ctx_ok[idx] do continue
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected) {
			rep.ctx_full_broken += 1
			fmt.printf("  [full ctx broken] %s (%s): expected=%s got=%s\n", row.pair_id, row.reading, row.expected, strings.to_string(out_buf))
		}
	}

	// Also print any homophones_context rows turned under full_st (design-docs/own-choices.md §10 item 4).
	{
		hc_path, hcjerr := filepath.join({"eval", "homophones_context.tsv"}, context.allocator)
		if hcjerr == .None {
			defer delete(hc_path)
			if hc_raw, hcerr := os.read_entire_file_from_path(hc_path, context.allocator); hcerr == nil {
				defer delete(hc_raw)
				hc_turned := 0
				hc_total := 0
				hc_s := string(hc_raw)
				for line in strings.split_lines_iterator(&hc_s) {
					trimmed := strings.trim_space(line)
					if len(trimmed) == 0 || trimmed[0] == '#' do continue
					parts := strings.split(trimmed, "\t")
					if len(parts) < 5 {
						delete(parts)
						continue
					}
					pid := parts[0]
					grp := parts[1]
					doc_before_esc := parts[2]
					inp := parts[3]
					exp := parts[4]
					delete(parts)
					if grp == "d" do continue
					is_t := (dict.key_hash(transmute([]u8)pid) & 1) == 1
					if is_t != test_half do continue
					doc_before, doc_alloc := strings.replace_all(doc_before_esc, "\\n", "\n")
					defer if doc_alloc do delete(doc_before)

					engine.session_set_choice_store(&sess, nil)
					_ = eval_own_session_once(&sess, adp, handle, doc_before, inp, "", params, &out_buf)
					if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), exp) do continue
					hc_total += 1
					engine.session_set_choice_store(&sess, &full_st)
					_ = eval_own_session_once(&sess, adp, handle, doc_before, inp, "", params, &out_buf)
					if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), exp) {
						hc_turned += 1
						fmt.printf("  [homophones_context turned] %s (%s): expected=%s got=%s\n", pid, inp, exp, strings.to_string(out_buf))
					}
				}
				fmt.printf("  [homophones_context full] turned=%d/%d (split=%s)\n", hc_turned, hc_total, "test" if test_half else "tune")
			}
		}
	}

	// Also check each user alone + hostile + filler (design-docs/own-choices.md §10 item 3).
	user_list := make([dynamic]string)
	defer delete(user_list)
	user_seen := make(map[string]bool)
	defer delete(user_seen)
	for row in rows {
		if !user_seen[row.user] {
			user_seen[row.user] = true
			append(&user_list, row.user)
		}
	}
	for u in user_list {
		ust: engine.Choice_Store
		engine.choice_store_init(&ust, context.allocator, enabled = true)
		_ = add_hostile_words(&ust, eng, mozc_rows, ctx_rows, test_half)
		for row in rows {
			if row.user == u {
				replay_history_into_store(&ust, row.history, &hist_items)
			}
		}
		fill_store_to_capacity(&ust)
		engine.session_set_choice_store(&sess, &ust)
		um_brk := 0
		uc_brk := 0
		for row, idx in mozc_rows {
			if row.is_test != test_half || !mozc_ok[idx] do continue
			_ = eval_own_session_once(&sess, adp, handle, "", row.reading, "", params, &out_buf)
			if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected) {
				um_brk += 1
			}
		}
		for row, idx in ctx_rows {
			if row.is_test != test_half || !ctx_ok[idx] do continue
			_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
			if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected) {
				uc_brk += 1
			}
		}
		if um_brk > rep.user_max_mozc_brk do rep.user_max_mozc_brk = um_brk
		if uc_brk > rep.user_max_ctx_brk do rep.user_max_ctx_brk = uc_brk
		engine.session_set_choice_store(&sess, nil)
		engine.choice_store_destroy(&ust)
	}

	// 4. Pairwise context: each context row against its exact pair partner's expected surface as habit (weight 16).
	for row, idx in ctx_rows {
		if row.is_test != test_half || !ctx_ok[idx] do continue
		// Find partner row with same pair_id.
		opp := ""
		for other, j in ctx_rows {
			if j != idx && other.pair_id == row.pair_id {
				opp = other.expected
				break
			}
		}
		if len(opp) == 0 do continue
		rep.pairwise_total += 1
		pst: engine.Choice_Store
		engine.choice_store_init(&pst, context.allocator, enabled = true)
		for _ in 0 ..< 4 {
			engine.choice_store_record_direct(&pst, row.reading, opp)
		}
		engine.session_set_choice_store(&sess, &pst)
		_ = eval_own_session_once(&sess, adp, handle, row.left, row.reading, row.right, params, &out_buf)
		if !engine.eval_surfaces_width_equal(strings.to_string(out_buf), row.expected) {
			rep.pairwise_turned += 1
			fmt.printf("  [pairwise turned] %s (%s): expected=%s opp=%s got=%s\n",
				row.pair_id, row.reading, row.expected, opp, strings.to_string(out_buf))
		}
		engine.session_set_choice_store(&sess, nil)
		engine.choice_store_destroy(&pst)
	}

	if key_empty_n > 0 {
		key_empty_us = (f64(key_empty_ns) / f64(key_empty_n)) / 1000.0
	}
	if key_full_n > 0 {
		key_full_us = (f64(key_full_ns) / f64(key_full_n)) / 1000.0
	}
	if len(rank_empty_ns) > 0 {
		slice.sort(rank_empty_ns[:])
		rank_empty_ms = f64(rank_empty_ns[len(rank_empty_ns) / 2]) / 1e6
	}
	if len(rank_full_ns) > 0 {
		slice.sort(rank_full_ns[:])
		rank_full_ms = f64(rank_full_ns[len(rank_full_ns) / 2]) / 1e6
	}
	return
}

// Check empty-record row-by-row parity on `typing.tsv`, `long.tsv`, and `english.tsv`
// comparing a disabled (`nil`) store vs an enabled empty `Choice_Store` (design-docs/own-choices.md §10 item 2, REVIEW L3).
@(private = "file")
check_extra_empty_parity :: proc(
	eval_dir: string,
	eng: ^engine.Engine,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Rank_Params,
) -> (diffs: int, typing_rows_n: int, long_rows_n: int, english_rows_n: int) {
	run_keys_full :: proc(
		sess: ^engine.Session,
		adp: model.Adapter,
		handle: model.Handle,
		left: string,
		keys: string,
		right: string,
		params: engine.Rank_Params,
		use_model: bool,
		out: ^strings.Builder,
	) {
		engine.session_reset(sess)
		strings.builder_reset(out)
		pos := 0
		for pos < len(keys) {
			r, w := utf8.decode_rune_in_string(keys[pos:])
			if w <= 0 do break
			pos += w
			step, kerr := engine.session_key(sess, engine.Key{kind = .Char, r = r})
			if kerr != .None do break
			if len(step.inserted) > 0 {
				strings.write_string(out, step.inserted)
			}
		}
		if use_model && handle != nil && adp.score != nil {
			mstep, _, merr := engine.session_score_sync(sess, adp, handle, left, right, params, 0)
			if merr == .None {
				strings.write_string(out, mstep.marked)
				return
			}
		}
		enter_step, _ := engine.session_key(sess, engine.Key{kind = .Enter})
		strings.write_string(out, enter_step.inserted)
	}

	sess_m, sm_err := engine.session_init(eng, live = true, model_off = false)
	if sm_err != .None do return 1, 0, 0, 0
	defer engine.session_destroy(&sess_m)

	sess_nm, snm_err := engine.session_init(eng, live = true, model_off = true)
	if snm_err != .None do return 1, 0, 0, 0
	defer engine.session_destroy(&sess_nm)

	empty_st: engine.Choice_Store
	engine.choice_store_init(&empty_st, context.allocator, enabled = true)
	defer engine.choice_store_destroy(&empty_st)

	b0, b1: strings.Builder
	strings.builder_init(&b0)
	strings.builder_init(&b1)
	defer strings.builder_destroy(&b0)
	defer strings.builder_destroy(&b1)

	// 1. typing.tsv (live with model and live without model).
	if tpath, jerr := filepath.join({eval_dir, "typing.tsv"}, context.allocator); jerr == .None {
		defer delete(tpath)
		if trows, tbuf, tok := load_typing_tsv(tpath, CANONICAL_TYPING_ROWS); tok {
			defer { delete(trows); delete(tbuf) }
			typing_rows_n = len(trows)
			for row in trows {
				engine.session_set_choice_store(&sess_nm, nil)
				run_keys_full(&sess_nm, adp, nil, "", row.keys, "", params, false, &b0)
				engine.session_set_choice_store(&sess_nm, &empty_st)
				run_keys_full(&sess_nm, adp, nil, "", row.keys, "", params, false, &b1)
				if strings.to_string(b0) != strings.to_string(b1) {
					diffs += 1
				}

				engine.session_set_choice_store(&sess_m, nil)
				run_keys_full(&sess_m, adp, handle, "", row.keys, "", params, true, &b0)
				engine.session_set_choice_store(&sess_m, &empty_st)
				run_keys_full(&sess_m, adp, handle, "", row.keys, "", params, true, &b1)
				if strings.to_string(b0) != strings.to_string(b1) {
					diffs += 1
				}
			}
		} else {
			diffs += 1
		}
	}

	// 2. long.tsv (key-by-key full reading with auto-prefix commits + model).
	if lpath, jerr := filepath.join({eval_dir, "long.tsv"}, context.allocator); jerr == .None {
		defer delete(lpath)
		if lraw, lerr := os.read_entire_file_from_path(lpath, context.allocator); lerr == nil {
			defer delete(lraw)
			ls := string(lraw)
			for raw_line in strings.split_lines_iterator(&ls) {
				line := strings.trim_right(raw_line, "\r\n")
				trimmed := strings.trim_space(line)
				if len(trimmed) == 0 || trimmed[0] == '#' do continue
				t1 := strings.index_byte(line, '\t')
				if t1 <= 0 do continue
				rest := line[t1 + 1:]
				t2 := strings.index_byte(rest, '\t')
				if t2 <= 0 do continue
				rd := strings.trim_space(rest[:t2])
				if len(rd) == 0 do continue
				long_rows_n += 1

				engine.session_set_choice_store(&sess_m, nil)
				run_keys_full(&sess_m, adp, handle, "", rd, "", params, true, &b0)
				engine.session_set_choice_store(&sess_m, &empty_st)
				run_keys_full(&sess_m, adp, handle, "", rd, "", params, true, &b1)
				if strings.to_string(b0) != strings.to_string(b1) {
					diffs += 1
				}
			}
		} else {
			diffs += 1
		}
	}

	// 3. english.tsv (typed ASCII keys with left/right document context + model).
	if epath, jerr := filepath.join({eval_dir, "english.tsv"}, context.allocator); jerr == .None {
		defer delete(epath)
		if eraw, eerr := os.read_entire_file_from_path(epath, context.allocator); eerr == nil {
			defer delete(eraw)
			es := string(eraw)
			for raw_line in strings.split_lines_iterator(&es) {
				line := strings.trim_right(raw_line, "\r\n")
				trimmed := strings.trim_space(line)
				if len(trimmed) == 0 || trimmed[0] == '#' do continue
				parts := strings.split(line, "\t")
				if len(parts) < 6 {
					delete(parts)
					continue
				}
				left := parts[1]
				right := parts[2]
				typed := parts[5]
				delete(parts)
				english_rows_n += 1

				engine.session_set_choice_store(&sess_m, nil)
				run_keys_full(&sess_m, adp, handle, left, typed, right, params, true, &b0)
				engine.session_set_choice_store(&sess_m, &empty_st)
				run_keys_full(&sess_m, adp, handle, left, typed, right, params, true, &b1)
				if strings.to_string(b0) != strings.to_string(b1) {
					diffs += 1
				}
			}
		} else {
			diffs += 1
		}
	}

	return
}

// Microbenchmark 64 lookups in a full 2,048-entry Choice_Store (limit: < 5 us per request).
@(private = "file")
benchmark_64_lookups_us :: proc() -> f64 {
	st: engine.Choice_Store
	engine.choice_store_init(&st, context.allocator, enabled = true)
	defer engine.choice_store_destroy(&st)
	fill_store_to_capacity(&st)

	// Warmup.
	sink: u32 = 0
	for _ in 0 ..< 100 {
		for i in 0 ..< 64 {
			sink += engine.choice_store_weight(&st, "はしを", "橋を")
			_ = i
		}
	}
	iters := 2000
	t0 := time.tick_now()
	for _ in 0 ..< iters {
		for _ in 0 ..< 64 {
			sink += engine.choice_store_weight(&st, "はしを", "橋を")
		}
	}
	dt_ns := time.duration_nanoseconds(time.tick_since(t0))
	if sink == 0xFFFFFFFF do fmt.println(sink)
	return (f64(dt_ns) / f64(iters)) / 1000.0
}

run_own_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	model_dir := ".raven/models/genmai-90M"
	eval_dir := "eval"
	out_path := ""
	tune_only := false
	before_only := false

	i := 0
	for i < len(args) {
		switch args[i] {
		case "--dict":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			dict_path = args[i + 1]; i += 2
		case "--model-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			model_dir = args[i + 1]; i += 2
		case "--adapter":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			i += 2
		case "--eval-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			eval_dir = args[i + 1]; i += 2
		case "--out":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			out_path = args[i + 1]; i += 2
		case "--tune-only":
			tune_only = true; i += 1
		case "--before-only":
			before_only = true; i += 1
		case:
			print_usage(); os.exit(2)
		}
	}
	_ = before_only

	own_path, jerr := filepath.join({eval_dir, "own_choice.tsv"}, context.allocator)
	if jerr != .None { os.exit(1) }
	defer delete(own_path)
	rows, data, ok := load_own_tsv(own_path)
	if !ok { os.exit(1) }
	defer { delete(rows); delete(data) }

	mozc_path, jerr2 := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	if jerr2 != .None { os.exit(1) }
	defer delete(mozc_path)
	mozc_rows, mozc_buf, mozc_ok := load_tsv(mozc_path, CANONICAL_MOZC_ROWS)
	if !mozc_ok { os.exit(1) }
	defer { delete(mozc_rows); delete(mozc_buf) }

	ctx_path, jerr3 := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	if jerr3 != .None { os.exit(1) }
	defer delete(ctx_path)
	ctx_rows, ctx_buf, ctx_ok := load_and_validate_context_tsv(ctx_path, true)
	if !ctx_ok { os.exit(1) }
	defer { delete(ctx_rows); delete(ctx_buf) }

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dict %s: %v\n", dict_path, derr)
		os.exit(1)
	}
	defer dictfile.close(&df)

	eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("engine.init failed: %v\n", eerr)
		os.exit(1)
	}
	defer engine.destroy(&eng)

	sc := check_own_set(rows[:], &eng)
	fmt.printf("set check: total=%d (tune=%d test=%d) open=%d clear=%d change=%d users=%d groups=%d dict_missing=%d cross_half_dups=%d hard_cases=%v ok=%v\n",
		sc.total, sc.tune_total, sc.test_total, sc.open_total, sc.clear_total, sc.change_total,
		sc.users, sc.groups, sc.dict_missing, sc.cross_half_dups, sc.hard_cases_present, sc.ok)
	if !sc.ok {
		os.exit(1)
	}

	adp := gpt2_metal.adapter()
	handle, merr := adp.open(model_dir, context.allocator)
	if merr != .None || handle == nil {
		fmt.eprintf("failed to load model from %s: %v\n", model_dir, merr)
		os.exit(1)
	}
	defer adp.close(handle)

	params := engine.default_rank_params()

	// Warmup model once.
	{
		warm_cands := [1]string{"今日"}
		warm_scores: [1]model.Score
		_ = adp.score(handle, model.Request{reading = "きょう", candidates = warm_cands[:]}, nil, warm_scores[:])
	}

	tune_rep, ke_us, kf_us, re_ms, rf_ms := eval_own_split(rows[:], mozc_rows[:], ctx_rows[:], &eng, adp, handle, params, false, true)
	extra_parity_diffs, typing_n, long_n, english_n := check_extra_empty_parity(eval_dir, &eng, adp, handle, params)
	tune_rep.empty_parity_diffs += extra_parity_diffs
	lookup64_us := benchmark_64_lookups_us()

	disk_max := engine.CHOICE_MAX_FILE_BYTES
	mem_64 := size_of(engine.Choice_Record) + engine.CHOICE_QUEUE_CAP * size_of(engine.Choice_Note) + 64 * 3 * engine.CHOICE_SESSION_NOTES * size_of(engine.Choice_Note)
	mem_64_ex := mem_64 + size_of(engine.Choice_Record)

	fmt.printf("EXTRA EMPTY PARITY: typing=%d long=%d english=%d diffs=%d\n", typing_n, long_n, english_n, extra_parity_diffs)

	fmt.printf("TUNE: open=%d/%d -> %d/%d (list=%d/%d) clear=%d/%d -> %d/%d change=(1:%d/%d, 2:%d/%d)\n",
		tune_rep.open_before, tune_rep.open_total, tune_rep.open_after, tune_rep.open_total,
		tune_rep.open_list_after, tune_rep.open_total,
		tune_rep.clear_before, tune_rep.clear_total, tune_rep.clear_after, tune_rep.clear_total,
		tune_rep.change_1_ok, tune_rep.change_total, tune_rep.change_2_ok, tune_rep.change_total)
	fmt.printf("TUNE gates: empty_parity_diffs=%d full_mozc_broken=%d full_ctx_broken=%d user_max_mozc=%d user_max_ctx=%d pairwise=%d/%d\n",
		tune_rep.empty_parity_diffs, tune_rep.mozc_full_broken, tune_rep.ctx_full_broken,
		tune_rep.user_max_mozc_brk, tune_rep.user_max_ctx_brk,
		tune_rep.pairwise_turned, tune_rep.pairwise_total)
	fmt.printf("TIMING & SIZE: key_empty=%.1f us key_full=%.1f us rank_p50_empty=%.2f ms rank_p50_full=%.2f ms lookup_64=%.2f us disk_max=%d B mem_64=%d B mem_64_exchange=%d B\n",
		ke_us, kf_us, re_ms, rf_ms, lookup64_us, disk_max, mem_64, mem_64_ex)

	tune_pass := tune_rep.empty_parity_diffs == 0 &&
		tune_rep.mozc_full_broken == 0 &&
		tune_rep.ctx_full_broken == 0 &&
		tune_rep.user_max_mozc_brk == 0 &&
		tune_rep.user_max_ctx_brk == 0 &&
		tune_rep.pairwise_turned == 0 &&
		lookup64_us < 5.0 &&
		disk_max <= 65536 &&
		mem_64_ex <= 131072

	all_pass := tune_pass
	test_rep: Own_Split_Report
	if !tune_only {
		test_rep, _, _, _, _ = eval_own_split(rows[:], mozc_rows[:], ctx_rows[:], &eng, adp, handle, params, true, false)
		fmt.printf("TEST: open=%d/%d -> %d/%d (list=%d/%d) clear=%d/%d -> %d/%d change=(1:%d/%d, 2:%d/%d)\n",
			test_rep.open_before, test_rep.open_total, test_rep.open_after, test_rep.open_total,
			test_rep.open_list_after, test_rep.open_total,
			test_rep.clear_before, test_rep.clear_total, test_rep.clear_after, test_rep.clear_total,
			test_rep.change_1_ok, test_rep.change_total, test_rep.change_2_ok, test_rep.change_total)
		fmt.printf("TEST gates: empty_parity_diffs=%d full_mozc_broken=%d full_ctx_broken=%d user_max_mozc=%d user_max_ctx=%d pairwise=%d/%d\n",
			test_rep.empty_parity_diffs, test_rep.mozc_full_broken, test_rep.ctx_full_broken,
			test_rep.user_max_mozc_brk, test_rep.user_max_ctx_brk,
			test_rep.pairwise_turned, test_rep.pairwise_total)
		test_pass := test_rep.empty_parity_diffs == 0 &&
			test_rep.mozc_full_broken <= 1 &&
			test_rep.ctx_full_broken <= 1 &&
			test_rep.user_max_mozc_brk <= 1 &&
			test_rep.user_max_ctx_brk <= 1 &&
			test_rep.pairwise_turned <= 3
		all_pass = all_pass && test_pass
	}

	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if len(out_dir) > 0 && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)
		fmt.sbprintf(&jb, "{{\n  \"tune_only\": %v,\n  \"lookup_64_us\": %.3f,\n  \"disk_max_bytes\": %d,\n  \"mem_64_bytes\": %d,\n  \"mem_64_exchange_bytes\": %d,\n  \"tune\": {{\n    \"open_before\": %d, \"open_after\": %d, \"open_list_after\": %d, \"open_total\": %d,\n    \"clear_before\": %d, \"clear_after\": %d, \"clear_total\": %d,\n    \"change_1_ok\": %d, \"change_2_ok\": %d, \"change_total\": %d,\n    \"empty_parity_diffs\": %d, \"full_mozc_broken\": %d, \"full_ctx_broken\": %d,\n    \"user_max_mozc\": %d, \"user_max_ctx\": %d, \"pairwise_turned\": %d, \"pairwise_total\": %d\n  }},\n  \"test\": {{\n    \"open_before\": %d, \"open_after\": %d, \"open_list_after\": %d, \"open_total\": %d,\n    \"clear_before\": %d, \"clear_after\": %d, \"clear_total\": %d,\n    \"change_1_ok\": %d, \"change_2_ok\": %d, \"change_total\": %d,\n    \"empty_parity_diffs\": %d, \"full_mozc_broken\": %d, \"full_ctx_broken\": %d,\n    \"user_max_mozc\": %d, \"user_max_ctx\": %d, \"pairwise_turned\": %d, \"pairwise_total\": %d\n  }},\n  \"gates\": {{ \"all_passed\": %v }}\n}}\n",
			tune_only, lookup64_us, disk_max, mem_64, mem_64_ex,
			tune_rep.open_before, tune_rep.open_after, tune_rep.open_list_after, tune_rep.open_total,
			tune_rep.clear_before, tune_rep.clear_after, tune_rep.clear_total,
			tune_rep.change_1_ok, tune_rep.change_2_ok, tune_rep.change_total,
			tune_rep.empty_parity_diffs, tune_rep.mozc_full_broken, tune_rep.ctx_full_broken,
			tune_rep.user_max_mozc_brk, tune_rep.user_max_ctx_brk, tune_rep.pairwise_turned, tune_rep.pairwise_total,
			test_rep.open_before, test_rep.open_after, test_rep.open_list_after, test_rep.open_total,
			test_rep.clear_before, test_rep.clear_after, test_rep.clear_total,
			test_rep.change_1_ok, test_rep.change_2_ok, test_rep.change_total,
			test_rep.empty_parity_diffs, test_rep.mozc_full_broken, test_rep.ctx_full_broken,
			test_rep.user_max_mozc_brk, test_rep.user_max_ctx_brk, test_rep.pairwise_turned, test_rep.pairwise_total,
			all_pass)
		_ = os.write_entire_file(out_path, transmute([]u8)strings.to_string(jb))
	}

	if !all_pass {
		fmt.eprintln("OWN EVAL GATES FAILED")
		os.exit(1)
	}
	fmt.println("OWN EVAL GATES PASSED")
}

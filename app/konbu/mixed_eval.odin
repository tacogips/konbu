#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "konbu:core/dict"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

@(private = "file")
Mixed_Eval_Row :: struct {
	id:           string,
	kind:         u8, // 'M', 'J', 'P', 'W'
	input:        string,
	expected:     string,
	alt_expected: string,
	is_test:      bool,
}

@(private = "file")
load_mixed_eval_rows :: proc(path: string) -> ([dynamic]Mixed_Eval_Row, []u8, bool) {
	rows := make([dynamic]Mixed_Eval_Row)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		delete(rows)
		return nil, nil, false
	}
	txt := string(data)
	for raw_line in strings.split_lines_iterator(&txt) {
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		parts: [5]string
		rest := line
		ok := true
		for pi in 0 ..< 4 {
			t := strings.index_byte(rest, '\t')
			if t < 0 {
				ok = false
				break
			}
			parts[pi] = rest[:t]
			rest = rest[t + 1:]
		}
		if !ok do continue
		parts[4] = rest
		k_s := strings.trim_space(parts[1])
		if len(k_s) != 1 do continue
		k := k_s[0]
		if k != 'M' && k != 'J' && k != 'P' && k != 'W' do continue
		id := strings.trim_space(parts[0])
		is_test := (dict.key_hash(transmute([]u8)id) & 1) != 0
		alt := strings.trim_space(parts[4])
		if alt == "-" do alt = ""
		append(&rows, Mixed_Eval_Row{
			id           = id,
			kind         = k,
			input        = parts[2],
			expected     = parts[3],
			alt_expected = alt,
			is_test      = is_test,
		})
	}
	return rows, data, len(rows) > 0
}

// Convert mixed hiragana+ASCII input into US-keyboard Kana keys.
@(private = "package")
mixed_input_to_kana_keys :: proc(input: string, out: ^[dynamic]engine.Key) -> bool {
	clear(out)
	kana_to_us_latin :: proc(r: rune) -> (latin: u8, ok: bool) {
		switch r {
		case 'ぬ': return '1', true; case 'ふ': return '2', true; case 'あ': return '3', true
		case 'う': return '4', true; case 'え': return '5', true; case 'お': return '6', true
		case 'や': return '7', true; case 'ゆ': return '8', true; case 'よ': return '9', true
		case 'わ': return '0', true; case 'ほ': return '-', true; case 'へ': return '=', true
		case 'た': return 'q', true; case 'て': return 'w', true; case 'い': return 'e', true
		case 'す': return 'r', true; case 'か': return 't', true; case 'ん': return 'y', true
		case 'な': return 'u', true; case 'に': return 'i', true; case 'ら': return 'o', true
		case 'せ': return 'p', true; case '゛': return '[', true; case '゜': return ']', true
		case 'ち': return 'a', true; case 'と': return 's', true; case 'し': return 'd', true
		case 'は': return 'f', true; case 'き': return 'g', true; case 'く': return 'h', true
		case 'ま': return 'j', true; case 'の': return 'k', true; case 'り': return 'l', true
		case 'れ': return ';', true; case 'け': return '\'', true; case 'む': return '\\', true
		case 'つ': return 'z', true; case 'さ': return 'x', true; case 'そ': return 'c', true
		case 'ひ': return 'v', true; case 'こ': return 'b', true; case 'み': return 'n', true
		case 'も': return 'm', true; case 'ね': return ',', true; case 'る': return '.', true
		case 'め': return '/', true; case 'ろ': return '`', true; case 'ー': return '_', true
		case 'ぁ': return '#', true; case 'ぅ': return '$', true; case 'ぇ': return '%', true
		case 'ぉ': return '^', true; case 'ゃ': return '&', true; case 'ゅ': return '*', true
		case 'ょ': return '(', true; case 'を': return ')', true; case 'ぃ': return 'E', true
		case 'ゐ': return 'V', true; case 'っ': return 'Z', true; case '、': return '<', true
		case '。': return '>', true; case '「': return '}', true; case '」': return '+', true
		case 'ヶ': return '~', true
		}
		return 0, false
	}
	split_voiced :: proc(r: rune) -> (base: rune, mark: rune, mark_lat: u8, ok: bool) {
		if r == 'ゔ' do return 'う', '゛', '[', true
		if r == 'が' || r == 'ぎ' || r == 'ぐ' || r == 'げ' || r == 'ご' ||
		   r == 'ざ' || r == 'じ' || r == 'ず' || r == 'ぜ' || r == 'ぞ' ||
		   r == 'だ' || r == 'ぢ' || r == 'づ' || r == 'で' || r == 'ど' ||
		   r == 'ば' || r == 'び' || r == 'ぶ' || r == 'べ' || r == 'ぼ' {
			return r - 1, '゛', '[', true
		}
		if r == 'ぱ' || r == 'ぴ' || r == 'ぷ' || r == 'ぺ' || r == 'ぽ' {
			return r - 2, '゜', ']', true
		}
		return r, 0, 0, false
	}

	for r in input {
		if r >= 0x21 && r <= 0x7E {
			k, ok := us_ascii_to_kana_key(u8(r))
			if !ok do return false
			append(out, k)
		} else if lat, ok := kana_to_us_latin(r); ok {
			append(out, engine.Key{kind = .Char, r = r, latin = lat, jis_kana = true})
		} else if base, mark, mlat, is_v := split_voiced(r); is_v {
			bl, bok := kana_to_us_latin(base)
			if !bok do return false
			append(out, engine.Key{kind = .Char, r = base, latin = bl, jis_kana = true})
			append(out, engine.Key{kind = .Char, r = mark, latin = mlat, jis_kana = true})
		} else {
			return false
		}
	}
	return len(out) > 0
}

// Convert mixed hiragana+ASCII input into Romaji keys.
@(private = "package")
mixed_input_to_romaji_keys :: proc(input: string, out: ^[dynamic]engine.Key) -> bool {
	clear(out)
	hira_sb: strings.Builder
	strings.builder_init(&hira_sb)
	defer strings.builder_destroy(&hira_sb)
	rm_sb: strings.Builder
	strings.builder_init(&rm_sb)
	defer strings.builder_destroy(&rm_sb)

	flush_hira :: proc(hsb: ^strings.Builder, rsb: ^strings.Builder, out: ^[dynamic]engine.Key, next_ascii: u8) {
		h := strings.to_string(hsb^)
		if len(h) == 0 do return
		hiragana_to_romaji(h, rsb)
		rm := strings.to_string(rsb^)
		for i in 0 ..< len(rm) {
			c := rm[i]
			append(out, engine.Key{kind = .Char, r = rune(c), latin = c})
		}
		// If hiragana ended in 'ん' and the next ASCII char is a vowel/n/y, emit extra 'n'.
		if next_ascii != 0 && strings.has_suffix(h, "ん") && len(rm) > 0 && rm[len(rm) - 1] == 'n' {
			lo := next_ascii + 32 if (next_ascii >= 'A' && next_ascii <= 'Z') else next_ascii
			if lo == 'a' || lo == 'i' || lo == 'u' || lo == 'e' || lo == 'o' || lo == 'y' || lo == 'n' {
				append(out, engine.Key{kind = .Char, r = 'n', latin = 'n'})
			}
		}
		strings.builder_reset(hsb)
	}

	for r in input {
		if r >= 0x21 && r <= 0x7E {
			flush_hira(&hira_sb, &rm_sb, out, u8(r))
			append(out, engine.Key{kind = .Char, r = r, latin = u8(r)})
		} else {
			strings.write_rune(&hira_sb, r)
		}
	}
	flush_hira(&hira_sb, &rm_sb, out, 0)
	return len(out) > 0
}

@(private = "file")
Mixed_Row_Outcome :: struct {
	final_surface:   string,
	jp_surface:      string,
	no_kw_surface:   string,
	no_gd_surface:   string,
	cand_recall:     bool, // expected was among <= 6 cheap-selected mixed candidates (or whole ascii)
	skipped:         bool,
	requested:       bool,
	alt_at_place2:   bool,
	cand0:           string,
	cand1:           string,
	pause_to_final_ns: i64,
}

@(private = "file")
drive_mixed_row :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	row: Mixed_Eval_Row,
	kana_mode: bool,
	keys: []engine.Key,
	check_space_alt: bool,
	key_lats_ns: ^[dynamic]i64 = nil,
) -> (out: Mixed_Row_Outcome) {
	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return {}
	}
	defer imk.fake_client_destroy(&fc)
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA if kana_mode else imk.INPUT_MODE_JAPANESE)
	entry.sess.comp.live = true

	skip_before := entry.mixed_skipped_count
	req_before := entry.mixed_requested_count
	entry.mixed_ab_valid = false

	for k in keys {
		t0 := time.tick_now()
		_ = imk.session_handle_key(st, id, &c, k)
		if key_lats_ns != nil {
			append(key_lats_ns, time.duration_nanoseconds(time.tick_since(t0)))
		}
	}

	// Wait for Round 1 (Japanese) to settle before calm pause.
	pump_until_settled(st, entry, 5 * time.Second)

	// Measure cheap-selection recall independently from model decision!
	jp_buf: [1024]u8
	if jp_s, jpok := imk.capture_real_marked_eval(entry, jp_buf[:]); jpok {
		out.jp_surface, _ = strings.clone(jp_s)
	}
	if set, serr := engine.build_mixed_candidates(&entry.sess, context.allocator); serr == .None {
		defer engine.free_mixed_candidate_set(&set)
		if !set.skipped {
			for ci in 0 ..< set.count {
				if engine.eval_surfaces_width_equal(set.cands[ci].surface, row.expected) {
					out.cand_recall = true
					break
				}
			}
		}
	}
	if !out.cand_recall && entry.sess.english.count >= 2 && engine.eval_surfaces_width_equal(engine.typed_ascii_word(&entry.sess), row.expected) {
		out.cand_recall = true
	}

	// Now fire calm pause and measure time from pause trigger (last-key-to-final-text delta) to settled!
	t_pause := time.tick_now()
	imk.session_fire_pause_now(st, id)
	dl := time.tick_add(time.tick_now(), 5 * time.Second)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		done := entry.active_ticket == 0 && !entry.english_pending_valid && !entry.sess.comp.held
		if done do break
		imk.pump_main_runloop(0.001)
	}
	out.pause_to_final_ns = time.duration_nanoseconds(time.tick_since(t_pause))
	out.skipped = entry.mixed_skipped_count > skip_before
	out.requested = entry.mixed_requested_count > req_before

	final_buf: [1024]u8
	if fs, fok := imk.capture_real_marked_eval(entry, final_buf[:]); fok {
		out.final_surface, _ = strings.clone(fs)
	}
	if entry.mixed_ab_valid {
		out.no_kw_surface, _ = strings.clone(string(entry.mixed_ab_no_kw_buf[:entry.mixed_ab_no_kw_len]))
		out.no_gd_surface, _ = strings.clone(string(entry.mixed_ab_no_guard_buf[:entry.mixed_ab_no_guard_len]))
	} else {
		out.no_kw_surface, _ = strings.clone(out.final_surface)
		out.no_gd_surface, _ = strings.clone(out.final_surface)
	}

	// Check Space candidate list for P and W rows (alt_expected at place 2 = index 1!).
	if check_space_alt && len(row.alt_expected) > 0 {
		_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Space})
		// Wait for any Choose ENGLISH_ROUND if launched.
		dl2 := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl2) > 0 {
			if entry.active_ticket == 0 do break
			imk.pump_main_runloop(0.001)
		}
		scands, _ := engine.session_seg_candidates(&entry.sess)
		if len(scands) >= 1 {
			out.cand0, _ = strings.clone(scands[0].surface)
		}
		if len(scands) >= 2 {
			out.cand1, _ = strings.clone(scands[1].surface)
			// Check whether place 2 is the alternate reading (`alt_expected`, or if the
			// model picked `alt_expected`, then place 2 must be `expected`!).
			if engine.eval_surfaces_width_equal(out.final_surface, row.expected) {
				out.alt_at_place2 = engine.eval_surfaces_width_equal(scands[1].surface, row.alt_expected)
			} else if engine.eval_surfaces_width_equal(out.final_surface, row.alt_expected) {
				out.alt_at_place2 = engine.eval_surfaces_width_equal(scands[1].surface, row.expected)
			} else {
				out.alt_at_place2 = engine.eval_surfaces_width_equal(scands[1].surface, row.alt_expected) ||
					engine.eval_surfaces_width_equal(scands[1].surface, row.expected)
			}
		}
	}

	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
	return out
}

@(private = "file")
free_mixed_row_outcome :: proc(o: ^Mixed_Row_Outcome) {
	if len(o.final_surface) > 0 do delete(o.final_surface)
	if len(o.jp_surface) > 0 do delete(o.jp_surface)
	if len(o.no_kw_surface) > 0 do delete(o.no_kw_surface)
	if len(o.no_gd_surface) > 0 do delete(o.no_gd_surface)
	if len(o.cand0) > 0 do delete(o.cand0)
	if len(o.cand1) > 0 do delete(o.cand1)
	o^ = {}
}

@(private = "file")
pct_of :: proc(num, den: int) -> f64 {
	if den <= 0 do return 0
	return f64(num) * 100.0 / f64(den)
}

@(private = "file")
percentile_ms :: proc(vals: []i64, p: f64) -> f64 {
	if len(vals) == 0 do return 0
	tmp := make([]i64, len(vals))
	defer delete(tmp)
	copy(tmp, vals)
	slice.sort(tmp)
	idx := int(f64(len(tmp) - 1) * p)
	return f64(tmp[clamp(idx, 0, len(tmp) - 1)]) / 1e6
}

run_mixed_eval :: proc(
	dict_path: string,
	eval_dir: string,
	model_dir: string,
	out_path: string,
	mixed_file: string = "",
	split_filter: string = "all", // "tune", "test", or "all"
) -> bool {
	path := mixed_file
	path_owned := false
	if len(path) == 0 {
		p, jerr := filepath.join({eval_dir, "mixed_typing.tsv"}, context.allocator)
		if jerr != .None {
			fmt.eprintln("mixed_eval: failed to join path")
			return false
		}
		path = p
		path_owned = true
	}
	defer if path_owned do delete(path)

	rows, data, rok := load_mixed_eval_rows(path)
	if !rok {
		fmt.eprintf("mixed_eval: failed to load %s\n", path)
		return false
	}
	defer {
		delete(rows)
		delete(data)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("mixed_eval: failed to open dict %s: %v\n", dict_path, derr)
		return false
	}
	defer dictfile.close(&df)

	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("mixed_eval: engine alloc failed")
		return false
	}
	defer free(eng)

	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintln("mixed_eval: engine.init failed")
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("mixed_eval: runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()

	st := imk.runtime_table()
	st.mixed_ab_capture = true
	adp := gpt2_metal.adapter()
	cfg_ok := imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = adp, dir = model_dir, rank_deadline_ms = 200},
		initial_model_name = "genmai-90M",
		use_context        = true,
		context_range      = model.default_context_range(),
	})
	if !cfg_ok {
		fmt.eprintln("mixed_eval: configure_model failed")
		return false
	}

	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		fmt.eprintln("mixed_eval: create_controller_for_test failed")
		return false
	}
	defer imk.release_controller(ctrl)
	id := imk.controller_session_id(ctrl)
	imk.controller_activate(ctrl)
	entry, eok := imk.session_table_lookup(st, id)
	if !eok {
		fmt.eprintln("mixed_eval: session_table_lookup failed")
		return false
	}
	snap, wok := worker.wait_for_have(imk.session_table_worker(st), 1, 20 * time.Second)
	if !wok || snap.model_state != request.Model.Ready {
		fmt.eprintf("mixed_eval: model failed to become Ready (state=%v)\n", snap.model_state)
		return false
	}
	// Warmup one row so one-time shader init is excluded from timings.
	warm := drive_app_row(st, ctrl, entry, id, "", "", "きょうはいいてんき", true, false)
	delete(warm.surface)

	Mode_Stats :: struct {
		m_tune_tot, m_tune_hit, m_tune_recall, m_tune_no_kw, m_tune_no_gd: int,
		m_test_tot, m_test_hit, m_test_recall, m_test_no_kw, m_test_no_gd: int,
		j_tune_tot, j_tune_chg, j_tune_skip:   int,
		j_test_tot, j_test_chg, j_test_skip:   int,
		p_tune_tot, p_tune_hit, p_tune_recall, p_tune_alt2, p_tune_no_kw, p_tune_no_gd: int,
		p_test_tot, p_test_hit, p_test_recall, p_test_alt2, p_test_no_kw, p_test_no_gd: int,
		w_tune_tot, w_tune_hit, w_tune_recall, w_tune_alt2, w_tune_no_kw, w_tune_no_gd: int,
		w_test_tot, w_test_hit, w_test_recall, w_test_alt2, w_test_no_kw, w_test_no_gd: int,
		// Per-particle breakdown for P rows: に, の, と, も, は, を, で
		p_part_tot:   [7]int,
		p_part_hit:   [7]int,
		p_part_alt:   [7]int,
		pause_lats:   [dynamic]i64,
		m_pause_lats: [dynamic]i64,
		key_lats:     [dynamic]i64,
	}

	part_index :: proc(id: string) -> int {
		if strings.has_prefix(id, "p_ni_") do return 0
		if strings.has_prefix(id, "p_no_") do return 1
		if strings.has_prefix(id, "p_to_") do return 2
		if strings.has_prefix(id, "p_mo_") do return 3
		if strings.has_prefix(id, "p_ha_") do return 4
		if strings.has_prefix(id, "p_wo_") do return 5
		if strings.has_prefix(id, "p_de_") do return 6
		return -1
	}

	stats: [2]Mode_Stats // 0 = Kana, 1 = Romaji
	defer {
		delete(stats[0].pause_lats); delete(stats[0].m_pause_lats); delete(stats[0].key_lats)
		delete(stats[1].pause_lats); delete(stats[1].m_pause_lats); delete(stats[1].key_lats)
	}
	keys_buf := make([dynamic]engine.Key, 0, 128)
	defer delete(keys_buf)

	modes := [2]bool{true, false}
	mode_names := [2]string{"kana", "romaji"}

	for kana_mode, mi in modes {
		ms := &stats[mi]
		for row in rows {
			if split_filter == "tune" && row.is_test do continue
			if split_filter == "test" && !row.is_test do continue

			kok := mixed_input_to_kana_keys(row.input, &keys_buf) if kana_mode else mixed_input_to_romaji_keys(row.input, &keys_buf)
			if !kok do continue

			check_alt := kana_mode && (row.kind == 'P' || row.kind == 'W')
			o := drive_mixed_row(st, ctrl, entry, id, row, kana_mode, keys_buf[:], check_alt, &ms.key_lats)
			defer free_mixed_row_outcome(&o)

			append(&ms.pause_lats, o.pause_to_final_ns)
			if row.kind == 'M' {
				append(&ms.m_pause_lats, o.pause_to_final_ns)
			}
			hit := engine.eval_surfaces_width_equal(o.final_surface, row.expected)
			hit_no_kw := engine.eval_surfaces_width_equal(o.no_kw_surface, row.expected)
			hit_no_gd := engine.eval_surfaces_width_equal(o.no_gd_surface, row.expected)

			switch row.kind {
			case 'M':
				if row.is_test {
					ms.m_test_tot += 1
					if hit do ms.m_test_hit += 1
					if hit_no_kw do ms.m_test_no_kw += 1
					if hit_no_gd do ms.m_test_no_gd += 1
					if o.cand_recall do ms.m_test_recall += 1
				} else {
					ms.m_tune_tot += 1
					if hit do ms.m_tune_hit += 1
					if hit_no_kw do ms.m_tune_no_kw += 1
					if hit_no_gd do ms.m_tune_no_gd += 1
					if o.cand_recall do ms.m_tune_recall += 1
				}
			case 'J':
				changed := o.final_surface != o.jp_surface
				if row.is_test {
					ms.j_test_tot += 1
					if changed do ms.j_test_chg += 1
					if o.skipped do ms.j_test_skip += 1
				} else {
					ms.j_tune_tot += 1
					if changed do ms.j_tune_chg += 1
					if o.skipped do ms.j_tune_skip += 1
				}
			case 'P':
				pi := part_index(row.id)
				if pi >= 0 {
					ms.p_part_tot[pi] += 1
					if hit do ms.p_part_hit[pi] += 1
					if o.alt_at_place2 do ms.p_part_alt[pi] += 1
				}
				if row.is_test {
					ms.p_test_tot += 1
					if hit do ms.p_test_hit += 1
					if hit_no_kw do ms.p_test_no_kw += 1
					if hit_no_gd do ms.p_test_no_gd += 1
					if o.cand_recall do ms.p_test_recall += 1
					if o.alt_at_place2 do ms.p_test_alt2 += 1
				} else {
					ms.p_tune_tot += 1
					if hit do ms.p_tune_hit += 1
					if hit_no_kw do ms.p_tune_no_kw += 1
					if hit_no_gd do ms.p_tune_no_gd += 1
					if o.cand_recall do ms.p_tune_recall += 1
					if o.alt_at_place2 do ms.p_tune_alt2 += 1
				}
			case 'W':
				if row.is_test {
					ms.w_test_tot += 1
					if hit do ms.w_test_hit += 1
					if hit_no_kw do ms.w_test_no_kw += 1
					if hit_no_gd do ms.w_test_no_gd += 1
					if o.cand_recall do ms.w_test_recall += 1
					if o.alt_at_place2 do ms.w_test_alt2 += 1
				} else {
					ms.w_tune_tot += 1
					if hit do ms.w_tune_hit += 1
					if hit_no_kw do ms.w_tune_no_kw += 1
					if hit_no_gd do ms.w_tune_no_gd += 1
					if o.cand_recall do ms.w_tune_recall += 1
					if o.alt_at_place2 do ms.w_tune_alt2 += 1
				}
			}
		}

		part_labels := [7]string{"に", "の", "と", "も", "は", "を", "で"}
		fmt.printf("=== mixed_eval [%s] (split=%s) ===\n", mode_names[mi], split_filter)
		fmt.printf("  M tune: exact=%d/%d (%.2f%%)  cand_recall=%d/%d (%.2f%%)  [no_kw=%d  no_guard=%d]\n",
			ms.m_tune_hit, ms.m_tune_tot, pct_of(ms.m_tune_hit, ms.m_tune_tot),
			ms.m_tune_recall, ms.m_tune_tot, pct_of(ms.m_tune_recall, ms.m_tune_tot),
			ms.m_tune_no_kw, ms.m_tune_no_gd)
		fmt.printf("  M test: exact=%d/%d (%.2f%%)  cand_recall=%d/%d (%.2f%%)  [no_kw=%d  no_guard=%d]\n",
			ms.m_test_hit, ms.m_test_tot, pct_of(ms.m_test_hit, ms.m_test_tot),
			ms.m_test_recall, ms.m_test_tot, pct_of(ms.m_test_recall, ms.m_test_tot),
			ms.m_test_no_kw, ms.m_test_no_gd)
		fmt.printf("  J tune: changed=%d/%d (%.2f%%)  spared=%d/%d (%.2f%%)\n",
			ms.j_tune_chg, ms.j_tune_tot, pct_of(ms.j_tune_chg, ms.j_tune_tot),
			ms.j_tune_skip, ms.j_tune_tot, pct_of(ms.j_tune_skip, ms.j_tune_tot))
		fmt.printf("  J test: changed=%d/%d (%.2f%%)  spared=%d/%d (%.2f%%)\n",
			ms.j_test_chg, ms.j_test_tot, pct_of(ms.j_test_chg, ms.j_test_tot),
			ms.j_test_skip, ms.j_test_tot, pct_of(ms.j_test_skip, ms.j_test_tot))
		fmt.printf("  P tune: exact=%d/%d (%.2f%%)  recall=%d/%d  alt@2=%d/%d  [no_kw=%d  no_guard=%d]\n",
			ms.p_tune_hit, ms.p_tune_tot, pct_of(ms.p_tune_hit, ms.p_tune_tot),
			ms.p_tune_recall, ms.p_tune_tot, ms.p_tune_alt2, ms.p_tune_tot,
			ms.p_tune_no_kw, ms.p_tune_no_gd)
		fmt.printf("  P test: exact=%d/%d (%.2f%%)  recall=%d/%d  alt@2=%d/%d  [no_kw=%d  no_guard=%d]\n",
			ms.p_test_hit, ms.p_test_tot, pct_of(ms.p_test_hit, ms.p_test_tot),
			ms.p_test_recall, ms.p_test_tot, ms.p_test_alt2, ms.p_test_tot,
			ms.p_test_no_kw, ms.p_test_no_gd)
		fmt.printf("  P by particle:")
		for pi in 0 ..< 7 {
			fmt.printf(" %s=%d/%d(alt2:%d)", part_labels[pi], ms.p_part_hit[pi], ms.p_part_tot[pi], ms.p_part_alt[pi])
		}
		fmt.printf("\n")
		fmt.printf("  W tune: exact=%d/%d (%.2f%%)  recall=%d/%d  alt@2=%d/%d  [no_kw=%d  no_guard=%d]\n",
			ms.w_tune_hit, ms.w_tune_tot, pct_of(ms.w_tune_hit, ms.w_tune_tot),
			ms.w_tune_recall, ms.w_tune_tot, ms.w_tune_alt2, ms.w_tune_tot,
			ms.w_tune_no_kw, ms.w_tune_no_gd)
		fmt.printf("  W test: exact=%d/%d (%.2f%%)  recall=%d/%d  alt@2=%d/%d  [no_kw=%d  no_guard=%d]\n",
			ms.w_test_hit, ms.w_test_tot, pct_of(ms.w_test_hit, ms.w_test_tot),
			ms.w_test_recall, ms.w_test_tot, ms.w_test_alt2, ms.w_test_tot,
			ms.w_test_no_kw, ms.w_test_no_gd)
		fmt.printf("  latency: pause_to_final p50=%.2fms p95=%.2fms (M-only p50=%.2fms p95=%.2fms) | key p95=%.3fms\n",
			percentile_ms(ms.pause_lats[:], 0.50),
			percentile_ms(ms.pause_lats[:], 0.95),
			percentile_ms(ms.m_pause_lats[:], 0.50),
			percentile_ms(ms.m_pause_lats[:], 0.95),
			percentile_ms(ms.key_lats[:], 0.95))
	}

	// Write JSON summary to out_path (counts and metrics only; never typed text!).
	if len(out_path) > 0 {
		dir := filepath.dir(out_path)
		if len(dir) > 0 && dir != "." {
			_ = os.make_directory_all(dir)
		}
		ks := &stats[0]
		rs := &stats[1]
		k_m_test_ok := ks.m_test_tot == 0 || pct_of(ks.m_test_hit, ks.m_test_tot) >= 80.0
		k_j_tot := ks.j_tune_tot + ks.j_test_tot
		k_j_chg := ks.j_tune_chg + ks.j_test_chg
		k_j_ok := k_j_tot == 0 || pct_of(k_j_chg, k_j_tot) <= 0.5
		r_j_tot := rs.j_tune_tot + rs.j_test_tot
		r_j_chg := rs.j_tune_chg + rs.j_test_chg
		r_j_ok := r_j_tot == 0 || pct_of(r_j_chg, r_j_tot) <= 0.5
		k_p_alt_ok := (ks.p_tune_tot + ks.p_test_tot) == 0 || (ks.p_tune_alt2 + ks.p_test_alt2 == ks.p_tune_tot + ks.p_test_tot)
		k_w_alt_ok := (ks.w_tune_tot + ks.w_test_tot) == 0 || (ks.w_tune_alt2 + ks.w_test_alt2 == ks.w_tune_tot + ks.w_test_tot)

		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		fmt.sbprintf(&sb,
`{{
  "split": "%s",
  "kana": {{
    "m_tune_exact": %d, "m_tune_total": %d, "m_tune_recall": %d,
    "m_test_exact": %d, "m_test_total": %d, "m_test_recall": %d,
    "j_tune_changed": %d, "j_tune_total": %d, "j_tune_spared": %d,
    "j_test_changed": %d, "j_test_total": %d, "j_test_spared": %d,
    "p_tune_exact": %d, "p_tune_total": %d, "p_tune_alt2": %d, "p_tune_no_kw": %d, "p_tune_no_guard": %d,
    "p_test_exact": %d, "p_test_total": %d, "p_test_alt2": %d, "p_test_no_kw": %d, "p_test_no_guard": %d,
    "w_tune_exact": %d, "w_tune_total": %d, "w_tune_alt2": %d, "w_tune_no_kw": %d, "w_tune_no_guard": %d,
    "w_test_exact": %d, "w_test_total": %d, "w_test_alt2": %d, "w_test_no_kw": %d, "w_test_no_guard": %d,
    "pause_p50_ms": %.3f, "pause_p95_ms": %.3f, "m_pause_p50_ms": %.3f, "m_pause_p95_ms": %.3f, "key_p95_ms": %.4f
  }},
`,
			split_filter,
			ks.m_tune_hit, ks.m_tune_tot, ks.m_tune_recall,
			ks.m_test_hit, ks.m_test_tot, ks.m_test_recall,
			ks.j_tune_chg, ks.j_tune_tot, ks.j_tune_skip,
			ks.j_test_chg, ks.j_test_tot, ks.j_test_skip,
			ks.p_tune_hit, ks.p_tune_tot, ks.p_tune_alt2, ks.p_tune_no_kw, ks.p_tune_no_gd,
			ks.p_test_hit, ks.p_test_tot, ks.p_test_alt2, ks.p_test_no_kw, ks.p_test_no_gd,
			ks.w_tune_hit, ks.w_tune_tot, ks.w_tune_alt2, ks.w_tune_no_kw, ks.w_tune_no_gd,
			ks.w_test_hit, ks.w_test_tot, ks.w_test_alt2, ks.w_test_no_kw, ks.w_test_no_gd,
			percentile_ms(ks.pause_lats[:], 0.50), percentile_ms(ks.pause_lats[:], 0.95),
			percentile_ms(ks.m_pause_lats[:], 0.50), percentile_ms(ks.m_pause_lats[:], 0.95),
			percentile_ms(ks.key_lats[:], 0.95),
		)
		fmt.sbprintf(&sb,
`  "romaji": {{
    "m_tune_exact": %d, "m_tune_total": %d, "m_tune_recall": %d,
    "m_test_exact": %d, "m_test_total": %d, "m_test_recall": %d,
    "j_tune_changed": %d, "j_tune_total": %d, "j_tune_spared": %d,
    "j_test_changed": %d, "j_test_total": %d, "j_test_spared": %d,
    "p_tune_exact": %d, "p_tune_total": %d,
    "p_test_exact": %d, "p_test_total": %d,
    "w_tune_exact": %d, "w_tune_total": %d,
    "w_test_exact": %d, "w_test_total": %d,
    "pause_p50_ms": %.3f, "pause_p95_ms": %.3f, "m_pause_p50_ms": %.3f, "m_pause_p95_ms": %.3f, "key_p95_ms": %.4f
  }},
  "gates": {{
    "kana_m_test_ge_80": %v,
    "kana_j_changed_le_0_5": %v,
    "romaji_j_changed_le_0_5": %v,
    "kana_p_alt_place2": %v,
    "kana_w_alt_place2": %v
  }}
}}
`,
			rs.m_tune_hit, rs.m_tune_tot, rs.m_tune_recall,
			rs.m_test_hit, rs.m_test_tot, rs.m_test_recall,
			rs.j_tune_chg, rs.j_tune_tot, rs.j_tune_skip,
			rs.j_test_chg, rs.j_test_tot, rs.j_test_skip,
			rs.p_tune_hit, rs.p_tune_tot,
			rs.p_test_hit, rs.p_test_tot,
			rs.w_tune_hit, rs.w_tune_tot,
			rs.w_test_hit, rs.w_test_tot,
			percentile_ms(rs.pause_lats[:], 0.50), percentile_ms(rs.pause_lats[:], 0.95),
			percentile_ms(rs.m_pause_lats[:], 0.50), percentile_ms(rs.m_pause_lats[:], 0.95),
			percentile_ms(rs.key_lats[:], 0.95),
			k_m_test_ok, k_j_ok, r_j_ok, k_p_alt_ok, k_w_alt_ok,
		)
		_ = os.write_entire_file(out_path, transmute([]u8)strings.to_string(sb))
	}

	return true
}

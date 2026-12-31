#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

@(private = "package")
App_English_Row :: struct {
	want_en:  bool,
	left:     string,
	right:    string,
	reading:  string,
	japanese: string,
	typed:    string,
}

@(private = "package")
App_English_Summary :: struct {
	loaded:               bool,
	total:                int,
	want_jp:              int,
	want_en:              int,
	both_hits:            int,
	both_jp_hits:         int,
	both_en_hits:         int,
	both_jp_exact:        int,
	both_passing_en:      int,
	left_only_hits:       int,
	left_only_jp_hits:    int,
	left_only_en_hits:    int,
	left_only_passing_en: int,
	no_ctx_stayed_jp:     int,
	no_ctx_passing_en:    int,
	both_p50_ms:          f64,
	both_mean_ms:         f64,
	both_p95_ms:          f64,
	mozc_changed:         int,
	context_changed:      int,
	long_changed:         int,
	typing_changed:       int,
	wrong_switches_en:    int,
	both_commit_hash:     u64,
	left_commit_hash:     u64,
	none_commit_hash:     u64,
	typing_commit_hash:   u64,
}

@(private = "package")
fnv1a_init :: proc() -> u64 {
	return 14695981039346656037
}

@(private = "package")
fnv1a_feed :: proc(h: u64, s: string) -> u64 {
	v := h
	for i in 0 ..< len(s) {
		v ~= u64(s[i])
		v *= 1099511628211
	}
	v ~= 0xFF
	v *= 1099511628211
	return v
}

@(private = "package")
load_english_rows :: proc(path: string, require_canonical: bool = true) -> ([dynamic]App_English_Row, []u8, bool) {
	rows := make([dynamic]App_English_Row)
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
		parts: [6]string
		rest := line
		ok := true
		for pi in 0 ..< 5 {
			t := strings.index_byte(rest, '\t')
			if t < 0 {
				ok = false
				break
			}
			parts[pi] = rest[:t]
			rest = rest[t + 1:]
		}
		if !ok do continue
		parts[5] = rest
		w := strings.trim_space(parts[0])
		if w != "J" && w != "E" do continue
		append(&rows, App_English_Row{
			want_en  = (w == "E"),
			left     = parts[1],
			right    = parts[2],
			reading  = parts[3],
			japanese = parts[4],
			typed    = parts[5],
		})
	}
	ok_count := len(rows) == 50 if require_canonical else len(rows) > 0
	return rows, data, ok_count
}

// Drive an ASCII romaji key sequence through the real KonbuInputController + Fake_Client + worker
// path, setting `key.latin` identically to `imk.translate_nsevent`, awaiting final model settlement.
// `final_en` is the settled `entry.sess.english.visible` state after `pump_until_settled`;
// `passing_en` reports whether an intermediate keystroke showed English before returning to Japanese.
@(private = "package")
drive_romaji_app_row :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	left: string,
	right: string,
	keys_ascii: string,
	strip_latin: bool = false,
) -> (surface: string, final_en: bool, passing_en: bool, settle_ns: i64) {
	init_doc := strings.concatenate({left, right})
	defer delete(init_doc)

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, init_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return "", false, false, 0
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	imk.controller_set_mode(ctrl, imk.INPUT_MODE_JAPANESE)
	entry.sess.comp.live = true

	was_en := false
	pos := 0
	for pos < len(keys_ascii) {
		r, w := utf8.decode_rune_in_string(keys_ascii[pos:])
		if w <= 0 do break
		pos += w
		latin: u8 = 0
		if !strip_latin && r >= 0x21 && r <= 0x7E {
			latin = u8(r)
		}
		_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Char, r = r, latin = latin})
		vis := entry.sess.english.visible
		if was_en && !vis {
			passing_en = true
		}
		was_en = vis
	}

	t0 := time.tick_now()
	pump_until_pause_settled(st, entry, id, 3 * time.Second)
	settle_ns = time.duration_nanoseconds(time.tick_since(t0))
	final_en = entry.sess.english.visible
	if was_en && !final_en {
		passing_en = true
	}

	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
	doc := imk.fake_client_text(&fc)
	if len(doc) >= len(left) + len(right) && strings.has_prefix(doc, left) && strings.has_suffix(doc, right) {
		mid := engine.strip_auto_space(doc[len(left):len(doc) - len(right)], entry.auto_space_available)
		surface, _ = strings.clone(mid)
	}
	return surface, final_en, passing_en, settle_ns
}

// Convert a hiragana reading prefix to standard ASCII romaji so we can also verify whether
// typing Japanese rows from mozc/context/long via Romaji keys ever triggers an English switch.
@(private = "package")
hiragana_to_romaji :: proc(reading: string, sb: ^strings.Builder) {
	strings.builder_reset(sb)
	runes: [128]rune
	n := 0
	for r in reading {
		if n >= len(runes) do break
		runes[n] = r
		n += 1
	}

	kana_romaji :: proc(r: rune) -> string {
		switch r {
		case 'あ': return "a";  case 'い': return "i";  case 'う': return "u";  case 'え': return "e";  case 'お': return "o"
		case 'か': return "ka"; case 'き': return "ki"; case 'く': return "ku"; case 'け': return "ke"; case 'こ': return "ko"
		case 'さ': return "sa"; case 'し': return "si"; case 'す': return "su"; case 'せ': return "se"; case 'そ': return "so"
		case 'た': return "ta"; case 'ち': return "ti"; case 'つ': return "tu"; case 'て': return "te"; case 'と': return "to"
		case 'な': return "na"; case 'に': return "ni"; case 'ぬ': return "nu"; case 'ね': return "ne"; case 'の': return "no"
		case 'は': return "ha"; case 'ひ': return "hi"; case 'ふ': return "hu"; case 'へ': return "he"; case 'ほ': return "ho"
		case 'ま': return "ma"; case 'み': return "mi"; case 'む': return "mu"; case 'め': return "me"; case 'も': return "mo"
		case 'や': return "ya"; case 'ゆ': return "yu"; case 'よ': return "yo"
		case 'ら': return "ra"; case 'り': return "ri"; case 'る': return "ru"; case 'れ': return "re"; case 'ろ': return "ro"
		case 'わ': return "wa"; case 'を': return "wo"; case 'ん': return "nn"
		case 'が': return "ga"; case 'ぎ': return "gi"; case 'ぐ': return "gu"; case 'げ': return "ge"; case 'ご': return "go"
		case 'ざ': return "za"; case 'じ': return "zi"; case 'ず': return "zu"; case 'ぜ': return "ze"; case 'ぞ': return "zo"
		case 'だ': return "da"; case 'ぢ': return "di"; case 'づ': return "du"; case 'で': return "de"; case 'ど': return "do"
		case 'ば': return "ba"; case 'び': return "bi"; case 'ぶ': return "bu"; case 'べ': return "be"; case 'ぼ': return "bo"
		case 'ぱ': return "pa"; case 'ぴ': return "pi"; case 'ぷ': return "pu"; case 'ぺ': return "pe"; case 'ぽ': return "po"
		case 'ぁ': return "xa"; case 'ぃ': return "xi"; case 'ぅ': return "xu"; case 'ぇ': return "xe"; case 'ぉ': return "xo"
		case 'ゃ': return "xya"; case 'ゅ': return "xyu"; case 'ょ': return "xyo"; case 'っ': return "xtu"
		case 'ー': return "-"
		}
		return ""
	}

	i := 0
	for i < n {
		r := runes[i]
		if r == 'っ' && i + 1 < n {
			next_s := kana_romaji(runes[i + 1])
			if len(next_s) >= 2 && next_s[0] != 'a' && next_s[0] != 'i' && next_s[0] != 'u' && next_s[0] != 'e' && next_s[0] != 'o' && next_s[0] != 'n' {
				strings.write_byte(sb, next_s[0])
				i += 1
				continue
			}
		}
		if i + 1 < n && (runes[i + 1] == 'ゃ' || runes[i + 1] == 'ゅ' || runes[i + 1] == 'ょ') {
			v := "a" if runes[i + 1] == 'ゃ' else ("u" if runes[i + 1] == 'ゅ' else "o")
			base := ""
			switch r {
			case 'き': base = "ky"; case 'し': base = "sy"; case 'ち': base = "ty"
			case 'に': base = "ny"; case 'ひ': base = "hy"; case 'み': base = "my"
			case 'り': base = "ry"; case 'ぎ': base = "gy"; case 'じ': base = "zy"
			case 'び': base = "by"; case 'ぴ': base = "py"
			}
			if len(base) > 0 {
				strings.write_string(sb, base)
				strings.write_string(sb, v)
				i += 2
				continue
			}
		}
		if r == 'ん' {
			if i + 1 < n {
				next_s := kana_romaji(runes[i + 1])
				if len(next_s) > 0 && next_s[0] != 'a' && next_s[0] != 'i' && next_s[0] != 'u' && next_s[0] != 'e' && next_s[0] != 'o' && next_s[0] != 'y' && next_s[0] != 'n' {
					strings.write_byte(sb, 'n')
					i += 1
					continue
				}
			}
			strings.write_string(sb, "n'")
			i += 1
			continue
		}
		s := kana_romaji(r)
		if len(s) > 0 {
			strings.write_string(sb, s)
		} else {
			strings.write_rune(sb, r)
		}
		i += 1
	}
}

// Check whether any prefix at the start of `keys_ascii` or right after a sentence end
// (where konbu commits and begins a fresh composition) matches `lookup` as a candidate English word.
@(private = "file")
romaji_has_english_prefix :: proc(keys_ascii: string, lookup: proc(word: string) -> bool) -> bool {
	if lookup == nil do return false
	has_prefix_at :: proc(s: string, lookup: proc(word: string) -> bool) -> bool {
		for i in 0 ..< len(s) {
			c := s[i]
			if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) do break
			if i + 1 >= 3 && lookup(s[:i + 1]) do return true
		}
		return false
	}
	if has_prefix_at(keys_ascii, lookup) do return true
	pos := 0
	for pos < len(keys_ascii) {
		r, w := utf8.decode_rune_in_string(keys_ascii[pos:])
		if w <= 0 do break
		pos += w
		if r == '。' || r == '！' || r == '？' || r == '｡' || r == '.' || r == '!' || r == '?' || r == '\n' {
			if pos < len(keys_ascii) && has_prefix_at(keys_ascii[pos:], lookup) {
				return true
			}
		}
	}
	return false
}

// Score single-word English evaluation rows using the settled final `english.visible` state,
// recording passing mid-sequence switches separately as information.
@(private = "file")
evaluate_english_rows :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	en_rows: []App_English_Row,
	summary: ^App_English_Summary,
) {
	summary.loaded = true
	summary.total = len(en_rows)
	summary.both_commit_hash = fnv1a_init()
	summary.left_commit_hash = fnv1a_init()
	summary.none_commit_hash = fnv1a_init()

	both_lats := make([dynamic]i64, 0, len(en_rows))
	defer delete(both_lats)
	both_sum_ns: i64 = 0

	for row in en_rows {
		if row.want_en { summary.want_en += 1 } else { summary.want_jp += 1 }

		// 1. Both sides (left + right context).
		s_both, sw_both, pass_both, ns_both := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, row.typed)
		defer delete(s_both)
		summary.both_commit_hash = fnv1a_feed(summary.both_commit_hash, s_both)
		append(&both_lats, ns_both)
		both_sum_ns += ns_both
		if pass_both {
			summary.both_passing_en += 1
		}
		if row.want_en {
			if sw_both && s_both == row.typed {
				summary.both_hits += 1
				summary.both_en_hits += 1
			}
		} else {
			if !sw_both && s_both != row.typed {
				summary.both_hits += 1
				summary.both_jp_hits += 1
				if s_both == row.japanese {
					summary.both_jp_exact += 1
				}
			}
		}

		// 2. Left context only.
		s_left, sw_left, pass_left, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, "", row.typed)
		defer delete(s_left)
		summary.left_commit_hash = fnv1a_feed(summary.left_commit_hash, s_left)
		if pass_left {
			summary.left_only_passing_en += 1
		}
		if row.want_en {
			if sw_left && s_left == row.typed {
				summary.left_only_hits += 1
				summary.left_only_en_hits += 1
			}
		} else {
			if !sw_left && s_left != row.typed {
				summary.left_only_hits += 1
				summary.left_only_jp_hits += 1
			}
		}

		// 3. Without context (every ambiguous word must stay Japanese).
		s_none, sw_none, pass_none, _ := drive_romaji_app_row(st, ctrl, entry, id, "", "", row.typed)
		defer delete(s_none)
		summary.none_commit_hash = fnv1a_feed(summary.none_commit_hash, s_none)
		if pass_none {
			summary.no_ctx_passing_en += 1
		}
		if !sw_none && s_none != row.typed {
			summary.no_ctx_stayed_jp += 1
		}
	}

	if len(both_lats) > 0 {
		p50, p95, _, _ := percentiles_ms(both_lats[:])
		summary.both_p50_ms = p50
		summary.both_p95_ms = p95
		summary.both_mean_ms = f64(both_sum_ns) / f64(len(both_lats)) / 1e6
	}
}

// Evaluate `eval/english.tsv` (or an explicit `english_file` with any positive number of rows)
// across both sides, left only, and no context, and check whether Part A changes any row of
// `mozc`, `context`, `long`, or `typing` (must be 0 wrong switches to English).
@(private = "package")
evaluate_english_on_live_controller :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	eval_dir: string,
	mozc_rows: []App_Mozc_Row,
	ctx_rows: []App_Context_Row,
	long_rows: []App_Long_Row,
	english_file: string = "",
) -> App_English_Summary {
	summary := App_English_Summary{}
	en_path := english_file
	en_path_owned := false
	require_canonical := len(english_file) == 0
	if require_canonical {
		en_path, _ = filepath.join({eval_dir, "english.tsv"}, context.allocator)
		en_path_owned = true
	}
	defer if en_path_owned {
		delete(en_path)
	}

	en_rows, en_raw, en_ok := load_english_rows(en_path, require_canonical)
	if !en_ok {
		return summary
	}
	defer {
		delete(en_rows)
		delete(en_raw)
	}

	evaluate_english_rows(st, ctrl, entry, id, en_rows[:], &summary)

	// 4. Measure rows of typing.tsv, mozc.tsv, context.tsv, and long.tsv changed by Part A.
	orig_lookup := entry.sess.english_lookup

	typing_path, _ := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	defer delete(typing_path)
	typing_rows, typing_raw, typing_ok := load_typing_rows(typing_path)
	summary.typing_commit_hash = fnv1a_init()
	if typing_ok {
		defer {
			delete(typing_rows)
			delete(typing_raw)
		}
		for row in typing_rows {
			entry.sess.english_lookup = orig_lookup
			s_on, sw_on, pass_on, _ := drive_romaji_app_row(st, ctrl, entry, id, "", "", row.keys, strip_latin = false)
			defer delete(s_on)
			summary.typing_commit_hash = fnv1a_feed(summary.typing_commit_hash, s_on)
			entry.sess.english_lookup = nil
			s_off, _, _, _ := drive_romaji_app_row(st, ctrl, entry, id, "", "", row.keys, strip_latin = true)
			defer delete(s_off)
			if s_on != s_off {
				summary.typing_changed += 1
				if sw_on || pass_on {
					summary.wrong_switches_en += 1
				}
			}
		}
	}

	rm_sb: strings.Builder
	strings.builder_init(&rm_sb)
	defer strings.builder_destroy(&rm_sb)

	check_jp_row_a :: proc(
		st: ^imk.Session_Table,
		ctrl: rawptr,
		entry: ^imk.Session_Entry,
		id: imk.Session_ID,
		orig_lookup: proc(word: string) -> bool,
		left: string,
		right: string,
		reading: string,
		rm_sb: ^strings.Builder,
		changed: ^int,
		wrong_en: ^int,
	) {
		hiragana_to_romaji(reading, rm_sb)
		keys := strings.to_string(rm_sb^)
		if !romaji_has_english_prefix(keys, orig_lookup) {
			return
		}
		entry.sess.english_lookup = orig_lookup
		s_on, sw_on, pass_on, _ := drive_romaji_app_row(st, ctrl, entry, id, left, right, keys, strip_latin = false)
		defer delete(s_on)
		entry.sess.english_lookup = nil
		s_off, _, _, _ := drive_romaji_app_row(st, ctrl, entry, id, left, right, keys, strip_latin = true)
		defer delete(s_off)
		if s_on != s_off {
			changed^ += 1
			if sw_on || pass_on {
				wrong_en^ += 1
			}
		}
	}

	for row in mozc_rows {
		check_jp_row_a(st, ctrl, entry, id, orig_lookup, "", "", row.reading, &rm_sb, &summary.mozc_changed, &summary.wrong_switches_en)
	}
	for row in ctx_rows {
		check_jp_row_a(st, ctrl, entry, id, orig_lookup, row.left, row.right, row.reading, &rm_sb, &summary.context_changed, &summary.wrong_switches_en)
	}
	for row in long_rows {
		check_jp_row_a(st, ctrl, entry, id, orig_lookup, "", "", row.reading, &rm_sb, &summary.long_changed, &summary.wrong_switches_en)
	}
	entry.sess.english_lookup = orig_lookup

	return summary
}

@(private = "package")
run_english_eval :: proc(
	dict_path: string,
	eval_dir: string,
	model_dir: string,
	out_path: string,
	english_file: string = "",
) -> bool {
	ensure_self_test_app()
	custom_file := len(english_file) > 0

	mozc_path, _ := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	defer delete(mozc_path)
	ctx_path, _ := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	defer delete(ctx_path)
	long_path, _ := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	defer delete(long_path)

	mozc_rows, mozc_raw, mozc_ok := load_mozc_rows(mozc_path)
	if !mozc_ok && !custom_file { return false }
	defer {
		for r in mozc_rows { delete(r.id) }
		delete(mozc_rows)
		delete(mozc_raw)
	}
	ctx_rows, ctx_raw, ctx_ok := load_context_rows(ctx_path)
	if !ctx_ok && !custom_file { return false }
	defer {
		delete(ctx_rows)
		delete(ctx_raw)
	}
	long_rows, long_raw, long_ok := load_long_rows(long_path)
	if !long_ok && !custom_file { return false }
	defer {
		delete(long_rows)
		delete(long_raw)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("eval:english FAIL: dict open error (%v)\n", derr)
		return false
	}
	defer dictfile.close(&df)

	eng, aerr := new(engine.Engine)
	if aerr != .None || eng == nil { return false }
	defer free(eng)
	init_eng, eerr := engine.init(df.v)
	if eerr != .None { return false }
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()
	if !imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = gpt2_metal.adapter(), dir = model_dir},
		initial_model_name = "genmai-90M",
		use_context        = true,
		context_range      = model.default_context_range(),
	}) {
		return false
	}
	ctrl := imk.create_controller_for_test()
	if ctrl == nil { return false }
	defer {
		imk.controller_will_close(ctrl)
		imk.release_controller(ctrl)
	}
	id := imk.controller_session_id(ctrl)
	imk.controller_activate(ctrl)
	entry, eok := imk.session_table_lookup(st, id)
	if !eok { return false }

	w := imk.session_table_worker(st)
	snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
	if !rok || snap.model_state != request.Model.Ready {
		fmt.eprintln("eval:english FAIL: genmai-90M did not reach Ready")
		return false
	}

	warm := drive_app_row(st, ctrl, entry, id, "", "", "きょうはいいてんき", true, false)
	delete(warm.surface)

	en := evaluate_english_on_live_controller(
		st, ctrl, entry, id, eval_dir,
		mozc_rows[:] if mozc_ok else nil,
		ctx_rows[:] if ctx_ok else nil,
		long_rows[:] if long_ok else nil,
		english_file,
	)
	ok := en.loaded && en.total > 0 && en.no_ctx_stayed_jp == en.total && en.wrong_switches_en == 0

	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)
		fmt.sbprintln(&jb, "{")
		fmt.sbprintf(&jb, "  \"total\": %d, \"want_jp\": %d, \"want_en\": %d,\n", en.total, en.want_jp, en.want_en)
		fmt.sbprintf(&jb, "  \"both_sides\": {{\"hits\": %d, \"pct\": %.2f, \"jp_hits\": %d, \"en_hits\": %d, \"jp_exact\": %d, \"passing_switches\": %d, \"mean_ms\": %.3f, \"p50_ms\": %.3f, \"p95_ms\": %.3f}},\n",
			en.both_hits, 100.0 * f64(en.both_hits) / f64(max(en.total, 1)), en.both_jp_hits, en.both_en_hits, en.both_jp_exact, en.both_passing_en, en.both_mean_ms, en.both_p50_ms, en.both_p95_ms)
		fmt.sbprintf(&jb, "  \"left_only\": {{\"hits\": %d, \"pct\": %.2f, \"jp_hits\": %d, \"en_hits\": %d, \"passing_switches\": %d}},\n",
			en.left_only_hits, 100.0 * f64(en.left_only_hits) / f64(max(en.total, 1)), en.left_only_jp_hits, en.left_only_en_hits, en.left_only_passing_en)
		fmt.sbprintf(&jb, "  \"no_context\": {{\"stayed_jp\": %d, \"total\": %d, \"passing_switches\": %d}},\n", en.no_ctx_stayed_jp, en.total, en.no_ctx_passing_en)
		fmt.sbprintf(&jb, "  \"changed_by_a\": {{\"mozc\": %d, \"context\": %d, \"long\": %d, \"typing\": %d, \"wrong_switches_to_english\": %d}},\n",
			en.mozc_changed, en.context_changed, en.long_changed, en.typing_changed, en.wrong_switches_en)
		fmt.sbprintf(&jb, "  \"gates\": {{\"no_context_all_jp\": %v, \"zero_wrong_switches\": %v, \"all_passed\": %v}}\n",
			en.no_ctx_stayed_jp == en.total, en.wrong_switches_en == 0, ok)
		fmt.sbprintln(&jb, "}")
		_ = os.write_entire_file(out_path, transmute([]u8)strings.to_string(jb))
	}

	fmt.printf("eval:english %s (genmai-90M, real controller+worker, %d rows):\n", "PASS" if ok else "FAIL", en.total)
	fmt.printf("  both sides:  %d/%d (%.2f%%) [J=%d/%d exact=%d, E=%d/%d, passing_en=%d] mean=%.2fms p50=%.2fms p95=%.2fms\n",
		en.both_hits, en.total, 100.0 * f64(en.both_hits) / f64(max(en.total, 1)),
		en.both_jp_hits, en.want_jp, en.both_jp_exact, en.both_en_hits, en.want_en, en.both_passing_en,
		en.both_mean_ms, en.both_p50_ms, en.both_p95_ms)
	fmt.printf("  left only:   %d/%d (%.2f%%) [J=%d/%d, E=%d/%d, passing_en=%d]\n",
		en.left_only_hits, en.total, 100.0 * f64(en.left_only_hits) / f64(max(en.total, 1)),
		en.left_only_jp_hits, en.want_jp, en.left_only_en_hits, en.want_en, en.left_only_passing_en)
	fmt.printf("  no context:  %d/%d stayed Japanese [passing_en=%d]\n", en.no_ctx_stayed_jp, en.total, en.no_ctx_passing_en)
	fmt.printf("  impact of A: mozc=%d context=%d long=%d typing=%d wrong_switches_to_english=%d\n",
		en.mozc_changed, en.context_changed, en.long_changed, en.typing_changed, en.wrong_switches_en)
	return ok
}

// Self-check: verify that `drive_romaji_app_row` and `evaluate_english_rows` score the settled
// final `english.visible` state and count passing mid-sequence switches separately when a word's
// shorter prefix is an unambiguous English word (e.g. 5-letter consonant-final "maker") followed
// by a vowel yielding a Japanese dictionary reading ("makeru" -> "まける" / "負ける").
@(private = "package")
check_english_eval_passing_switch :: proc(eng: ^engine.Engine) -> bool {
	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("self-test FAIL: english-eval passing-switch runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()

	st := imk.runtime_table()
	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		fmt.eprintln("self-test FAIL: english-eval passing-switch create_controller_for_test failed")
		return false
	}
	defer {
		imk.controller_will_close(ctrl)
		imk.release_controller(ctrl)
	}
	id := imk.controller_session_id(ctrl)
	imk.controller_activate(ctrl)
	entry, found := imk.session_table_lookup(st, id)
	if !found {
		fmt.eprintln("self-test FAIL: english-eval passing-switch session lookup failed")
		return false
	}

	// 1. Real macOS lookup: "maker" (5-letter consonant-final) switches to English mid-word,
	//    then "+u" -> "makeru" ("まける" / "負ける") returns to Japanese.
	s_real, final_real, pass_real, _ := drive_romaji_app_row(st, ctrl, entry, id, "", "", "makeru")
	defer delete(s_real)
	if final_real || !pass_real || len(s_real) == 0 || s_real == "makeru" {
		fmt.eprintf("self-test FAIL: english-eval real lookup 'makeru' expected final_en=false passing_en=true jp_surface, got final_en=%v passing_en=%v surface=%q\n",
			final_real, pass_real, s_real)
		return false
	}

	// 2. Control: unambiguous English word "maker" settles on English without a passing switch back.
	s_en, final_en, pass_en, _ := drive_romaji_app_row(st, ctrl, entry, id, "", "", "maker")
	defer delete(s_en)
	if !final_en || pass_en || s_en != "maker" {
		fmt.eprintf("self-test FAIL: english-eval real lookup 'maker' expected final_en=true passing_en=false surface=\"maker\", got final_en=%v passing_en=%v surface=%q\n",
			final_en, pass_en, s_en)
		return false
	}

	// 3. Ambiguous word whose 5-letter consonant-final prefix is unambiguous English ("maker" + "u"):
	//    both "maker" and "makeru" match the spelling rule, "まける" is a dictionary word, so without
	//    a model switching it to English every pass must score Japanese and record 1 passing switch.
	orig_lookup := entry.sess.english_lookup
	defer entry.sess.english_lookup = orig_lookup
	ambig_prefix_lookup :: proc(word: string) -> bool {
		return word == "maker" || word == "makeru"
	}
	entry.sess.english_lookup = ambig_prefix_lookup

	rows := [1]App_English_Row{
		{
			want_en  = false,
			left     = "試合に",
			right    = "わけにはいかない",
			reading  = "まける",
			japanese = "負ける",
			typed    = "makeru",
		},
	}
	summary := App_English_Summary{}
	evaluate_english_rows(st, ctrl, entry, id, rows[:], &summary)
	if summary.both_hits != 1 || summary.both_jp_hits != 1 || summary.both_passing_en != 1 ||
	   summary.left_only_hits != 1 || summary.left_only_jp_hits != 1 || summary.left_only_passing_en != 1 ||
	   summary.no_ctx_stayed_jp != 1 || summary.no_ctx_passing_en != 1 {
		fmt.eprintf("self-test FAIL: english-eval ambiguous prefix-switch scoring mismatch: both=(hits=%d jp=%d pass=%d) left=(hits=%d jp=%d pass=%d) none=(jp=%d pass=%d)\n",
			summary.both_hits, summary.both_jp_hits, summary.both_passing_en,
			summary.left_only_hits, summary.left_only_jp_hits, summary.left_only_passing_en,
			summary.no_ctx_stayed_jp, summary.no_ctx_passing_en)
		return false
	}
	return true
}

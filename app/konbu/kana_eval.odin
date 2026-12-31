#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "konbu:core/kana"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

@(private = "file")
ascii_letter_to_jis_keycode :: proc(c: u8) -> (kc: u16, shifted: bool, ok: bool) {
	sh := c >= 'A' && c <= 'Z'
	lo := c + ('a' - 'A') if sh else c
	switch lo {
	case 'a': return 0x00, sh, true
	case 's': return 0x01, sh, true
	case 'd': return 0x02, sh, true
	case 'f': return 0x03, sh, true
	case 'h': return 0x04, sh, true
	case 'g': return 0x05, sh, true
	case 'z': return 0x06, sh, true
	case 'x': return 0x07, sh, true
	case 'c': return 0x08, sh, true
	case 'v': return 0x09, sh, true
	case 'b': return 0x0B, sh, true
	case 'q': return 0x0C, sh, true
	case 'w': return 0x0D, sh, true
	case 'e': return 0x0E, sh, true
	case 'r': return 0x0F, sh, true
	case 'y': return 0x10, sh, true
	case 't': return 0x11, sh, true
	case 'o': return 0x1F, sh, true
	case 'u': return 0x20, sh, true
	case 'i': return 0x22, sh, true
	case 'p': return 0x23, sh, true
	case 'l': return 0x25, sh, true
	case 'j': return 0x26, sh, true
	case 'k': return 0x28, sh, true
	case 'n': return 0x2D, sh, true
	case 'm': return 0x2E, sh, true
	}
	return 0, false, false
}

@(private = "file")
hiragana_to_kana_keys :: proc(reading: string, out: ^[dynamic]engine.Key) -> (letters_only: bool) {
	clear(out)
	letters_only = true

	// Reverse lookup for letter keys only (unshifted a..z plus shifted E/V/Z).
	kana_to_latin :: proc(r: rune) -> (latin: u8, ok: bool) {
		switch r {
		case 'ち': return 'a', true
		case 'こ': return 'b', true
		case 'そ': return 'c', true
		case 'し': return 'd', true
		case 'い': return 'e', true
		case 'は': return 'f', true
		case 'き': return 'g', true
		case 'く': return 'h', true
		case 'に': return 'i', true
		case 'ま': return 'j', true
		case 'の': return 'k', true
		case 'り': return 'l', true
		case 'も': return 'm', true
		case 'み': return 'n', true
		case 'ら': return 'o', true
		case 'せ': return 'p', true
		case 'た': return 'q', true
		case 'す': return 'r', true
		case 'と': return 's', true
		case 'か': return 't', true
		case 'な': return 'u', true
		case 'ひ': return 'v', true
		case 'て': return 'w', true
		case 'さ': return 'x', true
		case 'ん': return 'y', true
		case 'つ': return 'z', true
		case 'ぃ': return 'E', true
		case 'ゐ': return 'V', true
		case 'っ': return 'Z', true
		}
		return 0, false
	}

	split_voiced :: proc(r: rune) -> (base: rune, mark: rune, ok: bool) {
		if r == 'ゔ' do return 'う', '゛', true
		if r == 'が' || r == 'ぎ' || r == 'ぐ' || r == 'げ' || r == 'ご' ||
		   r == 'ざ' || r == 'じ' || r == 'ず' || r == 'ぜ' || r == 'ぞ' ||
		   r == 'だ' || r == 'ぢ' || r == 'づ' || r == 'で' || r == 'ど' ||
		   r == 'ば' || r == 'び' || r == 'ぶ' || r == 'べ' || r == 'ぼ' {
			return r - 1, '゛', true
		}
		if r == 'ぱ' || r == 'ぴ' || r == 'ぷ' || r == 'ぺ' || r == 'ぽ' {
			return r - 2, '゜', true
		}
		return r, 0, false
	}

	for r in reading {
		if latin, ok := kana_to_latin(r); ok {
			append(out, engine.Key{kind = .Char, r = r, latin = latin, jis_kana = true})
		} else if base, mark, is_v := split_voiced(r); is_v {
			letters_only = false
			bl, _ := kana_to_latin(base)
			append(out, engine.Key{kind = .Char, r = base, latin = bl, jis_kana = true})
			append(out, engine.Key{kind = .Char, r = mark, jis_kana = true})
		} else {
			letters_only = false
			append(out, engine.Key{kind = .Char, r = r, jis_kana = (r >= 0x3041 && r <= 0x30FC)})
		}
	}
	if len(out) < 2 {
		letters_only = false
	}
	return letters_only
}

@(private = "file")
drive_kana_keys_row :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	left: string,
	right: string,
	keys: []engine.Key,
	strip_latin: bool = false,
) -> (surface: string, final_en: bool, settle_ns: i64) {
	init_doc := strings.concatenate({left, right})
	defer delete(init_doc)

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, init_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return "", false, 0
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA)
	entry.sess.comp.live = true

	for raw_k in keys {
		k := raw_k
		if strip_latin {
			k.latin = 0
		}
		_ = imk.session_handle_key(st, id, &c, k)
	}

	t0 := time.tick_now()
	pump_until_pause_settled(st, entry, id, 3 * time.Second)
	settle_ns = time.duration_nanoseconds(time.tick_since(t0))
	final_en = entry.sess.english.visible

	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
	doc := imk.fake_client_text(&fc)
	if len(doc) >= len(left) + len(right) && strings.has_prefix(doc, left) && strings.has_suffix(doc, right) {
		mid := engine.strip_auto_space(doc[len(left):len(doc) - len(right)], entry.auto_space_available)
		surface, _ = strings.clone(mid)
	}
	return surface, final_en, settle_ns
}

@(private = "file")
drive_kana_list_row :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	left: string,
	right: string,
	keys: []engine.Key,
	typed: string,
) -> (letters_first: bool, jp_first: bool) {
	init_doc := strings.concatenate({left, right})
	defer delete(init_doc)

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, init_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return false, false
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA)
	entry.sess.comp.live = true

	for k in keys {
		_ = imk.session_handle_key(st, id, &c, k)
	}
	pump_until_pause_settled(st, entry, id, 3 * time.Second)
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Space})
	dl := time.tick_add(time.tick_now(), 3 * time.Second)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		if entry.active_ticket == 0 && !entry.english_pending_valid do break
		imk.pump_main_runloop(0.001)
	}

	cands, focused := engine.session_seg_candidates(&entry.sess)
	if len(cands) > 0 && focused == 0 {
		if cands[0].surface == typed {
			letters_first = true
		} else {
			jp_first = true
		}
	}
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Escape})
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
	return letters_first, jp_first
}

@(private = "file")
ascii_to_kana_keys :: proc(typed: string, out: ^[dynamic]engine.Key) -> bool {
	clear(out)
	for i in 0 ..< len(typed) {
		c := typed[i]
		kc, sh, ok := ascii_letter_to_jis_keycode(c)
		if !ok do return false
		cp := kana.jis_kana_lookup(kc, sh)
		if cp == 0 do return false
		append(out, engine.Key{
			kind     = .Char,
			r        = rune(cp),
			latin    = c,
			jis_kana = true,
		})
	}
	return len(out) > 0
}

@(private = "package")
run_kana_letters_eval :: proc(
	dict_path: string,
	eval_dir: string,
	model_dir: string,
	out_path: string,
) -> bool {
	ensure_self_test_app()

	kl_path, _ := filepath.join({eval_dir, "kana_letters.tsv"}, context.allocator)
	defer delete(kl_path)
	kl_rows, kl_raw, kl_ok := load_english_rows(kl_path, require_canonical = false)
	if !kl_ok || len(kl_rows) == 0 {
		fmt.eprintln("eval:kana_letters FAIL: could not load eval/kana_letters.tsv")
		return false
	}
	defer {
		delete(kl_rows)
		delete(kl_raw)
	}

	mozc_path, _ := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	defer delete(mozc_path)
	ctx_path, _ := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	defer delete(ctx_path)
	long_path, _ := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	defer delete(long_path)
	typing_path, _ := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	defer delete(typing_path)
	en_path, _ := filepath.join({eval_dir, "english.tsv"}, context.allocator)
	defer delete(en_path)

	mozc_rows, mozc_raw, mozc_ok := load_mozc_rows(mozc_path)
	ctx_rows, ctx_raw, ctx_ok := load_context_rows(ctx_path)
	long_rows, long_raw, long_ok := load_long_rows(long_path)
	typing_rows, typing_raw, typing_ok := load_typing_rows(typing_path)
	en_rows, en_raw, en_ok := load_english_rows(en_path, require_canonical = true)
	if !mozc_ok || !ctx_ok || !long_ok || !typing_ok || !en_ok {
		fmt.eprintln("eval:kana_letters FAIL: could not load standard eval datasets")
		return false
	}
	defer {
		for r in mozc_rows { delete(r.id) }
		delete(mozc_rows); delete(mozc_raw)
		delete(ctx_rows); delete(ctx_raw)
		delete(long_rows); delete(long_raw)
		delete(typing_rows); delete(typing_raw)
		delete(en_rows); delete(en_raw)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("eval:kana_letters FAIL: dict open error (%v)\n", derr)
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
		fmt.eprintln("eval:kana_letters FAIL: genmai-90M did not reach Ready")
		return false
	}

	warm := drive_app_row(st, ctrl, entry, id, "", "", "きょうはいいてんき", true, false)
	delete(warm.surface)

	keys_buf := make([dynamic]engine.Key, 0, 128)
	defer delete(keys_buf)

	// 1. Evaluate eval/kana_letters.tsv (100 rows) in Kana mode through real controller:
	//    pre-Space commit (unchanged) and Space candidate-list leader (letters vs Japanese).
	kl_j_ctx_tot, kl_j_ctx_ok := 0, 0
	kl_j_no_tot, kl_j_no_ok := 0, 0
	kl_e_ctx_tot, kl_e_ctx_ok := 0, 0
	kl_e_no_tot, kl_e_no_ok := 0, 0
	list_j_ctx_jp, list_j_ctx_en := 0, 0
	list_j_no_jp, list_j_no_en := 0, 0
	list_e_ctx_en, list_e_ctx_jp := 0, 0
	list_e_no_en, list_e_no_jp := 0, 0
	kl_lats := make([dynamic]i64, 0, len(kl_rows))
	defer delete(kl_lats)
	kl_sum_ns: i64 = 0

	for row in kl_rows {
		if !ascii_to_kana_keys(row.typed, &keys_buf) do continue
		has_ctx := len(row.left) > 0 || len(row.right) > 0
		surf, is_en, ns := drive_kana_keys_row(st, ctrl, entry, id, row.left, row.right, keys_buf[:])
		defer delete(surf)
		append(&kl_lats, ns)
		kl_sum_ns += ns
		if row.want_en {
			hit := is_en && surf == row.typed
			if has_ctx {
				kl_e_ctx_tot += 1
				if hit do kl_e_ctx_ok += 1
			} else {
				kl_e_no_tot += 1
				if hit do kl_e_no_ok += 1
			}
		} else {
			hit := !is_en && surf != row.typed
			if has_ctx {
				kl_j_ctx_tot += 1
				if hit do kl_j_ctx_ok += 1
			} else {
				kl_j_no_tot += 1
				if hit do kl_j_no_ok += 1
			}
		}

		letters_first, jp_first := drive_kana_list_row(st, ctrl, entry, id, row.left, row.right, keys_buf[:], row.typed)
		if row.want_en {
			if has_ctx {
				if letters_first do list_e_ctx_en += 1
				else if jp_first do list_e_ctx_jp += 1
			} else {
				if letters_first do list_e_no_en += 1
				else if jp_first do list_e_no_jp += 1
			}
		} else {
			if has_ctx {
				if jp_first do list_j_ctx_jp += 1
				else if letters_first do list_j_ctx_en += 1
			} else {
				if jp_first do list_j_no_jp += 1
				else if letters_first do list_j_no_en += 1
			}
		}
	}
	kl_p50, kl_p95, _, _ := percentiles_ms(kl_lats[:])
	kl_mean := f64(kl_sum_ns) / f64(max(len(kl_lats), 1)) / 1e6

	// 2. Compare Kana mode across mozc, context, long, typing, english:
	//    every difference listed by dataset, 1-based row number, and kind.
	Kana_Diff :: struct {
		dataset: string,
		row_num: int,
		kind:    string,
	}
	diffs := make([dynamic]Kana_Diff, 0, 64)
	defer delete(diffs)

	jp_all_total := 0
	jp_all_same := 0
	jp_letters_total := 0
	jp_letters_stayed := 0

	check_jp_kana_dataset :: proc(
		st: ^imk.Session_Table,
		ctrl: rawptr,
		entry: ^imk.Session_Entry,
		id: imk.Session_ID,
		dataset: string,
		row_num: int,
		left: string,
		right: string,
		reading: string,
		keys_buf: ^[dynamic]engine.Key,
		jp_all_total: ^int,
		jp_all_same: ^int,
		jp_letters_total: ^int,
		jp_letters_stayed: ^int,
		diffs: ^[dynamic]Kana_Diff,
	) {
		letters_only := hiragana_to_kana_keys(reading, keys_buf)
		if len(keys_buf) == 0 {
			return
		}
		jp_all_total^ += 1
		s_new, en_new, _ := drive_kana_keys_row(st, ctrl, entry, id, left, right, keys_buf[:], strip_latin = false)
		defer delete(s_new)
		s_base, _, _ := drive_kana_keys_row(st, ctrl, entry, id, left, right, keys_buf[:], strip_latin = true)
		defer delete(s_base)
		same := s_new == s_base
		if same {
			jp_all_same^ += 1
		}
		if letters_only {
			jp_letters_total^ += 1
			if !en_new && same {
				jp_letters_stayed^ += 1
			} else if !en_new {
				jp_letters_stayed^ += 1
				append(diffs, Kana_Diff{dataset = dataset, row_num = row_num, kind = "jp_letters_only_surface_diff"})
			} else {
				append(diffs, Kana_Diff{dataset = dataset, row_num = row_num, kind = "jp_letters_only_switched_to_letters"})
			}
		} else if !same || en_new {
			if en_new {
				append(diffs, Kana_Diff{dataset = dataset, row_num = row_num, kind = "jp_mixed_switched_to_letters"})
			} else {
				append(diffs, Kana_Diff{dataset = dataset, row_num = row_num, kind = "jp_mixed_surface_diff"})
			}
		}
	}

	for row, idx in mozc_rows {
		check_jp_kana_dataset(st, ctrl, entry, id, "mozc", idx + 1, "", "", row.reading, &keys_buf, &jp_all_total, &jp_all_same, &jp_letters_total, &jp_letters_stayed, &diffs)
	}
	for row, idx in ctx_rows {
		check_jp_kana_dataset(st, ctrl, entry, id, "context", idx + 1, row.left, row.right, row.reading, &keys_buf, &jp_all_total, &jp_all_same, &jp_letters_total, &jp_letters_stayed, &diffs)
	}
	for row, idx in long_rows {
		check_jp_kana_dataset(st, ctrl, entry, id, "long", idx + 1, "", "", row.reading, &keys_buf, &jp_all_total, &jp_all_same, &jp_letters_total, &jp_letters_stayed, &diffs)
	}
	// typing.tsv: convert romaji keys to their emitted hiragana reading first via engine, then check Kana mode.
	{
		tmp_sess, ts_err := engine.session_init(eng, live = false, model_off = true)
		if ts_err == .None {
			defer engine.session_destroy(&tmp_sess)
			for row, idx in typing_rows {
				engine.session_reset(&tmp_sess)
				for ci in 0 ..< len(row.keys) {
					_, _ = engine.session_key(&tmp_sess, engine.Key{kind = .Char, r = rune(row.keys[ci])})
				}
				fin, _ := engine.session_key(&tmp_sess, engine.Key{kind = .Enter})
				if len(fin.inserted_reading) > 0 {
					rd_copy, _ := strings.clone(fin.inserted_reading)
					defer delete(rd_copy)
					check_jp_kana_dataset(st, ctrl, entry, id, "typing", idx + 1, "", "", rd_copy, &keys_buf, &jp_all_total, &jp_all_same, &jp_letters_total, &jp_letters_stayed, &diffs)
				}
			}
		}
	}
	// english.tsv in Kana mode: compare Point 7 Self-LM decision vs pure Japanese (no Latin tracking).
	en_kana_switched := 0
	for row, idx in en_rows {
		if !ascii_to_kana_keys(row.typed, &keys_buf) do continue
		s_new, en_new, _ := drive_kana_keys_row(st, ctrl, entry, id, row.left, row.right, keys_buf[:], strip_latin = false)
		defer delete(s_new)
		s_base, _, _ := drive_kana_keys_row(st, ctrl, entry, id, row.left, row.right, keys_buf[:], strip_latin = true)
		defer delete(s_base)
		if s_new != s_base {
			if en_new {
				en_kana_switched += 1
				append(&diffs, Kana_Diff{
					dataset = "english",
					row_num = idx + 1,
					kind    = "english_row_switched_to_letters_want_en" if row.want_en else "english_row_switched_to_letters_want_jp",
				})
			} else {
				append(&diffs, Kana_Diff{dataset = "english", row_num = idx + 1, kind = "english_row_surface_diff"})
			}
		}
	}

	kl_j_tot := kl_j_ctx_tot + kl_j_no_tot
	kl_j_ok := kl_j_ctx_ok + kl_j_no_ok
	kl_e_tot := kl_e_ctx_tot + kl_e_no_tot
	kl_e_ok := kl_e_ctx_ok + kl_e_no_ok
	kl_j_pct := 100.0 * f64(kl_j_ok) / f64(max(kl_j_tot, 1))
	kl_e_pct := 100.0 * f64(kl_e_ok) / f64(max(kl_e_tot, 1))

	list_j_tot_jp := list_j_ctx_jp + list_j_no_jp
	list_j_tot_en := list_j_ctx_en + list_j_no_en
	list_e_tot_en := list_e_ctx_en + list_e_no_en
	list_e_tot_jp := list_e_ctx_jp + list_e_no_jp
	list_j_ctx_jp_pct := 100.0 * f64(list_j_ctx_jp) / f64(max(kl_j_ctx_tot, 1))
	list_j_no_jp_pct := 100.0 * f64(list_j_no_jp) / f64(max(kl_j_no_tot, 1))
	list_j_tot_jp_pct := 100.0 * f64(list_j_tot_jp) / f64(max(kl_j_tot, 1))
	list_e_ctx_en_pct := 100.0 * f64(list_e_ctx_en) / f64(max(kl_e_ctx_tot, 1))
	list_e_no_en_pct := 100.0 * f64(list_e_no_en) / f64(max(kl_e_no_tot, 1))
	list_e_tot_en_pct := 100.0 * f64(list_e_tot_en) / f64(max(kl_e_tot, 1))

	// Combine standard-dataset letters-only JP rows + kana_letters.tsv JP rows for retention reporting.
	std_jp_pct := 100.0 * f64(jp_letters_stayed) / f64(max(jp_letters_total, 1)) if jp_letters_total > 0 else 100.0
	all_jp_tot := jp_letters_total + kl_j_tot
	all_jp_ok := jp_letters_stayed + kl_j_ok
	all_jp_pct := 100.0 * f64(all_jp_ok) / f64(max(all_jp_tot, 1))

	list_jp_ctx_ge_95 := list_j_ctx_jp_pct >= 95.0
	gate_ok := kl_j_pct >= 97.0 && std_jp_pct >= 97.0 && all_jp_pct >= 97.0 && list_jp_ctx_ge_95

	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)
		fmt.sbprintln(&jb, "{")
		fmt.sbprintf(&jb, "  \"kana_letters_tsv\": {{\"total\": %d, \"jp_ctx\": {{\"ok\": %d, \"total\": %d}}, \"jp_no_ctx\": {{\"ok\": %d, \"total\": %d}}, \"jp_total\": {{\"ok\": %d, \"total\": %d, \"pct\": %.2f}}, \"en_ctx\": {{\"ok\": %d, \"total\": %d}}, \"en_no_ctx\": {{\"ok\": %d, \"total\": %d}}, \"en_total\": {{\"ok\": %d, \"total\": %d, \"pct\": %.2f}}, \"mean_ms\": %.3f, \"p50_ms\": %.3f, \"p95_ms\": %.3f}},\n",
			len(kl_rows), kl_j_ctx_ok, kl_j_ctx_tot, kl_j_no_ok, kl_j_no_tot, kl_j_ok, kl_j_tot, kl_j_pct,
			kl_e_ctx_ok, kl_e_ctx_tot, kl_e_no_ok, kl_e_no_tot, kl_e_ok, kl_e_tot, kl_e_pct,
			kl_mean, kl_p50, kl_p95)
		fmt.sbprintf(&jb, "  \"kana_letters_list\": {{\"jp_ctx\": {{\"jp_first\": %d, \"letters_first\": %d, \"total\": %d, \"jp_first_pct\": %.2f}}, \"jp_no_ctx\": {{\"jp_first\": %d, \"letters_first\": %d, \"total\": %d, \"jp_first_pct\": %.2f}}, \"jp_total\": {{\"jp_first\": %d, \"letters_first\": %d, \"total\": %d, \"jp_first_pct\": %.2f}}, \"en_ctx\": {{\"letters_first\": %d, \"jp_first\": %d, \"total\": %d, \"letters_first_pct\": %.2f}}, \"en_no_ctx\": {{\"letters_first\": %d, \"jp_first\": %d, \"total\": %d, \"letters_first_pct\": %.2f}}, \"en_total\": {{\"letters_first\": %d, \"jp_first\": %d, \"total\": %d, \"letters_first_pct\": %.2f}}}},\n",
			list_j_ctx_jp, list_j_ctx_en, kl_j_ctx_tot, list_j_ctx_jp_pct,
			list_j_no_jp, list_j_no_en, kl_j_no_tot, list_j_no_jp_pct,
			list_j_tot_jp, list_j_tot_en, kl_j_tot, list_j_tot_jp_pct,
			list_e_ctx_en, list_e_ctx_jp, kl_e_ctx_tot, list_e_ctx_en_pct,
			list_e_no_en, list_e_no_jp, kl_e_no_tot, list_e_no_en_pct,
			list_e_tot_en, list_e_tot_jp, kl_e_tot, list_e_tot_en_pct)
		fmt.sbprintf(&jb, "  \"standard_datasets_kana_all\": {{\"jp_same\": %d, \"jp_total\": %d}},\n",
			jp_all_same, jp_all_total)
		fmt.sbprintf(&jb, "  \"standard_datasets_kana_letters_only\": {{\"jp_stayed\": %d, \"jp_total\": %d, \"jp_pct\": %.2f, \"english_tsv_switched\": %d}},\n",
			jp_letters_stayed, jp_letters_total, std_jp_pct, en_kana_switched)
		fmt.sbprintf(&jb, "  \"combined_jp_letters_only\": {{\"stayed\": %d, \"total\": %d, \"pct\": %.2f}},\n",
			all_jp_ok, all_jp_tot, all_jp_pct)
		fmt.sbprintln(&jb, "  \"kana_differences\": [")
		for d, di in diffs {
			comma := "," if di + 1 < len(diffs) else ""
			fmt.sbprintf(&jb, "    {{\"dataset\": \"%s\", \"row\": %d, \"kind\": \"%s\"}}%s\n", d.dataset, d.row_num, d.kind, comma)
		}
		fmt.sbprintln(&jb, "  ],")
		fmt.sbprintf(&jb, "  \"gates\": {{\"kana_letters_jp_ge_97\": %v, \"standard_jp_ge_97\": %v, \"combined_jp_ge_97\": %v, \"kana_list_jp_ctx_ge_95\": %v, \"all_passed\": %v}}\n",
			kl_j_pct >= 97.0, std_jp_pct >= 97.0, all_jp_pct >= 97.0, list_jp_ctx_ge_95, gate_ok)
		fmt.sbprintln(&jb, "}")
		_ = os.write_entire_file(out_path, transmute([]u8)strings.to_string(jb))
	}

	fmt.printf("eval:kana_letters %s (genmai-90M, real controller+worker, Kana mode):\n", "PASS" if gate_ok else "FAIL")
	fmt.printf("  kana_letters.tsv (%d rows): J stayed=%d/%d (%.2f%%) [ctx=%d/%d, no_ctx=%d/%d], E found=%d/%d (%.2f%%) [ctx=%d/%d, no_ctx=%d/%d] mean=%.2fms p50=%.2fms p95=%.2fms\n",
		len(kl_rows), kl_j_ok, kl_j_tot, kl_j_pct, kl_j_ctx_ok, kl_j_ctx_tot, kl_j_no_ok, kl_j_no_tot,
		kl_e_ok, kl_e_tot, kl_e_pct, kl_e_ctx_ok, kl_e_ctx_tot, kl_e_no_ok, kl_e_no_tot,
		kl_mean, kl_p50, kl_p95)
	fmt.printf("  kana_letters.tsv list leader: J jp_first=%d/%d (%.2f%%) letters_first=%d/%d [ctx: jp=%d/%d (%.2f%%) letters=%d/%d; no_ctx: jp=%d/%d (%.2f%%) letters=%d/%d], E letters_first=%d/%d (%.2f%%) jp_first=%d/%d [ctx: letters=%d/%d (%.2f%%) jp=%d/%d; no_ctx: letters=%d/%d (%.2f%%) jp=%d/%d]\n",
		list_j_tot_jp, kl_j_tot, list_j_tot_jp_pct, list_j_tot_en, kl_j_tot,
		list_j_ctx_jp, kl_j_ctx_tot, list_j_ctx_jp_pct, list_j_ctx_en, kl_j_ctx_tot,
		list_j_no_jp, kl_j_no_tot, list_j_no_jp_pct, list_j_no_en, kl_j_no_tot,
		list_e_tot_en, kl_e_tot, list_e_tot_en_pct, list_e_tot_jp, kl_e_tot,
		list_e_ctx_en, kl_e_ctx_tot, list_e_ctx_en_pct, list_e_ctx_jp, kl_e_ctx_tot,
		list_e_no_en, kl_e_no_tot, list_e_no_en_pct, list_e_no_jp, kl_e_no_tot)
	fmt.printf("  standard datasets all JP in Kana mode: identical=%d/%d; letters-only JP stayed=%d/%d (%.2f%%); english.tsv switched=%d/%d; total diffs=%d\n",
		jp_all_same, jp_all_total, jp_letters_stayed, jp_letters_total, std_jp_pct, en_kana_switched, len(en_rows), len(diffs))
	for d in diffs {
		fmt.printf("    diff: dataset=%s row=%d kind=%s\n", d.dataset, d.row_num, d.kind)
	}
	return gate_ok
}

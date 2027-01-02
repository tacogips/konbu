#+build darwin
package konbu_app

// Types every row of a file through the real key path and writes what the client showed after each
// key and what was committed. tests/test_rows.py compares the result with the recorded one, so that
// a change in any single row is seen, also when the totals of the evaluations stay the same.

import "core:fmt"
import "core:os"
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

// Keys which are not characters, as they are written in the input file.
@(private = "file")
special_key :: proc(r: rune) -> (k: engine.Key, ok: bool) {
	switch r {
	case '␣': return engine.Key{kind = .Space}, true
	case '⏎': return engine.Key{kind = .Enter}, true
	case '↶': return engine.Key{kind = .Undo}, true
	case '⌫': return engine.Key{kind = .Backspace}, true
	case '⎋': return engine.Key{kind = .Escape}, true
	case '←': return engine.Key{kind = .Left}, true
	case '→': return engine.Key{kind = .Right}, true
	case '⇤': return engine.Key{kind = .Left, mods = {.Shift}}, true
	case '⇥': return engine.Key{kind = .Right, mods = {.Shift}}, true
	case '↑': return engine.Key{kind = .Up}, true
	case '↓': return engine.Key{kind = .Down}, true
	}
	return {}, false
}

// Physical JIS keyboard ASCII byte -> exact Kana Key delivered by translate_raw_key_event.
@(private = "file")
jis_ascii_to_kana_key :: proc(c: u8) -> (k: engine.Key, ok: bool) {
	if c < 0x21 || c > 0x7E do return {}, false
	switch c {
	case '!':  return engine.Key{kind = .Char, r = 'ぬ', mods = {.Shift}, latin = '!', jis_kana = true}, true
	case '"':  return engine.Key{kind = .Char, r = 'ふ', mods = {.Shift}, latin = '"', jis_kana = true}, true
	case '#':  return engine.Key{kind = .Char, r = 'ぁ', mods = {.Shift}, latin = '#', jis_kana = true}, true
	case '$':  return engine.Key{kind = .Char, r = 'ぅ', mods = {.Shift}, latin = '$', jis_kana = true}, true
	case '%':  return engine.Key{kind = .Char, r = 'ぇ', mods = {.Shift}, latin = '%', jis_kana = true}, true
	case '&':  return engine.Key{kind = .Char, r = 'ぉ', mods = {.Shift}, latin = '&', jis_kana = true}, true
	case '\'': return engine.Key{kind = .Char, r = 'ゃ', mods = {.Shift}, latin = '\'', jis_kana = true}, true
	case '(':  return engine.Key{kind = .Char, r = 'ゅ', mods = {.Shift}, latin = '(', jis_kana = true}, true
	case ')':  return engine.Key{kind = .Char, r = 'ょ', mods = {.Shift}, latin = ')', jis_kana = true}, true
	case '1':  return engine.Key{kind = .Char, r = 'ぬ', latin = '1', jis_kana = true}, true
	case '2':  return engine.Key{kind = .Char, r = 'ふ', latin = '2', jis_kana = true}, true
	case '3':  return engine.Key{kind = .Char, r = 'あ', latin = '3', jis_kana = true}, true
	case '4':  return engine.Key{kind = .Char, r = 'う', latin = '4', jis_kana = true}, true
	case '5':  return engine.Key{kind = .Char, r = 'え', latin = '5', jis_kana = true}, true
	case '6':  return engine.Key{kind = .Char, r = 'お', latin = '6', jis_kana = true}, true
	case '7':  return engine.Key{kind = .Char, r = 'や', latin = '7', jis_kana = true}, true
	case '8':  return engine.Key{kind = .Char, r = 'ゆ', latin = '8', jis_kana = true}, true
	case '9':  return engine.Key{kind = .Char, r = 'よ', latin = '9', jis_kana = true}, true
	case '0':  return engine.Key{kind = .Char, r = 'わ', latin = '0', jis_kana = true}, true
	case '-':  return engine.Key{kind = .Char, r = 'ほ', latin = '-', jis_kana = true}, true
	case '=':  return engine.Key{kind = .Char, r = 'ー', mods = {.Shift}, latin = '=', jis_kana = true}, true
	case '^':  return engine.Key{kind = .Char, r = 'へ', latin = '^', jis_kana = true}, true
	case '~':  return engine.Key{kind = .Char, r = 'ゑ', mods = {.Shift}, latin = '~', jis_kana = true}, true
	case '\\': return engine.Key{kind = .Char, r = 'ー', latin = '\\', jis_kana = true}, true
	case '|':  return engine.Key{kind = .Char, r = 'ー', mods = {.Shift}, latin = '|', jis_kana = true}, true
	case '@':  return engine.Key{kind = .Char, r = '゛', latin = '@', jis_kana = true}, true
	case '`':  return engine.Key{kind = .Char, r = '゛', mods = {.Shift}, latin = '`', jis_kana = true}, true
	case '[':  return engine.Key{kind = .Char, r = '゜', latin = '[', jis_kana = true}, true
	case '{':  return engine.Key{kind = .Char, r = '「', mods = {.Shift}, latin = '{', jis_kana = true}, true
	case ';':  return engine.Key{kind = .Char, r = 'れ', latin = ';', jis_kana = true}, true
	case '+':  return engine.Key{kind = .Char, r = 'れ', mods = {.Shift}, latin = '+', jis_kana = true}, true
	case ':':  return engine.Key{kind = .Char, r = 'け', latin = ':', jis_kana = true}, true
	case '*':  return engine.Key{kind = .Char, r = 'ヶ', mods = {.Shift}, latin = '*', jis_kana = true}, true
	case ']':  return engine.Key{kind = .Char, r = 'む', latin = ']', jis_kana = true}, true
	case '}':  return engine.Key{kind = .Char, r = '」', mods = {.Shift}, latin = '}', jis_kana = true}, true
	case ',':  return engine.Key{kind = .Char, r = 'ね', latin = ',', jis_kana = true}, true
	case '<':  return engine.Key{kind = .Char, r = '、', mods = {.Shift}, latin = '<', jis_kana = true}, true
	case '.':  return engine.Key{kind = .Char, r = 'る', latin = '.', jis_kana = true}, true
	case '>':  return engine.Key{kind = .Char, r = '。', mods = {.Shift}, latin = '>', jis_kana = true}, true
	case '/':  return engine.Key{kind = .Char, r = 'め', latin = '/', jis_kana = true}, true
	case '?':  return engine.Key{kind = .Char, r = '・', mods = {.Shift}, latin = '?', jis_kana = true}, true
	case '_':  return engine.Key{kind = .Char, r = 'ろ', mods = {.Shift}, latin = '_', jis_kana = true}, true
	}
	sh := c >= 'A' && c <= 'Z'
	lo := c + ('a' - 'A') if sh else c
	kc: u16 = 0
	switch lo {
	case 'a': kc = 0x00; case 's': kc = 0x01; case 'd': kc = 0x02; case 'f': kc = 0x03
	case 'h': kc = 0x04; case 'g': kc = 0x05; case 'z': kc = 0x06; case 'x': kc = 0x07
	case 'c': kc = 0x08; case 'v': kc = 0x09; case 'b': kc = 0x0B; case 'q': kc = 0x0C
	case 'w': kc = 0x0D; case 'e': kc = 0x0E; case 'r': kc = 0x0F; case 'y': kc = 0x10
	case 't': kc = 0x11; case 'o': kc = 0x1F; case 'u': kc = 0x20; case 'i': kc = 0x22
	case 'p': kc = 0x23; case 'l': kc = 0x25; case 'j': kc = 0x26; case 'k': kc = 0x28
	case 'n': kc = 0x2D; case 'm': kc = 0x2E
	case: return {}, false
	}
	cp := kana.jis_kana_lookup(kc, sh)
	if cp == 0 do return {}, false
	mods: engine.Key_Mods = {.Shift} if sh else {}
	return engine.Key{kind = .Char, r = rune(cp), mods = mods, latin = c, jis_kana = true}, true
}

@(private = "file")
bracket_input_to_keys :: proc(input: string, is_jis: bool, out: ^[dynamic]engine.Key) -> bool {
	clear(out)

	kana_to_latin :: proc(r: rune, is_jis: bool) -> (latin: u8, shifted: bool, ok: bool) {
		switch r {
		case 'ぬ': return '1', false, true; case 'ふ': return '2', false, true; case 'あ': return '3', false, true
		case 'う': return '4', false, true; case 'え': return '5', false, true; case 'お': return '6', false, true
		case 'や': return '7', false, true; case 'ゆ': return '8', false, true; case 'よ': return '9', false, true
		case 'わ': return '0', false, true; case 'ほ': return '-', false, true
		case 'へ': return ('^' if is_jis else '='), false, true
		case 'た': return 'q', false, true; case 'て': return 'w', false, true; case 'い': return 'e', false, true
		case 'す': return 'r', false, true; case 'か': return 't', false, true; case 'ん': return 'y', false, true
		case 'な': return 'u', false, true; case 'に': return 'i', false, true; case 'ら': return 'o', false, true
		case 'せ': return 'p', false, true
		case '゛': return ('@' if is_jis else '['), false, true
		case '゜': return ('[' if is_jis else ']'), false, true
		case 'ち': return 'a', false, true; case 'と': return 's', false, true; case 'し': return 'd', false, true
		case 'は': return 'f', false, true; case 'き': return 'g', false, true; case 'く': return 'h', false, true
		case 'ま': return 'j', false, true; case 'の': return 'k', false, true; case 'り': return 'l', false, true
		case 'れ': return ';', false, true
		case 'け': return (':' if is_jis else '\''), false, true
		case 'む': return (']' if is_jis else '\\'), false, true
		case 'つ': return 'z', false, true; case 'さ': return 'x', false, true; case 'そ': return 'c', false, true
		case 'ひ': return 'v', false, true; case 'こ': return 'b', false, true; case 'み': return 'n', false, true
		case 'も': return 'm', false, true; case 'ね': return ',', false, true; case 'る': return '.', false, true
		case 'め': return '/', false, true
		case 'ろ': return ('_' if is_jis else '`'), is_jis, true
		case 'ー': return ('\\' if is_jis else '_'), !is_jis, true
		case 'ぁ': return '#', true, true; case 'ぅ': return '$', true, true; case 'ぇ': return '%', true, true
		case 'ぉ': return ('&' if is_jis else '^'), true, true
		case 'ゃ': return ('\'' if is_jis else '&'), true, true
		case 'ゅ': return ('(' if is_jis else '*'), true, true
		case 'ょ': return (')' if is_jis else '('), true, true
		case 'を': return (')' if !is_jis else '0'), true, true
		case 'ぃ': return 'E', true, true; case 'ゐ': return 'V', true, true; case 'っ': return 'Z', true, true
		case '、': return '<', true, true; case '。': return '>', true, true
		case '「': return ('{' if is_jis else '}'), true, true
		case '」': return ('}' if is_jis else '+'), true, true
		case 'ヶ': return ('*' if is_jis else '~'), true, true
		}
		return 0, false, false
	}

	split_voiced :: proc(r: rune, is_jis: bool) -> (base: rune, mark: rune, mark_lat: u8, ok: bool) {
		d_lat: u8 = '@' if is_jis else '['
		h_lat: u8 = '[' if is_jis else ']'
		if r == 'ゔ' do return 'う', '゛', d_lat, true
		if r == 'が' || r == 'ぎ' || r == 'ぐ' || r == 'げ' || r == 'ご' ||
		   r == 'ざ' || r == 'じ' || r == 'ず' || r == 'ぜ' || r == 'ぞ' ||
		   r == 'だ' || r == 'ぢ' || r == 'づ' || r == 'で' || r == 'ど' ||
		   r == 'ば' || r == 'び' || r == 'ぶ' || r == 'べ' || r == 'ぼ' {
			return r - 1, '゛', d_lat, true
		}
		if r == 'ぱ' || r == 'ぴ' || r == 'ぷ' || r == 'ぺ' || r == 'ぽ' {
			return r - 2, '゜', h_lat, true
		}
		return r, 0, 0, false
	}

	for r in input {
		if key, special := special_key(r); special {
			append(out, key)
		} else if r >= 0x21 && r <= 0x7E {
			k: engine.Key
			ok: bool
			if is_jis {
				k, ok = jis_ascii_to_kana_key(u8(r))
			} else {
				k, ok = us_ascii_to_kana_key(u8(r))
				if ok && ((r >= 'A' && r <= 'Z') || strings.contains_rune("!@#$%^&*()_+{}|:\"<>?~", r)) {
					k.mods += {.Shift}
				}
			}
			if !ok do return false
			append(out, k)
		} else if lat, sh, ok := kana_to_latin(r, is_jis); ok {
			mods: engine.Key_Mods = {.Shift} if sh else {}
			append(out, engine.Key{kind = .Char, r = r, mods = mods, latin = lat, jis_kana = true})
		} else if base, mark, mlat, is_v := split_voiced(r, is_jis); is_v {
			bl, bsh, bok := kana_to_latin(base, is_jis)
			if !bok do return false
			bmods: engine.Key_Mods = {.Shift} if bsh else {}
			append(out, engine.Key{kind = .Char, r = base, mods = bmods, latin = bl, jis_kana = true})
			append(out, engine.Key{kind = .Char, r = mark, latin = mlat, jis_kana = true})
		} else {
			return false
		}
	}
	return len(out) > 0
}

@(private = "file")
settle_row :: proc(st: ^imk.Session_Table, entry: ^imk.Session_Entry, limit: time.Duration) -> bool {
	dl := time.tick_add(time.tick_now(), limit)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		if entry.active_ticket == 0 && !entry.english_pending_valid && !entry.sess.comp.held do return true
		imk.pump_main_runloop(0.001)
	}
	return false
}

// Input: id<TAB>mode<TAB>text. Modes: `romaji` and `kana` take hiragana and ASCII and press the keys a
// person would press; `keys` takes the US keys themselves, in romaji input, and the special keys above.
// Kana layout traces use us/jis-live/classic-fast/pause/late/single-pause.
// Single-pause rows pause only before the closing key and final Space.
// Pauses add an intermediate client snapshot and a final duration in nanoseconds.
// Text before U+241E stands in the client to the left of the cursor before the first key.
// Output: id<TAB>mode<TAB>text<TAB>shown after each key, joined by U+241F<TAB>after the pause<TAB>committed
// <TAB>the candidate list open before commit, joined by U+241F (first page in legacy modes).
run_rows_eval :: proc(dict_path, in_path, out_path, model_dir: string, with_model: bool) -> bool {
	data, rerr := os.read_entire_file_from_path(in_path, context.allocator)
	if rerr != nil {
		fmt.eprintf("rows_eval: cannot read %s\n", in_path)
		return false
	}
	defer delete(data)
	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("rows_eval: cannot open dictionary %s: %v\n", dict_path, derr)
		return false
	}
	defer dictfile.close(&df)
	eng, aerr := new(engine.Engine)
	if aerr != .None do return false
	defer free(eng)
	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintln("rows_eval: engine.init failed")
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)
	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("rows_eval: runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()
	if with_model {
		if !imk.session_table_configure_model(st, imk.Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = gpt2_metal.adapter(), dir = model_dir, rank_deadline_ms = 200},
			initial_model_name = "genmai-90M",
			use_context        = true,
			context_range      = model.default_context_range(),
		}) {
			fmt.eprintln("rows_eval: configure_model failed")
			return false
		}
	}
	ctrl := imk.create_controller_for_test()
	if ctrl == nil do return false
	defer imk.release_controller(ctrl)
	id := imk.controller_session_id(ctrl)
	imk.controller_activate(ctrl)
	entry, eok := imk.session_table_lookup(st, id)
	if !eok do return false
	if with_model {
		snap, wok := worker.wait_for_have(imk.session_table_worker(st), 1, 20 * time.Second)
		if !wok || snap.model_state != request.Model.Ready {
			fmt.eprintf("rows_eval: the model is not ready (state=%v)\n", snap.model_state)
			return false
		}
	}

	out: strings.Builder
	strings.builder_init(&out)
	defer strings.builder_destroy(&out)
	list: strings.Builder
	strings.builder_init(&list)
	defer strings.builder_destroy(&list)
	keys := make([dynamic]engine.Key)
	defer delete(keys)
	rows := 0
	txt := string(data)
	started := time.tick_now()
	for line in strings.split_lines_iterator(&txt) {
		if len(line) == 0 || line[0] == '#' do continue
		t1 := strings.index_byte(line, '\t')
		t2 := -1
		if t1 > 0 do t2 = strings.index_byte(line[t1 + 1:], '\t')
		if t2 < 0 {
			fmt.eprintf("rows_eval: bad line: %s\n", line)
			return false
		}
		mode := line[t1 + 1:][:t2]
		text := line[t1 + 1:][t2 + 1:]
		left := ""
		if at := strings.index(text, "␞"); at >= 0 {
			left = text[:at]
			text = text[at + len("␞"):]
		}
		layout_mode := strings.has_prefix(mode, "us-") || strings.has_prefix(mode, "jis-")
		classic := layout_mode && strings.contains(mode, "-classic-")
		single_pause := strings.has_suffix(mode, "-single-pause") && layout_mode
		paced := strings.has_suffix(mode, "-pause") && layout_mode && !single_pause
		late := strings.has_suffix(mode, "-late") && layout_mode
		ok := true
		switch mode {
		case "romaji":
			ok = mixed_input_to_romaji_keys(text, &keys)
		case "kana":
			ok = mixed_input_to_kana_keys(text, &keys)
		case "keys":
			clear(&keys)
			for r in text {
				if k, is_special := special_key(r); is_special {
					append(&keys, k)
				} else if r > 0x20 && r < 0x7F {
					append(&keys, engine.Key{kind = .Char, r = r, latin = u8(r)})
				} else {
					ok = false
				}
			}
		case:
			ok = layout_mode && bracket_input_to_keys(text, strings.has_prefix(mode, "jis-"), &keys)
		}
		if !ok {
			fmt.eprintf("rows_eval: cannot type: %s\n", line)
			return false
		}

		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, left, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) do return false
		defer imk.fake_client_destroy(&fc)
		imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
		c := imk.fake_client_table(&fc)
		_ = imk.session_set_client_override(st, id, &c)
		if layout_mode do st.live_default = !classic
		imk.controller_deactivate(ctrl)
		imk.controller_activate(ctrl)
		imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA if mode == "kana" || layout_mode else imk.INPUT_MODE_JAPANESE)
		entry.sess.comp.live = !classic

		fmt.sbprintf(&out, "%s\t", line)
		for k, i in keys {
			_ = imk.session_handle_key(st, id, &c, k)
			if i > 0 do strings.write_string(&out, "␟")
			strings.write_string(&out, imk.fake_client_text(&fc))
			before_closer := single_pause && i + 3 == len(keys) && keys[i + 1].kind == .Char && keys[i + 2].kind == .Space
			if ((paced || late) && i + 1 < len(keys)) || before_closer {
				if !settle_row(st, entry, 5 * time.Second) do return false
				imk.session_fire_pause_now(st, id)
				if (paced || before_closer) && !settle_row(st, entry, 5 * time.Second) do return false
				strings.write_string(&out, "␟")
				strings.write_string(&out, imk.fake_client_text(&fc))
			}
		}
		strings.write_byte(&out, '\t')
		pause_ns: i64
		if with_model || layout_mode {
			if layout_mode {
				if !settle_row(st, entry, 5 * time.Second) do return false
			} else if entry.sess.comp.mode == .Edit {
				pump_until_settled(st, entry, 10 * time.Second)
			}
			t0 := time.tick_now()
			imk.session_fire_pause_now(st, id)
			if !settle_row(st, entry, 10 * time.Second) do return false
			pause_ns = time.duration_nanoseconds(time.tick_since(t0))
			strings.write_string(&out, imk.fake_client_text(&fc))
		}
		strings.write_byte(&out, '\t')
		strings.builder_reset(&list)
		if entry.sess.comp.mode == .Choose {
			cands, _ := engine.session_seg_candidates(&entry.sess)
			count := len(cands) if layout_mode else min(len(cands), engine.CAND_PAGE_SIZE)
			for cand, i in cands[:count] {
				if i > 0 do strings.write_string(&list, "␟")
				strings.write_string(&list, cand.surface)
			}
		}
		for _ in 0 ..< 8 {
			if entry.sess.comp.mode == .Empty do break
			_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
		}
		strings.write_string(&out, imk.fake_client_text(&fc))
		strings.write_byte(&out, '\t')
		strings.write_string(&out, strings.to_string(list))
		if layout_mode do fmt.sbprintf(&out, "\t%d", pause_ns)
		strings.write_byte(&out, '\n')
		rows += 1
	}
	if werr := os.write_entire_file(out_path, out.buf[:]); werr != nil {
		fmt.eprintf("rows_eval: cannot write %s\n", out_path)
		return false
	}
	fmt.printf("rows_eval: %d rows, %.1f s\n", rows, time.duration_seconds(time.tick_since(started)))
	return rows > 0
}

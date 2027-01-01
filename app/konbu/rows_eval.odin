#+build darwin
package konbu_app

// Types every row of a file through the real key path and writes what the client showed after each
// key and what was committed. tests/test_rows.py compares the result with the recorded one, so that
// a change in any single row is seen, also when the totals of the evaluations stay the same.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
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

// Input: id<TAB>mode<TAB>text. Modes: `romaji` and `kana` take hiragana and ASCII and press the keys a
// person would press; `keys` takes the US keys themselves, in romaji input, and the special keys above.
// Text before U+241E stands in the client to the left of the cursor before the first key.
// Output: id<TAB>mode<TAB>text<TAB>shown after each key, joined by U+241F<TAB>after the pause<TAB>committed
// <TAB>the first page of the candidate list which was open before the commit, joined by U+241F.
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
			ok = false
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
		imk.controller_deactivate(ctrl)
		imk.controller_activate(ctrl)
		imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA if mode == "kana" else imk.INPUT_MODE_JAPANESE)
		entry.sess.comp.live = true

		fmt.sbprintf(&out, "%s\t", line)
		for k, i in keys {
			_ = imk.session_handle_key(st, id, &c, k)
			if i > 0 do strings.write_string(&out, "␟")
			strings.write_string(&out, imk.fake_client_text(&fc))
		}
		strings.write_byte(&out, '\t')
		if with_model {
			if entry.sess.comp.mode == .Edit do pump_until_settled(st, entry, 10 * time.Second)
			imk.session_fire_pause_now(st, id)
			dl := time.tick_add(time.tick_now(), 10 * time.Second)
			for time.tick_diff(time.tick_now(), dl) > 0 {
				if entry.active_ticket == 0 && !entry.english_pending_valid && !entry.sess.comp.held do break
				imk.pump_main_runloop(0.001)
			}
			strings.write_string(&out, imk.fake_client_text(&fc))
		}
		strings.write_byte(&out, '\t')
		strings.builder_reset(&list)
		if entry.sess.comp.mode == .Choose {
			cands, _ := engine.session_seg_candidates(&entry.sess)
			for cand, i in cands[:min(len(cands), engine.CAND_PAGE_SIZE)] {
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

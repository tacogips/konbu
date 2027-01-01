#+build darwin
package konbu_app

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "konbu:core/fix"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:panel"
import "konbu:worker"

@(private = "file")
Typing_Row :: struct {
	keys:     string,
	expected: string,
}

@(private = "file")
g_st_secure: bool
@(private = "file")
g_st_clock_ns: i64

@(private = "file")
st_secure_hook :: proc() -> bool {
	return g_st_secure
}

@(private = "file")
st_clock_hook :: proc() -> i64 {
	return g_st_clock_ns
}

@(private = "package")
send_key_event :: proc(ctrl: rawptr, k: engine.Key) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ev := imk.make_key_event(k)
	return imk.controller_send_key_event(ctrl, ev)
}

@(private = "package")
trigger_menu_tag :: proc(ctrl: rawptr, tag: imk.Menu_Tag) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	menu_obj := imk.controller_menu(ctrl)
	if menu_obj == nil {
		return false
	}
	idx := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_obj), "indexOfItemWithTag:", NS.Integer(tag))
	if idx < 0 {
		return false
	}
	intrinsics.objc_send(nil, (^NS.Object)(menu_obj), "performActionForItemAtIndex:", idx)
	return true
}

@(private = "file")
send_ascii_keys :: proc(ctrl: rawptr, s: string) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	all_ok := true
	for bi in 0 ..< len(s) {
		ev := imk.make_key_event(engine.Key{kind = .Char, r = rune(s[bi])})
		if !imk.controller_send_key_event(ctrl, ev) {
			all_ok = false
		}
	}
	return all_ok
}

@(private = "package")
load_typing_rows :: proc(path: string) -> ([dynamic]Typing_Row, []u8, bool) {
	rows, rerr := make([dynamic]Typing_Row)
	if rerr != .None {
		return nil, nil, false
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		delete(rows)
		return nil, nil, false
	}
	txt := string(data)
	for line in strings.split_lines_iterator(&txt) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			continue
		}
		tab := strings.index_byte(trimmed, '\t')
		if tab <= 0 {
			continue
		}
		keys := trimmed[:tab]
		rest := trimmed[tab + 1:]
		if tab2 := strings.index_byte(rest, '\t'); tab2 >= 0 {
			rest = rest[:tab2]
		}
		expected := strings.trim_space(rest)
		if len(keys) == 0 || len(expected) == 0 {
			continue
		}
		if _, aerr := append(&rows, Typing_Row{keys = keys, expected = expected}); aerr != .None {
			delete(rows)
			delete(data)
			return nil, nil, false
		}
	}
	return rows, data, true
}

@(private = "file")
check_lifecycle_and_main_queue :: proc() -> bool {
	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return false
	}
	defer imk.fake_client_destroy(&fc)
	c := imk.fake_client_table(&fc)

	ctrl1 := imk.create_controller_for_test()
	if ctrl1 == nil {
		fmt.eprintln("self-test FAIL: create_controller_for_test returned nil")
		return false
	}
	id1 := imk.controller_session_id(ctrl1)
	if id1 == 0 {
		imk.release_controller(ctrl1)
		fmt.eprintln("self-test FAIL: controller got zero session id")
		return false
	}
	if !imk.session_set_client_override(imk.runtime_table(), id1, &c) {
		imk.release_controller(ctrl1)
		return false
	}

	// Repeated activateServer: must keep the same session id.
	imk.controller_activate(ctrl1)
	imk.controller_activate(ctrl1)
	imk.controller_activate(ctrl1)
	if imk.controller_session_id(ctrl1) != id1 || len(imk.runtime_table().entries) != 1 {
		imk.release_controller(ctrl1)
		fmt.eprintln("self-test FAIL: repeated activateServer: changed session id")
		return false
	}

	Probe :: struct {
		id:    imk.Session_ID,
		ran:   bool,
		found: bool,
	}
	probe_cb :: proc "c" (raw: rawptr) {
		context = runtime.default_context()
		p := (^Probe)(raw)
		_, ok := imk.lookup_session_client(p.id)
		p.found = ok
		p.ran = true
	}

	p_active := Probe{id = id1}
	imk.dispatch_main_async(&p_active, probe_cb)
	imk.pump_main_runloop(0.02)
	if !p_active.ran || !p_active.found {
		imk.release_controller(ctrl1)
		fmt.eprintln("self-test FAIL: main-queue callback did not find active session client")
		return false
	}

	// Closing controller removes session before queued callback executes.
	p_closed := Probe{id = id1}
	imk.dispatch_main_async(&p_closed, probe_cb)
	imk.controller_will_close(ctrl1)
	imk.pump_main_runloop(0.02)
	imk.release_controller(ctrl1)
	if !p_closed.ran || p_closed.found || len(imk.runtime_table().entries) != 0 {
		fmt.eprintln("self-test FAIL: main-queue callback still found client after inputControllerWillClose")
		return false
	}

	// Direct dealloc (without inputControllerWillClose) also removes session.
	ctrl2 := imk.create_controller_for_test()
	if ctrl2 == nil {
		return false
	}
	id2 := imk.controller_session_id(ctrl2)
	if id2 == 0 || id2 == id1 {
		imk.release_controller(ctrl2)
		fmt.eprintln("self-test FAIL: second controller did not get distinct session id")
		return false
	}
	_ = imk.session_set_client_override(imk.runtime_table(), id2, &c)
	imk.controller_activate(ctrl2)

	p_dealloc := Probe{id = id2}
	imk.dispatch_main_async(&p_dealloc, probe_cb)
	imk.release_controller(ctrl2)
	imk.pump_main_runloop(0.02)
	if !p_dealloc.ran || p_dealloc.found || len(imk.runtime_table().entries) != 0 {
		fmt.eprintln("self-test FAIL: main-queue callback still found client after dealloc")
		return false
	}
	return true
}

@(private = "file")
check_typing_tsv :: proc(typing_path: string) -> (matched: int, total: int, ok: bool) {
	rows, raw_data, loaded := load_typing_rows(typing_path)
	if !loaded || len(rows) == 0 {
		fmt.eprintf("self-test FAIL: could not load typing rows from %s\n", typing_path)
		return 0, 0, false
	}
	defer delete(rows)
	defer delete(raw_data)

	total = len(rows)
	all_ok := true
	for row, idx in rows {
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return matched, total, false
		}
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			imk.fake_client_destroy(&fc)
			return matched, total, false
		}
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, row.keys)
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})

		got := imk.fake_client_text(&fc)
		if got == row.expected && !fc.has_marked {
			matched += 1
		} else {
			fmt.eprintf("self-test FAIL: eval/typing.tsv row %d mismatch (marked=%v)\n", idx + 1, fc.has_marked)
			all_ok = false
		}

		imk.controller_will_close(ctrl)
		imk.release_controller(ctrl)
		imk.fake_client_destroy(&fc)
	}
	return matched, total, all_ok
}

@(private = "file")
check_fake_client_scenarios :: proc() -> (passed: int, total: int, ok: bool) {
	// 1. No document access: live typing works, undo refused cleanly, no text lost/duplicated.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", no_document_access = true}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "kyouhaiitenkidesu.")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		_ = send_key_event(ctrl, engine.Key{kind = .Undo})
		if imk.fake_client_text(&fc) != "今日はいい天気です。" || fc.has_marked {
			fmt.eprintln("self-test FAIL: scenario 1 (no document access)")
			return passed, total, false
		}
		passed += 1
	}

	// 2. Ignored replacement range (old + IMK range modes): undo removes stray marked text, no text lost/duplicated.
	for imk_mode in ([2]bool{false, true}) {
		total += 1
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", ignore_replacement_range = true, imk_range_mode = imk_mode}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "ashitahaamedesu.")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		_ = send_key_event(ctrl, engine.Key{kind = .Undo})
		if imk.fake_client_text(&fc) != "明日は雨です。" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 2 (ignored replacement range, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		passed += 1
	}

	// 3. Undo scenarios in BOTH old mode and IMK range mode (U4):
	//    undo+Return, undo twice, undo+type+commit, undo+Escape twice, undo of choice in list,
	//    undo in Kana mode with voiced kana, middle & start of text, equal texts, non-BMP,
	//    candidate anchor after undo, and external change blocking undo.
	for imk_mode in ([2]bool{false, true}) {
		total += 1
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "abcde", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", imk_range_mode = imk_mode}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		fc.first_rect = imk.Rect{x = 200, y = 400, w = 2, h = 18}
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		// 3a. Undo then Return, and Undo twice.
		_ = send_ascii_keys(ctrl, "kyouhaii")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "abcde今日はいい" {
			fmt.eprintf("self-test FAIL: scenario 3a (commit before undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		if !send_key_event(ctrl, engine.Key{kind = .Undo}) || !fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3b (undo did not restore marked text, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "abcde今日はいい" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c (re-commit after undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		// Second undo after re-commit.
		if !send_key_event(ctrl, engine.Key{kind = .Undo}) || !fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c2 (second undo failed, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		// Undo then typing on and commit.
		_ = send_ascii_keys(ctrl, "desu")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "abcde今日はいいです" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c3 (undo+type+commit, imk_mode=%v got=%q)\n", imk_mode, imk.fake_client_text(&fc))
			return passed, total, false
		}
		// Undo then Escape twice.
		if !send_key_event(ctrl, engine.Key{kind = .Undo}) || !fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c4 (undo before escape twice, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Escape})
		_ = send_key_event(ctrl, engine.Key{kind = .Escape})
		if imk.fake_client_text(&fc) != "abcde" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c5 (undo+escape twice, imk_mode=%v got=%q)\n", imk_mode, imk.fake_client_text(&fc))
			return passed, total, false
		}

		// Equal text undo ("きかい" -> "きかい"), plus external change blocking undo.
		_ = send_ascii_keys(ctrl, "kikai")
		_ = send_key_event(ctrl, engine.Key{kind = .Escape}) // raw kana
		if imk.fake_client_text(&fc) != "abcdeきかい" {
			fmt.eprintf("self-test FAIL: scenario 3c7 (raw kana, imk_mode=%v got=%q)\n", imk_mode, imk.fake_client_text(&fc))
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "abcdeきかい" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c8 (equal text commit, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		// Equal text undo ("きかい" -> "きかい" restored to reading "きかい", then Escape -> Enter).
		if !send_key_event(ctrl, engine.Key{kind = .Undo}) || !fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c9 (equal text undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Escape}) // raw kana "きかい"
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "abcdeきかい" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3c10 (equal text re-commit, imk_mode=%v got=%q)\n", imk_mode, imk.fake_client_text(&fc))
			return passed, total, false
		}
		// External change blocks undo.
		_ = imk.fake_client_replace_external_bytes(&fc, 5, u32(len("きかい")), "明日")
		_ = send_key_event(ctrl, engine.Key{kind = .Undo})
		if imk.fake_client_text(&fc) != "abcde明日" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3d (text changed before undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		// Undo in middle of non-BMP text ("😀前" + commit + "後🎉").
		fc_bmp: imk.Fake_Client
		if !imk.fake_client_init(&fc_bmp, "😀前後🎉", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", imk_range_mode = imk_mode}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc_bmp)
		imk.fake_client_set_cursor_u16(&fc_bmp, 3)
		c_bmp := imk.fake_client_table(&fc_bmp)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c_bmp)
		_ = send_ascii_keys(ctrl, "kikai")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if !send_key_event(ctrl, engine.Key{kind = .Undo}) || !fc_bmp.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3d-bmp (non-BMP middle undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Escape})
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc_bmp) != "😀前きかい後🎉" || fc_bmp.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3d-bmp2 (non-BMP middle result, imk_mode=%v got=%q)\n", imk_mode, imk.fake_client_text(&fc_bmp))
			return passed, total, false
		}
		passed += 1
	}

	// 3b. Text changed mid-call (between pre-read and set_marked_text during undo) in both modes: no text lost or duplicated.
	for imk_mode in ([2]bool{false, true}) {
		total += 1
		mid_mutate :: proc(fc: ^imk.Fake_Client) {
			_ = imk.fake_client_replace_external_bytes(fc, 0, 0, "挿入")
		}
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", imk_range_mode = imk_mode}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "kyouhaii")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		// Arm mutation right before the next set_marked_text call (inside undo_commit).
		fc.config.mutate_before_call = mid_mutate
		fc.config.mutate_on_op = .Set_Marked_Text
		fc.config.mutate_at_call = fc.set_marked_calls + 1
		fc.config.ignore_replacement_range = true

		_ = send_key_event(ctrl, engine.Key{kind = .Undo})
		if imk.fake_client_text(&fc) != "挿入今日はいい" || fc.has_marked {
			fmt.eprintf("self-test FAIL: scenario 3e (text changed mid-call during undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		passed += 1
	}

	// 4. Shorter returned range, range past end (clamped + exception), unwritten actualRange,
	//    and surrogate pairs at both context limits.
	{
		// Place emoji across BOTH default (80-UTF-16-unit) context limits:
		//   left_side:  "a" [0,1) + "😀" [1,3) + 79*'a' [3,82) -> cursor at 82, cursor-80 = 2 splits "😀".
		//   right_side: 79*'c' [82,161) + "😀" [161,163) + "z" [163,164) -> cursor+80 = 162 splits "😀".
		rep_a := strings.repeat("a", model.DEFAULT_CONTEXT_RANGE - 1)
		defer delete(rep_a)
		rep_c := strings.repeat("c", model.DEFAULT_CONTEXT_RANGE - 1)
		defer delete(rep_c)
		left_side := strings.concatenate({"a😀", rep_a})
		defer delete(left_side)
		right_side := strings.concatenate({rep_c, "😀z"})
		defer delete(right_side)
		doc_init := strings.concatenate({left_side, right_side})
		defer delete(doc_init)
		want_expand_left := strings.concatenate({"😀", rep_a})
		defer delete(want_expand_left)
		want_expand_right := strings.concatenate({rep_c, "😀"})
		defer delete(want_expand_right)

		cfgs := [?]imk.Fake_Client_Config{
			{bundle_id = "com.apple.TextEdit", shorter_range_limit = 6, shorter_keep_tail = true},
			{bundle_id = "com.apple.TextEdit", throw_past_end = false},
			{bundle_id = "com.apple.TextEdit", throw_past_end = true},
			{bundle_id = "com.apple.TextEdit", unwritten_actual_range = true},
			{bundle_id = "com.apple.TextEdit", surrogate_mode = .Expand},
			{bundle_id = "com.apple.TextEdit", surrogate_mode = .Shrink},
			{bundle_id = "com.apple.TextEdit", surrogate_mode = .Broken_Half},
		}
		for cfg, ci in cfgs {
			total += 1
			fc: imk.Fake_Client
			init_str := "短" if (ci == 1 || ci == 2) else doc_init
			if !imk.fake_client_init(&fc, init_str, cfg) {
				return passed, total, false
			}
			if ci != 1 && ci != 2 {
				imk.fake_client_set_cursor_byte(&fc, u32(len(left_side)))
			}
			c := imk.fake_client_table(&fc)
			ctrl := imk.create_controller_for_test()
			id := imk.controller_session_id(ctrl)
			_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
			imk.controller_activate(ctrl)

			_ = send_ascii_keys(ctrl, "kyouhaii")
			ctx_ok := true
			if entry, efound := imk.session_table_lookup(imk.runtime_table(), id); efound {
				if !utf8.valid_string(entry.ctx_left) || !utf8.valid_string(entry.ctx_right) {
					ctx_ok = false
				} else if ci == 4 && (entry.ctx_left != want_expand_left || entry.ctx_right != want_expand_right) {
					ctx_ok = false
				} else if (ci == 5 || ci == 6) && (entry.ctx_left != rep_a || entry.ctx_right != rep_c) {
					ctx_ok = false
				}
			} else {
				ctx_ok = false
			}
			_ = send_key_event(ctrl, engine.Key{kind = .Enter})

			expected: string
			exp_owned := false
			if ci == 1 || ci == 2 {
				expected = "短今日はいい"
			} else {
				expected = strings.concatenate({left_side, "今日はいい", right_side})
				exp_owned = true
			}
			matched := ctx_ok && imk.fake_client_text(&fc) == expected && !fc.has_marked
			if exp_owned {
				delete(expected)
			}
			imk.release_controller(ctrl)
			imk.fake_client_destroy(&fc)
			if !matched {
				fmt.eprintf("self-test FAIL: scenario 4.%d\n", ci)
				return passed, total, false
			}
			passed += 1
		}
	}

	// 5. Secure input: no context read, keys pass through.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "secret", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
		imk.controller_activate(ctrl)

		g_st_secure = true
		handled := send_ascii_keys(ctrl, "kyou")
		g_st_secure = false

		entry, _ := imk.session_table_lookup(imk.runtime_table(), id)
		if handled || entry.context_read_calls != 0 || fc.selected_range_calls != 0 || fc.string_from_calls != 0 || imk.fake_client_text(&fc) != "secret" {
			fmt.eprintln("self-test FAIL: scenario 5 (secure input)")
			return passed, total, false
		}
		passed += 1
	}

	// 6. Focus loss while composing inserts displayed text (never dropped).
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "kyouhaiitenkidesu")
		imk.controller_deactivate(ctrl)
		if imk.fake_client_text(&fc) != "今日はいい天気です" || fc.has_marked {
			fmt.eprintln("self-test FAIL: scenario 6 (focus loss while composing)")
			return passed, total, false
		}
		passed += 1
	}

	// 7. Two concurrent sessions with independent controllers and Fake_Clients.
	total += 1
	{
		fc_a, fc_b: imk.Fake_Client
		if !imk.fake_client_init(&fc_a, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc_a)
		if !imk.fake_client_init(&fc_b, "", imk.Fake_Client_Config{bundle_id = "com.apple.Notes"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc_b)
		c_a := imk.fake_client_table(&fc_a)
		c_b := imk.fake_client_table(&fc_b)

		ctrl_a := imk.create_controller_for_test()
		defer imk.release_controller(ctrl_a)
		ctrl_b := imk.create_controller_for_test()
		defer imk.release_controller(ctrl_b)
		id_a := imk.controller_session_id(ctrl_a)
		id_b := imk.controller_session_id(ctrl_b)
		_ = imk.session_set_client_override(imk.runtime_table(), id_a, &c_a)
		_ = imk.session_set_client_override(imk.runtime_table(), id_b, &c_b)

		imk.controller_activate(ctrl_a)
		_ = send_ascii_keys(ctrl_a, "kyouhaii")
		imk.controller_deactivate(ctrl_a)

		imk.controller_activate(ctrl_b)
		_ = send_ascii_keys(ctrl_b, "ashitahaamedesu.")
		_ = send_key_event(ctrl_b, engine.Key{kind = .Enter})

		if id_a == id_b || imk.fake_client_text(&fc_a) != "今日はいい" || imk.fake_client_text(&fc_b) != "明日は雨です。" {
			fmt.eprintln("self-test FAIL: scenario 7 (two sessions)")
			return passed, total, false
		}
		passed += 1
	}

	// 8. Microsoft Word, Excel, PowerPoint: selectedRange is NEVER called (including at composition start).
	for bid in ([3]string{"com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint"}) {
		total += 1
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "ctx", imk.Fake_Client_Config{bundle_id = bid}) {
			return passed, total, false
		}
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "kyouhaii")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		_ = send_key_event(ctrl, engine.Key{kind = .Undo})

		ok_office := fc.selected_range_calls == 0 && imk.fake_client_text(&fc) == "ctx今日はいい" && !fc.has_marked
		imk.release_controller(ctrl)
		imk.fake_client_destroy(&fc)
		if !ok_office {
			fmt.eprintln("self-test FAIL: scenario 8 (Office exclusion)")
			return passed, total, false
		}
		passed += 1
	}

	// 9. Field-switch isolation on real dictionary (LP7): typing "kyou" in field A must not alter
	//    conversion of "hashi" in an empty field B compared with a fresh controller.
	total += 1
	{
		fc_fresh, fc_a, fc_b: imk.Fake_Client
		if !imk.fake_client_init(&fc_fresh, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc_fresh)
		if !imk.fake_client_init(&fc_a, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc_a)
		if !imk.fake_client_init(&fc_b, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc_b)
		c_fresh := imk.fake_client_table(&fc_fresh)
		c_a := imk.fake_client_table(&fc_a)
		c_b := imk.fake_client_table(&fc_b)

		ctrl_fresh := imk.create_controller_for_test()
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl_fresh), &c_fresh)
		imk.controller_activate(ctrl_fresh)
		_ = send_ascii_keys(ctrl_fresh, "hashi")
		_ = send_key_event(ctrl_fresh, engine.Key{kind = .Enter})
		imk.release_controller(ctrl_fresh)

		ctrl := imk.create_controller_for_test()
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), id, &c_a)
		imk.controller_activate(ctrl)
		_ = send_ascii_keys(ctrl, "kyou")
		imk.controller_deactivate(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), id, &c_b)
		imk.controller_activate(ctrl)
		_ = send_ascii_keys(ctrl, "hashi")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		imk.release_controller(ctrl)

		if imk.fake_client_text(&fc_b) != imk.fake_client_text(&fc_fresh) || imk.fake_client_text(&fc_b) == "" {
			fmt.eprintf("self-test FAIL: scenario 9 (LP7 field switch: got %q, fresh %q)\n", imk.fake_client_text(&fc_b), imk.fake_client_text(&fc_fresh))
			return passed, total, false
		}
		passed += 1
	}

	// 10. SDK kTextServiceInputModePropertyTag switch to Roman and back (LP3).
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "a")
		imk.controller_set_mode(ctrl, imk.INPUT_MODE_ROMAN)
		roman_pass := !send_key_event(ctrl, engine.Key{kind = .Char, r = 'i'})
		imk.controller_set_mode(ctrl, imk.INPUT_MODE_JAPANESE)
		_ = send_ascii_keys(ctrl, "i")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})

		if imk.sdk_input_mode_property_tag() != imk.TEXT_SERVICE_INPUT_MODE_TAG ||
			!roman_pass ||
			fc.has_marked ||
			imk.fake_client_text(&fc) != "あい" {
			fmt.eprintln("self-test FAIL: scenario 10 (LP3 SDK input mode tag)")
			return passed, total, false
		}
		passed += 1
	}

	// 11. Commit safety: transient pre-mutation and post-mutation insertion failures never lose or double text.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), imk.controller_session_id(ctrl), &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "a")
		fc.config.throw_on_insert_count = 1
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		_ = send_ascii_keys(ctrl, "i")
		fc.config.throw_after_insert_count = 1
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "あい" || fc.has_marked {
			fmt.eprintln("self-test FAIL: scenario 11 (commit safety pre/post insert failure)")
			return passed, total, false
		}
		passed += 1
	}

	// 12. Client state guards (L2): refused first mark leaves selection intact, undo requires commit range
	//     and ends on pending romaji, and an inactive session passes keys through untouched.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "既存", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", throw_on_set_marked = true}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		imk.fake_client_set_selection_u16(&fc, 0, 2)
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(imk.runtime_table(), id, &c)

		// Inactive session passes keys through with zero client calls.
		inactive_pass := !send_key_event(ctrl, engine.Key{kind = .Char, r = 'a'}) && fc.set_marked_calls == 0

		// Active session: refused first mark followed by Backspace leaves selection "既存" untouched.
		imk.controller_activate(ctrl)
		_ = send_key_event(ctrl, engine.Key{kind = .Char, r = 'a'})
		fc.config.throw_on_set_marked = false
		_ = send_key_event(ctrl, engine.Key{kind = .Backspace})
		sel_intact := imk.fake_client_text(&fc) == "既存" && fc.sel_start_u16 == 0 && fc.sel_len_u16 == 2 && !fc.has_marked

		// Commit "あ" at end, move cursor to earlier "あ" (none here; place "あい" + commit "あ" -> move to 1):
		imk.fake_client_set_cursor_u16(&fc, 2)
		_ = send_ascii_keys(ctrl, "a")
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		_ = send_ascii_keys(ctrl, "k")
		_ = send_key_event(ctrl, engine.Key{kind = .Backspace})
		undo_after_pending := send_key_event(ctrl, engine.Key{kind = .Undo})

		if !inactive_pass || !sel_intact || undo_after_pending || fc.has_marked || imk.fake_client_text(&fc) != "既存あ" {
			fmt.eprintln("self-test FAIL: scenario 12 (L2 client state guards)")
			return passed, total, false
		}
		passed += 1
	}

	return passed, total, true
}

// Verify missing/corrupt dictionary fallback (design 14): kana input works, commits as kana, menu names problem.
@(private = "file")
check_dict_error_fallback :: proc() -> bool {
	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		return false
	}
	defer free(eng)

	init_eng, eerr := engine.init(dictfile.View{})
	if eerr != .None {
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = true, use_system_secure_input = false, panel_unattended = true) {
		return false
	}
	defer imk.runtime_destroy()

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return false
	}
	defer imk.fake_client_destroy(&fc)
	c := imk.fake_client_table(&fc)

	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		return false
	}
	defer imk.release_controller(ctrl)
	id := imk.controller_session_id(ctrl)
	_ = imk.session_set_client_override(imk.runtime_table(), id, &c)
	imk.controller_activate(ctrl)

	menu_obj := imk.controller_menu(ctrl)
	if menu_obj == nil {
		fmt.eprintln("self-test FAIL: dict_error menu is nil")
		return false
	}
	n_items := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_obj), "numberOfItems")
	if n_items < 2 {
		fmt.eprintln("self-test FAIL: dict_error menu missing status item")
		return false
	}
	status_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemAtIndex:", NS.Integer(0))
	if status_item == nil || imk.Menu_Tag(intrinsics.objc_send(NS.Integer, (^NS.Object)(status_item), "tag")) != .Dict_Status {
		fmt.eprintln("self-test FAIL: dict_error menu item 0 is not Dict_Status")
		return false
	}

	_ = send_ascii_keys(ctrl, "kyouhaii")
	_ = send_key_event(ctrl, engine.Key{kind = .Space})
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	if imk.fake_client_text(&fc) != "きょうはいい" || fc.has_marked {
		fmt.eprintln("self-test FAIL: dict_error kana fallback output mismatch")
		return false
	}
	if imk.runtime_table().total_path_ok_failures != 0 {
		fmt.eprintln("self-test FAIL: dict_error path_ok_failures != 0")
		return false
	}
	return true
}

// Dispatch the user's no-punctuation sequences as individual NSEvents. Only
// these fixed fixtures may be printed, never text from a real client.
@(private = "file")
check_live_sequences :: proc() -> bool {
	st := imk.runtime_table()
	p := imk.runtime_panel()
	sequences := []string{"kyouhaiitenkidesu", "kaigishitsuwoyoyakushitekudasai", "atarashiikikainotsukaikatawooboeru", "kikai", "nihongo"}
	expected := []string{"今日はいい天気です", "会議室を予約してください", "新しい機械の使い方を覚える", "機会", "日本語"}
	for keys, i in sequences {
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return false
		}
		defer imk.fake_client_destroy(&fc)
		fc.first_rect = imk.Rect{240, 420, 2, 18}
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			return false
		}
		defer imk.release_controller(ctrl)
		defer imk.controller_will_close(ctrl)
		id := imk.controller_session_id(ctrl)
		if !imk.session_set_client_override(st, id, &c) {
			return false
		}
		imk.controller_activate(ctrl)
		if !send_ascii_keys(ctrl, keys) || !fc.has_marked {
			return false
		}
		// Advance the self-test synthetic clock past the calm typing-pause delay so the
		// unfinished last segment also converts.
		g_st_clock_ns += imk.CALM_PAUSE_MS * 1_000_000
		imk.session_calm_timer_poll(st)
		fmt.printf("fixture %s live=%s ", keys, imk.fake_client_text(&fc))
		if imk.fake_client_text(&fc) != expected[i] {
			fmt.eprintf("self-test FAIL: expected live %s\n", expected[i])
			return false
		}
		if keys == "nihongo" {
			_ = send_key_event(ctrl, engine.Key{kind = .Escape})
			fmt.printf("escape=%s\n", imk.fake_client_text(&fc))
			if !fc.has_marked || imk.fake_client_text(&fc) != "にほんご" {
				return false
			}
			_ = send_key_event(ctrl, engine.Key{kind = .Escape})
			if fc.has_marked || imk.fake_client_text(&fc) != "" {
				return false
			}
			continue
		}
		if keys == "kikai" {
			_ = send_key_event(ctrl, engine.Key{kind = .Space})
			entry, found := imk.session_table_lookup(st, id)
			if !found || !panel.is_open(p) || panel.row_count(p) < 3 {
				return false
			}
			cands, _ := engine.session_seg_candidates(&entry.sess)
			for cand in cands {
				fmt.printf("[%s]", cand.surface)
			}
			_ = send_key_event(ctrl, engine.Key{kind = .Space})
			fmt.printf(" next=%s ", imk.fake_client_text(&fc))
			if panel.focused(p) != 1 || imk.fake_client_text(&fc) != "kikai" {
				return false
			}
			_ = send_key_event(ctrl, engine.Key{kind = .Space})
			fmt.printf(" next2=%s ", imk.fake_client_text(&fc))
			if panel.focused(p) != 2 || imk.fake_client_text(&fc) != "機械" {
				return false
			}
		}
		live, err := strings.clone(imk.fake_client_text(&fc))
		if err != .None || len(live) == 0 {
			return false
		}
		defer delete(live)
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		fmt.printf("commit=%s\n", imk.fake_client_text(&fc))
		if fc.has_marked || imk.fake_client_text(&fc) != live || panel.is_open(p) {
			return false
		}
	}
	return true
}

// Verify candidate panel, menu, and drawing-failure fallback through real KonbuInputController (S06).
@(private = "file")
check_panel_and_menu :: proc() -> (passed: int, total: int, ok: bool) {
	st := imk.runtime_table()
	p := imk.runtime_panel()

	// Helper to find a menu item by tag and trigger it via NSMenu.performActionForItemAtIndex:.
	// 1. Live mode never opens/draws the panel; classic mode Space opens panel; arrows, Shift+arrows,
	//    Return, and Escape work through real NSEvent dispatch.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		fc.window_level = 24
		fc.first_rect = imk.Rect{x = 240, y = 420, w = 2, h = 18}
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			return passed, total, false
		}
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(st, id, &c)
		imk.controller_activate(ctrl)

		// Live typing never opens or draws the panel.
		_ = send_ascii_keys(ctrl, "kyouhaii")
		if panel.is_open(p) || st.panel_initialized {
			fmt.eprintln("self-test FAIL: panel scenario 1a (live typing initialized/opened panel)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if imk.fake_client_text(&fc) != "今日はいい" || fc.has_marked {
			fmt.eprintln("self-test FAIL: panel scenario 1b (live commit)")
			return passed, total, false
		}

		// Toggle to classic mode via the gekko:native_menu menu item.
		if !trigger_menu_tag(ctrl, .Toggle_Live) {
			fmt.eprintln("self-test FAIL: panel scenario 1c (menu toggle live)")
			return passed, total, false
		}
		entry, _ := imk.session_table_lookup(st, id)
		if entry.sess.comp.live {
			fmt.eprintln("self-test FAIL: panel scenario 1d (live did not toggle off)")
			return passed, total, false
		}

		// Classic: 1st Space converts in place (no panel), 2nd Space opens panel at windowLevel + 1.
		_ = send_ascii_keys(ctrl, "kyouhaiitenki")
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		if panel.is_open(p) {
			fmt.eprintln("self-test FAIL: panel scenario 1e (panel opened on 1st classic Space)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		if !panel.is_open(p) || panel.is_overlay_visible(p) || panel.last_level(p) != 25 {
			fmt.eprintln("self-test FAIL: panel scenario 1f (panel did not open hidden at level+1)")
			return passed, total, false
		}

		// Down / Up arrows move cursor and preview; Right / Left move between segments.
		_ = send_key_event(ctrl, engine.Key{kind = .Down})
		if panel.focused(p) != 1 {
			fmt.eprintln("self-test FAIL: panel scenario 1g (Down arrow)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Up})
		if panel.focused(p) != 0 {
			fmt.eprintln("self-test FAIL: panel scenario 1h (Up arrow)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Right})
		if entry.sess.focused_seg != 1 || panel.focused(p) != 0 {
			fmt.eprintln("self-test FAIL: panel scenario 1i (Right arrow)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Left})
		if entry.sess.focused_seg != 0 || panel.focused(p) != 0 {
			fmt.eprintln("self-test FAIL: panel scenario 1j (Left arrow)")
			return passed, total, false
		}

		// Shift+Left shrinks segment 0, Shift+Right grows it back.
		orig_end := entry.sess.display_segs[0].end
		_ = send_key_event(ctrl, engine.Key{kind = .Left, mods = {.Shift}})
		if !panel.is_open(p) || entry.sess.display_segs[0].end >= orig_end {
			fmt.eprintln("self-test FAIL: panel scenario 1k (Shift+Left resize)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Right, mods = {.Shift}})
		if !panel.is_open(p) || entry.sess.display_segs[0].end != orig_end {
			fmt.eprintln("self-test FAIL: panel scenario 1l (Shift+Right resize)")
			return passed, total, false
		}

		// Down then Escape closes panel and restores candidate 0.
		cands0, _ := engine.session_seg_candidates(&entry.sess)
		cand0_surf, err_c0 := strings.clone(cands0[0].surface)
		if err_c0 != .None {
			return passed, total, false
		}
		defer delete(cand0_surf)
		cand1_surf, err_c1 := strings.clone(cands0[1].surface)
		if err_c1 != .None {
			return passed, total, false
		}
		defer delete(cand1_surf)
		cand1_whole := cands0[1].whole_comp

		_ = send_key_event(ctrl, engine.Key{kind = .Down})
		_ = send_key_event(ctrl, engine.Key{kind = .Escape})
		if panel.is_open(p) || entry.sess.display_segs[0].surface != cand0_surf {
			fmt.eprintln("self-test FAIL: panel scenario 1m (Escape restore)")
			return passed, total, false
		}

		// Space -> Down -> single Return takes candidate 1, closes panel, and commits exact text.
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		_ = send_key_event(ctrl, engine.Key{kind = .Down})
		expected_commit, err_ec := strings.clone(imk.fake_client_text(&fc))
		if err_ec != .None {
			return passed, total, false
		}
		defer delete(expected_commit)
		preview_ok := (entry.sess.whole_comp_preview && strings.has_suffix(expected_commit, cand1_surf)) if cand1_whole else (entry.sess.display_segs[0].surface == cand1_surf)
		if !preview_ok {
			fmt.eprintf("self-test FAIL: panel scenario 1n (Down preview, whole=%v preview=%v seg0=%q cand1=%q text=%q)\n",
				cand1_whole, entry.sess.whole_comp_preview, entry.sess.display_segs[0].surface, cand1_surf, expected_commit)
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		got_commit := imk.fake_client_text(&fc)
		commit_ok := (got_commit == expected_commit) ||
			(st.space_after_english && cand1_whole && engine.trailing_typed_english_gets_space(cand1_surf) &&
			 len(got_commit) == len(expected_commit) + 1 &&
			 strings.has_prefix(got_commit, expected_commit) &&
			 got_commit[len(expected_commit)] == ' ')
		if panel.is_open(p) || fc.has_marked || !commit_ok {
			fmt.eprintln("self-test FAIL: panel scenario 1o (one-Return commit from Choose)")
			return passed, total, false
		}
		passed += 1
	}

	// 2. Page Down, Page Up, digits (page 1 & page 2), and click on a candidate row.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		fc.window_level = 12
		fc.first_rect = imk.Rect{x = 200, y = 380, w = 2, h = 18}
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			return passed, total, false
		}
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(st, id, &c)
		imk.controller_activate(ctrl)
		entry, _ := imk.session_table_lookup(st, id)

		// Live mode: 1st Space opens candidate list for "はし" (many candidates in real Mozc dict).
		_ = send_ascii_keys(ctrl, "hasi")
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		if !panel.is_open(p) || panel.row_count(p) <= panel.MAX_VISIBLE_ROWS || panel.current_page(p).total_pages < 2 {
			fmt.eprintln("self-test FAIL: panel scenario 2a (multi-page list did not open)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Page_Down})
		if panel.focused(p) != 9 || panel.current_page(p).page != 2 {
			fmt.eprintln("self-test FAIL: panel scenario 2b (Page Down)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Page_Up})
		if panel.focused(p) != 0 || panel.current_page(p).page != 1 {
			fmt.eprintln("self-test FAIL: panel scenario 2c (Page Up)")
			return passed, total, false
		}

		// Page Down + digit '3' selects the exact row shown at digit 3.
		_ = send_key_event(ctrl, engine.Key{kind = .Page_Down})
		d3_idx, d3_ok := panel.digit_row(p, 3)
		cands_pg, _ := engine.session_seg_candidates(&entry.sess)
		if !d3_ok || d3_idx < 0 || d3_idx >= len(cands_pg) {
			fmt.eprintln("self-test FAIL: panel scenario 2d (digit_row on page 2)")
			return passed, total, false
		}
		want_d3, err_d3 := strings.clone(cands_pg[d3_idx].surface)
		if err_d3 != .None {
			return passed, total, false
		}
		defer delete(want_d3)
		_ = send_key_event(ctrl, engine.Key{kind = .Char, r = '3'})
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if panel.is_open(p) || fc.has_marked || imk.fake_client_text(&fc) != want_d3 {
			fmt.eprintln("self-test FAIL: panel scenario 2e (paged digit commit)")
			return passed, total, false
		}

		// Click row slot 2 on page 1 via controller_click_panel.
		_ = send_ascii_keys(ctrl, "hasi")
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		lay := panel.current_layout(p)
		cands_cl, _ := engine.session_seg_candidates(&entry.sess)
		if lay.visible_count < 3 {
			fmt.eprintln("self-test FAIL: panel scenario 2f (layout visible rows)")
			return passed, total, false
		}
		click_idx := lay.row_indices[2]
		want_cl, err_cl := strings.clone(cands_cl[click_idx].surface)
		if err_cl != .None {
			return passed, total, false
		}
		defer delete(want_cl)
		cx := f64(lay.row_rects[2].left) + f64(lay.row_rects[2].width) * 0.5
		cy := f64(lay.row_rects[2].top) + f64(lay.row_rects[2].height) * 0.5
		if !imk.controller_click_panel(ctrl, cx, cy) || panel.is_open(p) {
			fmt.eprintln("self-test FAIL: panel scenario 2g (click row)")
			return passed, total, false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		want_both := strings.concatenate({want_d3, want_cl})
		defer delete(want_both)
		if fc.has_marked || imk.fake_client_text(&fc) != want_both {
			fmt.eprintln("self-test FAIL: panel scenario 2h (click commit)")
			return passed, total, false
		}
		passed += 1
	}

	// 3. Menu shows mode, model state, and commands; chosen items reach controller;
	//    drawing failure keeps keyboard selection usable.
	total += 1
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			return passed, total, false
		}
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(st, id, &c)
		imk.controller_activate(ctrl)
		entry, _ := imk.session_table_lookup(st, id)

		{
			pool := NS.AutoreleasePool.alloc()->init()
			defer pool->drain()
			menu_obj := imk.controller_menu(ctrl)
			if menu_obj == nil {
				fmt.eprintln("self-test FAIL: panel scenario 3a (menu nil)")
				return passed, total, false
			}
			jp_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(imk.Menu_Tag.Mode_Japanese))
			rm_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(imk.Menu_Tag.Mode_Roman))
			ms_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(imk.Menu_Tag.Model_Status))
			lv_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(imk.Menu_Tag.Toggle_Live))
			cm_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(imk.Menu_Tag.Commit_Composition))
			if jp_item == nil || rm_item == nil || ms_item == nil || lv_item == nil || cm_item == nil {
				fmt.eprintln("self-test FAIL: panel scenario 3b (menu missing required items)")
				return passed, total, false
			}
			if intrinsics.objc_send(bool, (^NS.Object)(ms_item), "isEnabled") {
				fmt.eprintln("self-test FAIL: panel scenario 3c (model status should be disabled)")
				return passed, total, false
			}
		}

		// Roman mode command reaches controller, then Japanese mode restores it.
		if !trigger_menu_tag(ctrl, .Mode_Roman) || entry.input_mode != .Roman {
			fmt.eprintln("self-test FAIL: panel scenario 3d (menu Mode_Roman)")
			return passed, total, false
		}
		if send_ascii_keys(ctrl, "a") {
			fmt.eprintln("self-test FAIL: panel scenario 3e (Roman mode did not pass key through)")
			return passed, total, false
		}
		if !trigger_menu_tag(ctrl, .Mode_Kana) || entry.input_mode != .Kana {
			fmt.eprintln("self-test FAIL: menu Mode_Kana")
			return passed, total, false
		}
		if !trigger_menu_tag(ctrl, .Mode_Japanese) || entry.input_mode != .Romaji {
			fmt.eprintln("self-test FAIL: panel scenario 3f (menu Mode_Japanese)")
			return passed, total, false
		}

		// Drawing failure keeps keyboard selection usable (arrows, digits, Return).
		fail_draw :: proc(pp: ^panel.Panel, _: panel.Rect, _: i32) -> panel.Error {
			_, rerr := panel.render(pp, 0.0)
			return rerr if rerr != .None else .Render_Failed
		}
		st.panel_show_override = fail_draw
		defer { st.panel_show_override = nil }
		fails_before := st.panel_draw_failures

		_ = send_ascii_keys(ctrl, "hasi")
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		if st.panel_draw_failures <= fails_before || st.last_panel_err == .None {
			fmt.eprintln("self-test FAIL: panel scenario 3g (draw failure not recorded)")
			return passed, total, false
		}
		cands_f, _ := engine.session_seg_candidates(&entry.sess)
		want_f, err_f := strings.clone(cands_f[1].surface)
		if err_f != .None {
			return passed, total, false
		}
		defer delete(want_f)
		cand_f1_typed := cands_f[1].whole_comp || cands_f[1].typed_slot != .None || cands_f[1].kind == .Halfwidth_Ascii
		_ = send_key_event(ctrl, engine.Key{kind = .Down})
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		got_f := imk.fake_client_text(&fc)
		ok_f := (got_f == want_f) ||
			(st.space_after_english && cand_f1_typed && engine.trailing_typed_english_gets_space(want_f) &&
			 len(got_f) == len(want_f) + 1 && strings.has_prefix(got_f, want_f) && got_f[len(want_f)] == ' ')
		if fc.has_marked || !ok_f || panel.is_overlay_visible(p) {
			fmt.eprintln("self-test FAIL: panel scenario 3h (keyboard selection failed after draw error)")
			return passed, total, false
		}
		passed += 1
	}

	// 4. U4: Undo of a candidate-list choice + candidate panel anchor after undo in both old and IMK modes.
	for imk_mode in ([2]bool{false, true}) {
		total += 1
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "abcde", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit", imk_range_mode = imk_mode}) {
			return passed, total, false
		}
		defer imk.fake_client_destroy(&fc)
		fc.first_rect = imk.Rect{x = 200, y = 400, w = 2, h = 18}
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			return passed, total, false
		}
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(st, id, &c)
		imk.controller_activate(ctrl)

		_ = send_ascii_keys(ctrl, "kikai")
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		_ = send_key_event(ctrl, engine.Key{kind = .Down})
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		chosen := strings.clone(imk.fake_client_text(&fc))
		defer delete(chosen)
		if fc.has_marked || len(chosen) <= len("abcde") {
			fmt.eprintf("self-test FAIL: panel scenario 4a (list choice commit, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		if !send_key_event(ctrl, engine.Key{kind = .Undo}) || !fc.has_marked {
			fmt.eprintf("self-test FAIL: panel scenario 4b (undo of list choice, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		fc.last_first_rect_req = imk.NOT_FOUND_RANGE
		_ = send_key_event(ctrl, engine.Key{kind = .Space})
		if fc.last_first_rect_req.location != 5 {
			fmt.eprintf("self-test FAIL: panel scenario 4c (post-undo anchor loc=%d want 5, imk_mode=%v)\n", fc.last_first_rect_req.location, imk_mode)
			return passed, total, false
		}
		entry4, _ := imk.session_table_lookup(st, id)
		cands_u, _ := engine.session_seg_candidates(&entry4.sess)
		if len(cands_u) < 2 {
			fmt.eprintf("self-test FAIL: panel scenario 4c2 (too few candidates after undo, imk_mode=%v)\n", imk_mode)
			return passed, total, false
		}
		want_u, err_wu := strings.concatenate({"abcde", cands_u[1].surface})
		if err_wu != .None {
			return passed, total, false
		}
		defer delete(want_u)
		cand_u1_typed := cands_u[1].whole_comp || cands_u[1].typed_slot != .None || cands_u[1].kind == .Halfwidth_Ascii
		cand_u1_surf, err_u1s := strings.clone(cands_u[1].surface)
		if err_u1s != .None {
			return passed, total, false
		}
		defer delete(cand_u1_surf)
		_ = send_key_event(ctrl, engine.Key{kind = .Down})
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		got_u := imk.fake_client_text(&fc)
		ok_u := (got_u == want_u) ||
			(st.space_after_english && cand_u1_typed && engine.trailing_typed_english_gets_space(cand_u1_surf) &&
			 len(got_u) == len(want_u) + 1 && strings.has_prefix(got_u, want_u) && got_u[len(want_u)] == ' ')
		if fc.has_marked || !ok_u {
			fmt.eprintf("self-test FAIL: panel scenario 4d (re-commit after undo, imk_mode=%v got=%q want=%q)\n", imk_mode, got_u, want_u)
			return passed, total, false
		}
		passed += 1
	}

	return passed, total, true
}

@(private = "package")
ensure_self_test_app :: proc() {
	cls := (^NS.Object)(ObjC.objc_lookUpClass("NSApplication"))
	if cls == nil {
		return
	}
	app := intrinsics.objc_send(^NS.Object, cls, "sharedApplication")
	if app != nil {
		// NSApplicationActivationPolicyProhibited = 2: no Dock icon during --self-test.
		_ = intrinsics.objc_send(bool, app, "setActivationPolicy:", NS.Integer(2))
	}
}

// Verify S08 background worker integration through real KonbuInputController on the real dictionary:
// lazy start on first activateServer:, short right context homophone revision, context toggle off,
// classic-mode pre-Space request, and 3-failure Off reflected in the controller menu.
@(private = "file")
check_model_worker_integration :: proc(eng: ^engine.Engine) -> bool {
	St_Mock :: struct {
		mu:         sync.Mutex,
		fail_all:   bool,
		saw_left:   bool,
		saw_right:  bool,
	}
	@(static) g_st_mock: ^St_Mock

	st_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
		_ = dir
		_ = allocator
		return model.Handle(rawptr(g_st_mock)), .None
	}
	st_close :: proc(h: model.Handle) { _ = h }
	st_info :: proc(h: model.Handle) -> model.Info {
		_ = h
		return model.Info{name = "selftest-model", max_tokens = 256, backend = "mock", rank_deadline_ms = 200}
	}
	st_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = cancel
		m := (^St_Mock)(h)
		if m == nil {
			return .Failed
		}
		sync.mutex_lock(&m.mu)
		fail := m.fail_all
		m.saw_left = len(r.left) > 0
		m.saw_right = len(r.right) > 0
		sync.mutex_unlock(&m.mu)
		if fail {
			return .Failed
		}
		want := "箸" if (strings.contains(r.left, "食") || strings.contains(r.right, "食")) else "橋"
		for cand, i in r.candidates {
			out[i] = model.Score{log_prob = -0.1 if cand == want else -8.0, diverge_at = -1}
		}
		return .Done
	}

	mock := St_Mock{}
	g_st_mock = &mock
	defer { g_st_mock = nil }

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()

	adp := model.Adapter{
		name             = "selftest-model",
		rank_deadline_ms = 200,
		open             = st_open,
		close            = st_close,
		info             = st_info,
		score            = st_score,
	}
	if !imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = adp, dir = "selftest"},
		initial_model_name = "selftest-model",
		use_context        = true,
	}) {
		return false
	}

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "今で食べる", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return false
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len("今")))
	c := imk.fake_client_table(&fc)

	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		return false
	}
	defer imk.release_controller(ctrl)
	id := imk.controller_session_id(ctrl)
	_ = imk.session_set_client_override(st, id, &c)

	// Worker must start lazily on first activateServer:, not before.
	if imk.session_table_worker(st) != nil {
		fmt.eprintln("self-test FAIL: S08 worker started before first activateServer:")
		return false
	}
	imk.controller_activate(ctrl)
	w := imk.session_table_worker(st)
	if w == nil {
		fmt.eprintln("self-test FAIL: S08 worker not started on activateServer:")
		return false
	}
	snap, rok := worker.wait_for_have(w, 1, 2 * time.Second)
	if !rok || snap.model_state != .Ready {
		fmt.eprintln("self-test FAIL: S08 worker did not reach Ready")
		return false
	}

	// Short right context ("で食べる", < 40 chars) revises "はし" -> "箸".
	_ = send_ascii_keys(ctrl, "hashi")
	dl := time.tick_add(time.tick_now(), 2 * time.Second)
	for st.model_results_received < 1 && time.tick_diff(time.tick_now(), dl) > 0 {
		imk.pump_main_runloop(0.005)
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	if imk.fake_client_text(&fc) != "今箸で食べる" {
		fmt.eprintf("self-test FAIL: S08 right-context revision got %q\n", imk.fake_client_text(&fc))
		return false
	}

	// Context off sends no left/right context.
	imk.session_table_set_use_context(st, false)
	res_before := st.model_results_received
	_ = send_ascii_keys(ctrl, "hashi")
	dl2 := time.tick_add(time.tick_now(), 2 * time.Second)
	for st.model_results_received < res_before + 1 && time.tick_diff(time.tick_now(), dl2) > 0 {
		imk.pump_main_runloop(0.005)
	}
	sync.mutex_lock(&mock.mu)
	sent_any_ctx := mock.saw_left || mock.saw_right
	sync.mutex_unlock(&mock.mu)
	if sent_any_ctx {
		fmt.eprintln("self-test FAIL: S08 sent context when use_context=false")
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})

	// Three consecutive failures switch the model Off and the menu shows it.
	sync.mutex_lock(&mock.mu)
	mock.fail_all = true
	sync.mutex_unlock(&mock.mu)
	for _ in 0 ..< 3 {
		rb := st.model_results_received
		_ = send_ascii_keys(ctrl, "hashi")
		dlf := time.tick_add(time.tick_now(), 2 * time.Second)
		for st.model_results_received < rb + 1 && time.tick_diff(time.tick_now(), dlf) > 0 {
			imk.pump_main_runloop(0.005)
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	}
	if worker.snapshot(w).model_state != request.Model.Off {
		fmt.eprintln("self-test FAIL: S08 3 failures did not switch worker Off")
		return false
	}
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		menu_obj := imk.controller_menu(ctrl)
		if menu_obj == nil || st.model_state != .Off {
			fmt.eprintln("self-test FAIL: S08 menu did not reflect model Off")
			return false
		}
	}
	if st.total_path_ok_failures != 0 {
		fmt.eprintln("self-test FAIL: S08 path_ok_failures != 0")
		return false
	}
	imk.controller_will_close(ctrl)
	return true
}

// Verify S10 range correction through real KonbuInputController on the real dictionary:
// menu command & shortcut open the findings panel, apply one, choose another candidate,
// apply all eligible, revert all, emoji/non-BMP, no-model notice, and 2,000-char p99 <= 16 ms.
@(private = "file")
check_range_correction :: proc(eng: ^engine.Engine) -> bool {
	St_Fix_Mock :: struct {
		mu:            sync.Mutex,
		in_flight:     int,
		max_in_flight: int,
	}
	@(static) g_st_fix_mock: ^St_Fix_Mock

	st_fix_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
		_ = dir
		_ = allocator
		return model.Handle(rawptr(g_st_fix_mock)), .None
	}
	st_fix_close :: proc(h: model.Handle) { _ = h }
	st_fix_info :: proc(h: model.Handle) -> model.Info {
		_ = h
		return model.Info{name = "selftest-fix", max_tokens = 256, backend = "mock", rank_deadline_ms = 200}
	}
	st_fix_fits :: proc(h: model.Handle, r: model.Request) -> bool {
		_ = h
		_ = r
		return true
	}
	st_fix_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = cancel
		m := (^St_Fix_Mock)(h)
		if m == nil || len(r.candidates) == 0 {
			return .Failed
		}
		sync.mutex_lock(&m.mu)
		m.in_flight += 1
		if m.in_flight > m.max_in_flight {
			m.max_in_flight = m.in_flight
		}
		sync.mutex_unlock(&m.mu)
		defer {
			sync.mutex_lock(&m.mu)
			m.in_flight -= 1
			sync.mutex_unlock(&m.mu)
		}

		orig := r.candidates[0]
		out[0] = model.Score{log_prob = -10.0, diverge_at = -1}
		for i in 1 ..< len(r.candidates) {
			cand := r.candidates[i]
			lp: f32 = -10.5
			if strings.contains(orig, "厚い") && strings.contains(cand, "暑い") {
				lp = -5.5 // +4.5 nats: suggest only
			} else if strings.contains(orig, "厚い") && strings.contains(cand, "熱い") {
				lp = -6.5 // +3.5 nats: 2nd alternative
			} else if strings.contains(orig, "防止") && strings.contains(cand, "帽子") {
				lp = -3.0 // +7.0 nats: auto-eligible
			} else if strings.contains(orig, "講演") && strings.contains(cand, "公園") {
				lp = -2.5 // +7.5 nats: auto-eligible
			} else if strings.contains(orig, "機械") && strings.contains(cand, "機会") {
				lp = -3.0 // +7.0 nats: auto-eligible
			}
			out[i] = model.Score{log_prob = lp, diverge_at = -1}
		}
		return .Done
	}

	pump_fix :: proc(entry: ^imk.Session_Entry) -> bool {
		dl := time.tick_add(time.tick_now(), 5 * time.Second)
		for entry.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl) > 0 {
			imk.pump_main_runloop(0.002)
		}
		return entry.fix_state.sm.phase != .Checking
	}

	// 1. No-model case: panel reports that no check is possible and offers nothing.
	{
		if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
			return false
		}
		defer imk.runtime_destroy()
		st := imk.runtime_table()

		doc := "白い防止をかぶって講演を歩いた。"
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return false
		}
		defer imk.fake_client_destroy(&fc)
		fc.first_rect = imk.Rect{200, 400, 10, 20}
		imk.fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := imk.fake_client_table(&fc)

		ctrl := imk.create_controller_for_test()
		if ctrl == nil do return false
		defer imk.release_controller(ctrl)
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(st, id, &c)
		imk.controller_activate(ctrl)

		if !trigger_menu_tag(ctrl, .Check_Selection) {
			fmt.eprintln("self-test FAIL: S10 menu Check_Selection failed (no model)")
			return false
		}
		if !strings.contains(panel.current_status(imk.runtime_panel()), imk.TEXT_FIX_NO_MODEL) || panel.row_count(imk.runtime_panel()) != 0 {
			fmt.eprintf("self-test FAIL: S10 no-model panel status=%q\n", panel.current_status(imk.runtime_panel()))
			return false
		}
		_ = send_key_event(ctrl, engine.Key{kind = .Escape})
		imk.controller_will_close(ctrl)
	}

	// 2. Menu command, shortcut, apply one, choose candidate, apply all eligible, revert all, emoji, 2000 chars.
	mock := St_Fix_Mock{}
	g_st_fix_mock = &mock
	defer { g_st_fix_mock = nil }

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()

	adp := model.Adapter{
		name             = "selftest-fix",
		rank_deadline_ms = 200,
		open             = st_fix_open,
		close            = st_fix_close,
		info             = st_fix_info,
		score            = st_fix_score,
		fits             = st_fix_fits,
	}
	if !imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = adp, dir = "selftest-fix"},
		initial_model_name = "selftest-fix",
		use_context        = true,
	}) {
		return false
	}

	ctrl := imk.create_controller_for_test()
	if ctrl == nil do return false
	defer imk.release_controller(ctrl)
	id := imk.controller_session_id(ctrl)

	// 2a. Menu command: apply one, revert, choose 2nd candidate, apply all eligible, revert all.
	orig := "夏の日差しが厚い中、白い防止をかぶって講演の芝生を歩いた。"
	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, orig, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return false
	}
	defer imk.fake_client_destroy(&fc)
	fc.first_rect = imk.Rect{200, 400, 10, 20}
	imk.fake_client_set_selection_bytes(&fc, 0, u32(len(orig)))
	c := imk.fake_client_table(&fc)
	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_activate(ctrl)
	entry, _ := imk.session_table_lookup(st, id)

	snap, wok := worker.wait_for_have(imk.session_table_worker(st), 1, 2 * time.Second)
	if !wok || snap.model_state != request.Model.Ready {
		fmt.eprintln("self-test FAIL: S10 worker did not reach Ready")
		return false
	}

	if !trigger_menu_tag(ctrl, .Check_Selection) || !pump_fix(entry) {
		fmt.eprintln("self-test FAIL: S10 menu Check_Selection did not complete")
		return false
	}
	if entry.fix_state.sm.phase != fix.Phase.Showing || entry.fix_state.sm.count != 3 {
		fmt.eprintf("self-test FAIL: S10 expected 3 findings, got phase=%v count=%d\n", entry.fix_state.sm.phase, entry.fix_state.sm.count)
		return false
	}
	// Apply one suggestion (finding 0: 厚い -> 暑い), then revert.
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	if imk.fake_client_text(&fc) != "夏の日差しが暑い中、白い防止をかぶって講演の芝生を歩いた。" {
		fmt.eprintf("self-test FAIL: S10 apply_one got %q\n", imk.fake_client_text(&fc))
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Char, r = 'z'})
	if imk.fake_client_text(&fc) != orig {
		fmt.eprintf("self-test FAIL: S10 revert after apply_one got %q\n", imk.fake_client_text(&fc))
		return false
	}
	// Choose 2nd alternative for finding 0 (Right -> 熱い, Enter), apply all eligible ('a'), then revert all ('z').
	_ = send_key_event(ctrl, engine.Key{kind = .Right})
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	if imk.fake_client_text(&fc) != "夏の日差しが熱い中、白い防止をかぶって講演の芝生を歩いた。" {
		fmt.eprintf("self-test FAIL: S10 choose alternative got %q\n", imk.fake_client_text(&fc))
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Char, r = 'a'})
	if imk.fake_client_text(&fc) != "夏の日差しが熱い中、白い帽子をかぶって公園の芝生を歩いた。" {
		fmt.eprintf("self-test FAIL: S10 apply_all_eligible got %q\n", imk.fake_client_text(&fc))
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Char, r = 'z'})
	if imk.fake_client_text(&fc) != orig {
		fmt.eprintf("self-test FAIL: S10 revert_all got %q\n", imk.fake_client_text(&fc))
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Escape})

	// 2b. Shortcut (Control + Shift + R) on emoji / non-BMP sentence.
	emoji_doc := "😀🎉貴重な機械を逃した𠀋。"
	fc_em: imk.Fake_Client
	if !imk.fake_client_init(&fc_em, emoji_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return false
	}
	defer imk.fake_client_destroy(&fc_em)
	fc_em.first_rect = imk.Rect{200, 400, 10, 20}
	imk.fake_client_set_selection_bytes(&fc_em, 0, u32(len(emoji_doc)))
	c_em := imk.fake_client_table(&fc_em)
	_ = imk.session_set_client_override(st, id, &c_em)

	if !send_key_event(ctrl, imk.CHECK_SHORTCUT_KEY) || !pump_fix(entry) {
		fmt.eprintln("self-test FAIL: S10 shortcut check did not complete")
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	if imk.fake_client_text(&fc_em) != "😀🎉貴重な機会を逃した𠀋。" {
		fmt.eprintf("self-test FAIL: S10 emoji apply got %q\n", imk.fake_client_text(&fc_em))
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Char, r = 'z'})
	if imk.fake_client_text(&fc_em) != emoji_doc {
		fmt.eprintf("self-test FAIL: S10 emoji revert got %q\n", imk.fake_client_text(&fc_em))
		return false
	}
	_ = send_key_event(ctrl, engine.Key{kind = .Escape})

	// 2c. 2,000-character selection checked across many batches one at a time on the real dictionary,
	//     measuring every main-thread step duration and asserting p99 <= 16 ms (S10 acceptance #4).
	_ = send_key_event(ctrl, engine.Key{kind = .Escape})
	imk.controller_will_close(ctrl)
	imk.release_controller(ctrl)
	ctrl = nil
	imk.runtime_destroy()

	{
		St_Fix_Queued :: struct {
			res: ^worker.Result,
			cb:  worker.Result_Proc,
			ctx: rawptr,
		}
		St_Fix_Queue :: struct {
			mu:    sync.Mutex,
			items: [dynamic]St_Fix_Queued,
		}
		@(static) g_st_fq: ^St_Fix_Queue
		fq := St_Fix_Queue{}
		defer {
			for it in fq.items {
				worker.free_result(it.res)
			}
			delete(fq.items)
		}
		g_st_fq = &fq
		defer { g_st_fq = nil }

		fq_handoff :: proc(res: ^worker.Result, cb: worker.Result_Proc, ctx: rawptr) {
			sync.mutex_lock(&g_st_fq.mu)
			_, _ = append(&g_st_fq.items, St_Fix_Queued{res = res, cb = cb, ctx = ctx})
			sync.mutex_unlock(&g_st_fq.mu)
		}

		if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
			return false
		}
		defer imk.runtime_destroy()
		st2 := imk.runtime_table()

		if !imk.session_table_configure_model(st2, imk.Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = adp, dir = "selftest-fix"},
			initial_model_name = "selftest-fix",
			handoff            = fq_handoff,
			use_context        = true,
		}) {
			return false
		}

		unit := "夏の日差しが厚い中、白い防止をかぶって講演の芝生を歩いた。" // 29 runes
		b2k: strings.Builder
		if _, berr := strings.builder_init(&b2k); berr != .None {
			return false
		}
		defer strings.builder_destroy(&b2k)
		for _ in 0 ..< 68 {
			strings.write_string(&b2k, unit) // 68 * 29 = 1972 runes
		}
		strings.write_string(&b2k, "貴重な機械を逃した。") // +10 = 1982 runes <= 2000
		doc2k := strings.to_string(b2k)

		fc2k: imk.Fake_Client
		if !imk.fake_client_init(&fc2k, doc2k, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return false
		}
		defer imk.fake_client_destroy(&fc2k)
		fc2k.first_rect = imk.Rect{200, 400, 10, 20}
		imk.fake_client_set_selection_bytes(&fc2k, 0, u32(len(doc2k)))
		c2k := imk.fake_client_table(&fc2k)

		ctrl2 := imk.create_controller_for_test()
		if ctrl2 == nil do return false
		defer imk.release_controller(ctrl2)
		id2 := imk.controller_session_id(ctrl2)
		_ = imk.session_set_client_override(st2, id2, &c2k)
		imk.controller_activate(ctrl2)
		entry2, _ := imk.session_table_lookup(st2, id2)

		snap2, wok2 := worker.wait_for_have(imk.session_table_worker(st2), 1, 2 * time.Second)
		if !wok2 || snap2.model_state != request.Model.Ready {
			fmt.eprintln("self-test FAIL: S10 2000-char worker did not reach Ready")
			return false
		}

		// Warm up one-time panel Metal shader compilation through the normal controller flow (design 11.1).
		warm_doc := "貴重な機械を逃した。"
		fc_w: imk.Fake_Client
		if !imk.fake_client_init(&fc_w, warm_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return false
		}
		defer imk.fake_client_destroy(&fc_w)
		fc_w.first_rect = imk.Rect{200, 400, 10, 20}
		imk.fake_client_set_selection_bytes(&fc_w, 0, u32(len(warm_doc)))
		c_w := imk.fake_client_table(&fc_w)
		_ = imk.session_set_client_override(st2, id2, &c_w)
		_ = send_key_event(ctrl2, imk.CHECK_SHORTCUT_KEY)
		dl_w := time.tick_add(time.tick_now(), 2 * time.Second)
		for entry2.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl_w) > 0 {
			it: St_Fix_Queued
			has_it := false
			sync.mutex_lock(&fq.mu)
			if len(fq.items) > 0 {
				it = fq.items[0]
				ordered_remove(&fq.items, 0)
				has_it = true
			}
			sync.mutex_unlock(&fq.mu)
			if has_it {
				it.cb(it.res, it.ctx)
			} else {
				time.sleep(200 * time.Microsecond)
			}
		}
		_ = send_key_event(ctrl2, engine.Key{kind = .Escape})
		_ = imk.session_set_client_override(st2, id2, &c2k)

		step_ms, serr := make([dynamic]f64, 0, 256)
		if serr != .None do return false
		defer delete(step_ms)

		st2.check_batches_published = 0
		mock.max_in_flight = 0
		t_start := time.tick_now()
		if !send_key_event(ctrl2, imk.CHECK_SHORTCUT_KEY) {
			fmt.eprintln("self-test FAIL: S10 2000-char start failed")
			return false
		}
		_, _ = append(&step_ms, time.duration_milliseconds(time.tick_diff(t_start, time.tick_now())))

		dl2 := time.tick_add(time.tick_now(), 15 * time.Second)
		for entry2.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl2) > 0 {
			it: St_Fix_Queued
			has_it := false
			sync.mutex_lock(&fq.mu)
			if len(fq.items) > 0 {
				it = fq.items[0]
				ordered_remove(&fq.items, 0)
				has_it = true
			}
			sync.mutex_unlock(&fq.mu)
			if !has_it {
				time.sleep(200 * time.Microsecond)
				continue
			}
			ts := time.tick_now()
			it.cb(it.res, it.ctx)
			_, _ = append(&step_ms, time.duration_milliseconds(time.tick_diff(ts, time.tick_now())))
		}

		if entry2.fix_state.sm.phase != fix.Phase.Showing ||
		   st2.check_batches_published < 60 ||
		   mock.max_in_flight != 1 ||
		   entry2.fix_state.sm.count != 32 {
			fmt.eprintf(
				"self-test FAIL: S10 2000-char phase=%v batches=%d max_in_flight=%d findings=%d\n",
				entry2.fix_state.sm.phase,
				st2.check_batches_published,
				mock.max_in_flight,
				entry2.fix_state.sm.count,
			)
			return false
		}

		slice.sort(step_ms[:])
		p99_idx := (len(step_ms) * 99) / 100
		if p99_idx >= len(step_ms) do p99_idx = len(step_ms) - 1
		if step_ms[p99_idx] > 16.0 {
			fmt.eprintf("self-test FAIL: S10 2000-char main-thread step p99=%.2f ms > 16 ms\n", step_ms[p99_idx])
			return false
		}
		_ = send_key_event(ctrl2, engine.Key{kind = .Escape})
		imk.controller_will_close(ctrl2)
	}
	return true
}

// Verify G3 acceptance #2 & #4 with real genmai weights in one process:
//   - Missing model converts with dictionary and names which model is missing in the menu.
//   - Reload after earlier failures switches to genmai-90M (and genmai-310M if present) then none
//     without blocking a key and returns the old model's memory.
//   - Whole sentences typed with the real genmai-90M model settle cleanly without switching back
//     and forth (0 dict flickers, 0 bounces, 0 settled changes), and reports pause change rate.
@(private = "file")
check_real_model_settling_and_reload :: proc(
	eng: ^engine.Engine,
	model_dir: string,
) -> (ran: bool, pause_changed: int, pause_total: int, ok: bool) {
	if len(model_dir) == 0 {
		return false, 0, 0, true
	}
	wpath, werr := filepath.join({model_dir, "konbu.weights"}, context.allocator)
	if werr != .None {
		return false, 0, 0, false
	}
	defer delete(wpath)
	if !os.exists(wpath) {
		return false, 0, 0, true
	}

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return true, 0, 0, false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()

	// 1. Start with missing genmai-90M in a temporary models_dir using the production
	//    `resolve_model_config` resolver and NO settings.json (High 1).
	tmp_home, tmp_err := os.make_directory_temp("", "konbu-selftest-high1-*", context.allocator)
	if tmp_err != nil {
		fmt.eprintln("self-test FAIL: G3 temp dir creation failed")
		return true, 0, 0, false
	}
	defer {
		_ = os.remove_all(tmp_home)
		delete(tmp_home)
	}
	tmp_models, _ := filepath.join({tmp_home, "models"}, context.allocator)
	defer delete(tmp_models)
	tmp_g90, _ := filepath.join({tmp_models, "genmai-90M"}, context.allocator)
	defer delete(tmp_g90)
	tmp_wpath, _ := filepath.join({tmp_g90, "konbu.weights"}, context.allocator)
	defer delete(tmp_wpath)
	tmp_set, _ := filepath.join({tmp_home, "settings.json"}, context.allocator)
	defer delete(tmp_set)
	abs_wpath, abs_err := os.get_absolute_path(wpath, context.allocator)
	if abs_err != nil {
		fmt.eprintln("self-test FAIL: G3 failed to resolve weights path")
		return true, 0, 0, false
	}
	defer delete(abs_wpath)

	if !imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled       = true,
		settings_path = tmp_set,
		models_dir    = tmp_models,
		resolver      = resolve_model_config,
		use_context   = true,
	}) {
		return true, 0, 0, false
	}

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return true, 0, 0, false
	}
	defer imk.fake_client_destroy(&fc)
	c := imk.fake_client_table(&fc)

	ctrl := imk.create_controller_for_test()
	if ctrl == nil {
		return true, 0, 0, false
	}
	defer {
		imk.controller_will_close(ctrl)
		imk.release_controller(ctrl)
	}
	id := imk.controller_session_id(ctrl)
	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_activate(ctrl)

	w := imk.session_table_worker(st)
	if w == nil {
		fmt.eprintln("self-test FAIL: G3 worker not started")
		return true, 0, 0, false
	}
	snap_miss, rok_miss := worker.wait_for_have(w, 1, 5 * time.Second)
	if !rok_miss || snap_miss.model_state != request.Model.Off || snap_miss.last_open_error != .Not_Found {
		fmt.eprintln("self-test FAIL: G3 missing model did not report Not_Found")
		return true, 0, 0, false
	}
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		menu_obj := imk.controller_menu(ctrl)
		ms_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(imk.Menu_Tag.Model_Status))
		if ms_item == nil {
			fmt.eprintln("self-test FAIL: G3 menu missing Model_Status")
			return true, 0, 0, false
		}
		title_obj := intrinsics.objc_send(rawptr, (^NS.Object)(ms_item), "title")
		title_cs := intrinsics.objc_send(cstring, (^NS.Object)(title_obj), "UTF8String") if title_obj != nil else nil
		title := string(title_cs) if title_cs != nil else ""
		if !strings.contains(title, "genmai-90M") || !strings.contains(title, "未導入") {
			fmt.eprintf("self-test FAIL: G3 missing model menu title=%q\n", title)
			return true, 0, 0, false
		}
	}

	// Dictionary still converts while model is missing.
	_ = send_ascii_keys(ctrl, "kyou")
	_ = send_key_event(ctrl, engine.Key{kind = .Enter})
	if imk.fake_client_text(&fc) != "今日" {
		fmt.eprintf("self-test FAIL: G3 dict fallback while missing got %q\n", imk.fake_client_text(&fc))
		return true, 0, 0, false
	}

	// 2a. Put a half-written weights file in place (no settings.json change) -> activateServer:
	//     tries opening and fails (.Bad_Format), never opening the half-written file for good.
	if os.make_directory_all(tmp_g90) != nil || os.write_entire_file(tmp_wpath, transmute([]u8)string("HALF")) != nil {
		fmt.eprintln("self-test FAIL: High 1 could not write half-written weights")
		return true, 0, 0, false
	}
	imk.controller_activate(ctrl)
	snap_half, rok_half := worker.wait_for_have(w, 2, 5 * time.Second)
	if !rok_half || snap_half.model_state != request.Model.Off || snap_half.last_open_error != .Bad_Format {
		fmt.eprintf("self-test FAIL: High 1 half-written weights state=%v err=%v\n", snap_half.model_state, snap_half.last_open_error)
		return true, 0, 0, false
	}

	// 2b. Put real genmai-90M weights in place without touching settings.json and without a
	//     direct reload call -> next activateServer: picks it up automatically without blocking keys!
	_ = os.remove(tmp_wpath)
	if os.symlink(abs_wpath, tmp_wpath) != nil {
		fmt.eprintln("self-test FAIL: High 1 could not link real genmai-90M weights")
		return true, 0, 0, false
	}
	t_rel0 := time.tick_now()
	imk.controller_activate(ctrl)
	// Type a key immediately while genmai-90M is opening to verify non-blocking activation reload.
	_ = send_ascii_keys(ctrl, "a")
	_ = send_key_event(ctrl, engine.Key{kind = .Backspace})
	rel_ms := time.duration_milliseconds(time.tick_since(t_rel0))
	if rel_ms > 200.0 {
		fmt.eprintf("self-test FAIL: High 1 activate-reload+key blocked for %.2f ms\n", rel_ms)
		return true, 0, 0, false
	}
	snap_90, rok_90 := worker.wait_for_have(w, 3, 20 * time.Second)
	if !rok_90 || snap_90.model_state != request.Model.Ready {
		fmt.eprintln("self-test FAIL: High 1 genmai-90M did not reach Ready via activateServer:")
		return true, 0, 0, false
	}
	// Re-activating without changing the file must NOT reload the loaded model.
	imk.controller_activate(ctrl)
	if worker.snapshot(w).want != 3 {
		fmt.eprintf("self-test FAIL: High 1 unchanged model reloaded unexpectedly (want=%d)\n", worker.snapshot(w).want)
		return true, 0, 0, false
	}

	// 3. Whole-sentence live typing settling check with real genmai-90M through KonbuInputController.
	//    Verify words chosen by the model do not flicker back to dict or bounce back and forth,
	//    and measure how often the displayed text changes at a pause (full conversion).
	St_Span_Key :: struct {
		start: u32,
		end:   u32,
	}
	St_Span_Hist :: struct {
		surfaces:      [dynamic]string,
		model_chosen:  bool,
		model_surface: string,
		dict_before:   string,
		settled:       bool,
		settled_surf:  string,
	}
	destroy_st_hist :: proc(h: ^map[St_Span_Key]St_Span_Hist) {
		for _, &v in h^ {
			for s in v.surfaces { delete(s) }
			delete(v.surfaces)
		}
		delete(h^)
	}
	observe_ctrl_segs :: proc(
		entry: ^imk.Session_Entry,
		committed: u32,
		from_model: bool,
		hist: ^map[St_Span_Key]St_Span_Hist,
		flickers: ^int,
		bounces: ^int,
		settled_changes: ^int,
	) {
		disp := engine.session_display_segs(&entry.sess)
		if len(disp) < 2 {
			return
		}
		for si in 0 ..< len(disp) - 1 {
			sg := disp[si]
			key := St_Span_Key{start = committed + u32(sg.start), end = committed + u32(sg.end)}
			ent, ex := hist[key]
			if !ex {
				ent = St_Span_Hist{surfaces = make([dynamic]string, 0, 4)}
			}
			prev := ent.surfaces[len(ent.surfaces) - 1] if len(ent.surfaces) > 0 else ""
			if ent.settled && sg.surface != ent.settled_surf {
				settled_changes^ += 1
			}
			if sg.surface != prev {
				if !from_model && ent.model_chosen && prev == ent.model_surface && sg.surface == ent.dict_before {
					flickers^ += 1
				}
				if ent.model_chosen {
					revisited := false
					for old in ent.surfaces {
						if old == sg.surface {
							revisited = true
							break
						}
					}
					if revisited && len(ent.surfaces) >= 3 {
						bounces^ += 1
					}
				}
				cl, _ := strings.clone(sg.surface)
				append(&ent.surfaces, cl)
				if from_model && prev != "" {
					ent.model_chosen = true
					ent.dict_before = prev
					ent.model_surface = cl
				}
			}
			if sg.fixed && sg.end <= entry.sess.settled_end && !ent.settled {
				ent.settled = true
				ent.settled_surf = ent.surfaces[len(ent.surfaces) - 1]
			}
			hist[key] = ent
		}
	}

	sentences := [10]string{
		"hashiwowatattetaigannoekihemukatta.",
		"hashiwojouzunitsukattemamewotsukanda.",
		"kawagahanranshiteshuuhennodourogakansuishita.",
		"kamiwomijikakukittesapparishita.",
		"amegahageshikufuttekitanodekasawosashita.",
		"kikaigakoshoushitekoujounoraingatomatta.",
		"jishingahasseishitetatemonogaookikuyureta.",
		"teineinitegamiwokakukotogasukidesu.",
		"ryokousakidekinenshashinwotoruyoteidesu.",
		"kyouhaiitenkidesunewatashimokouenheikimasu.",
	}
	entry, eok := imk.session_table_lookup(st, id)
	if !eok {
		return true, 0, 0, false
	}

	live_finals := make([dynamic]string, 0, len(sentences))
	defer {
		for s in live_finals { delete(s) }
		delete(live_finals)
	}
	live_readings := make([dynamic]string, 0, len(sentences))
	defer {
		for s in live_readings { delete(s) }
		delete(live_readings)
	}

	base_reqs := st.model_requests_published
	base_applied := st.model_results_applied
	flickers := 0
	bounces := 0
	settled_changes := 0
	for sent in sentences {
		fc_s: imk.Fake_Client
		if !imk.fake_client_init(&fc_s, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return true, 0, 0, false
		}
		c_s := imk.fake_client_table(&fc_s)
		_ = imk.session_set_client_override(st, id, &c_s)
		imk.controller_deactivate(ctrl)
		imk.controller_activate(ctrl)

		hist := make(map[St_Span_Key]St_Span_Hist)
		committed_runes := u32(0)
		sent_rd: strings.Builder
		strings.builder_init(&sent_rd)

		for bi in 0 ..< len(sent) {
			prev_reqs := st.model_requests_published
			prev_res := st.model_results_received
			prev_rd_len := entry.sess.comp.reading
			_ = send_key_event(ctrl, engine.Key{kind = .Char, r = rune(sent[bi])})
			if entry.sess.comp.reading < prev_rd_len {
				committed_runes += u32(prev_rd_len - entry.sess.comp.reading)
			}
			if entry.sess.kana_state.pending_len == 0 {
				observe_ctrl_segs(entry, committed_runes, false, &hist, &flickers, &bounces, &settled_changes)
			}
			if st.model_requests_published > prev_reqs {
				dl := time.tick_add(time.tick_now(), 2 * time.Second)
				for (st.model_results_received <= prev_res || entry.sess.comp.held) && time.tick_diff(time.tick_now(), dl) > 0 {
					imk.pump_main_runloop(0.002)
				}
				if entry.sess.kana_state.pending_len == 0 {
					observe_ctrl_segs(entry, committed_runes, true, &hist, &flickers, &bounces, &settled_changes)
				}
			}
		}

		// Record full sentence reading via kana automaton before Enter commits.
		ks := engine.Session{kana_rules = entry.sess.kana_rules, kana_pool = entry.sess.kana_pool}
		kbuf: [engine.MAX_KANA_EMIT_BYTES]u8
		for bi in 0 ..< len(sent) {
			olen, _, _ := engine.kana_feed_byte(ks.kana_rules, ks.kana_pool, &ks.kana_state, sent[bi], kbuf[:])
			if olen > 0 { strings.write_bytes(&sent_rd, kbuf[:olen]) }
		}
		flen, _, _ := engine.kana_flush_state(ks.kana_rules, ks.kana_pool, &ks.kana_state, kbuf[:])
		if flen > 0 { strings.write_bytes(&sent_rd, kbuf[:flen]) }

		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		fin_clone, _ := strings.clone(imk.fake_client_text(&fc_s))
		rd_clone, _ := strings.clone(strings.to_string(sent_rd))
		append(&live_finals, fin_clone)
		append(&live_readings, rd_clone)

		strings.builder_destroy(&sent_rd)
		destroy_st_hist(&hist)
		imk.fake_client_destroy(&fc_s)
	}

	_ = imk.session_set_client_override(st, id, &c)

	if st.model_requests_published <= base_reqs || st.model_results_applied <= base_applied {
		fmt.eprintf(
			"self-test FAIL: G3 real-model stability had no applied model revisions (published=%d applied=%d)\n",
			st.model_requests_published - base_reqs,
			st.model_results_applied - base_applied,
		)
		return true, 0, len(sentences), false
	}

	if flickers != 0 || bounces != 0 || settled_changes != 0 {
		fmt.eprintf("self-test FAIL: G3 real-model stability flickers=%d bounces=%d settled_changes=%d\n", flickers, bounces, settled_changes)
		return true, 0, len(sentences), false
	}

	// 4. Reload to genmai-310M if installed next to genmai-90M, then reload to none and verify
	//    memory is released when the old model is unloaded (AC #2).
	fp_loaded := read_proc_metrics()
	parent_dir := filepath.dir(strings.trim_right(model_dir, "/"))
	dir_310, _ := filepath.join({parent_dir, "genmai-310M"}, context.allocator)
	defer delete(dir_310)
	wpath_310, _ := filepath.join({dir_310, "konbu.weights"}, context.allocator)
	defer delete(wpath_310)
	next_have := u32(4)
	if os.exists(wpath_310) {
		if imk.session_table_reload_model(st, worker.Model_Config{adapter = gpt2_metal.adapter(), dir = dir_310}, "genmai-310M") != .None {
			fmt.eprintln("self-test FAIL: G3 reload to genmai-310M failed")
			return true, 0, len(sentences), false
		}
		_ = send_ascii_keys(ctrl, "a")
		_ = send_key_event(ctrl, engine.Key{kind = .Backspace})
		snap_310, rok_310 := worker.wait_for_have(w, next_have, 30 * time.Second)
		if !rok_310 || snap_310.model_state != request.Model.Ready {
			fmt.eprintln("self-test FAIL: G3 genmai-310M did not reach Ready")
			return true, 0, len(sentences), false
		}
		next_have += 1
	}

	// Reload to none: closes active adapter and releases its GPU/weight buffers.
	if imk.session_table_reload_model(st, worker.Model_Config{}, "") != .None {
		fmt.eprintln("self-test FAIL: G3 reload to none failed")
		return true, 0, len(sentences), false
	}
	snap_off, rok_off := worker.wait_for_have(w, next_have, 10 * time.Second)
	if !rok_off || snap_off.model_state != request.Model.Off {
		fmt.eprintln("self-test FAIL: G3 reload to none did not reach Off")
		return true, 0, len(sentences), false
	}
	fp_unloaded := read_proc_metrics()
	if fp_loaded.ok && fp_unloaded.ok && fp_unloaded.phys_footprint_bytes >= fp_loaded.phys_footprint_bytes {
		fmt.eprintf(
			"self-test FAIL: G3 unloading model did not reduce footprint (loaded=%d B, unloaded=%d B)\n",
			fp_loaded.phys_footprint_bytes,
			fp_unloaded.phys_footprint_bytes,
		)
		return true, 0, len(sentences), false
	}

	// 5. Measure how often the text changes at a pause (full conversion vs live-typed text).
	adp := gpt2_metal.adapter()
	h_pause, herr := adp.open(model_dir, context.allocator)
	if herr == .None && h_pause != nil {
		defer adp.close(h_pause)
		pause_total = len(sentences)
		for i in 0 ..< len(sentences) {
			engine.reset(eng)
			pr, perr := engine.convert_and_rank(eng, adp, h_pause, "", "", live_readings[i], engine.MAX_CANDIDATES, engine.default_rank_params(), 0, check_feas = false, live = false)
			if perr == .None {
				if len(pr.candidates) > 0 && pr.candidates[0].surface != live_finals[i] {
					pause_changed += 1
				}
				engine.free_convert_and_rank_result(&pr)
			}
		}
	}

	return true, pause_changed, pause_total, true
}

// Run in-process controller self-test without creating any IMKServer (design 12).
run_self_test :: proc(dict_path: string, typing_path: string, model_dir: string = "") -> bool {
	ensure_self_test_app()
	// 1. Verify controller class selectors and type encodings.
	sel_ok, bad_sel := imk.verify_controller_selectors()
	if !sel_ok {
		fmt.eprintf("self-test FAIL: selector verification failed at %s\n", bad_sel)
		return false
	}

	// 2. Open real dictionary and initialize engine + runtime (no IMKServer created).
	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("self-test FAIL: failed to open dictionary %s (%v: %s)\n", dict_path, derr, dictfile.error_message(derr))
		return false
	}
	defer dictfile.close(&df)

	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("self-test FAIL: engine allocation failed")
		return false
	}
	defer free(eng)

	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("self-test FAIL: engine.init failed (%v)\n", eerr)
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("self-test FAIL: imk.runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()
	imk.runtime_table().is_secure_input = st_secure_hook
	imk.runtime_table().now_mono_ns = st_clock_hook
	g_st_secure = false
	g_st_clock_ns = 1_000_000_000

	// 3. Session lifecycle & main-queue callback lookup.
	if !check_lifecycle_and_main_queue() {
		return false
	}

	// 4. All rows of eval/typing.tsv through real KonbuInputController + Fake_Client.
	matched, total_rows, typing_ok := check_typing_tsv(typing_path)
	if !typing_ok {
		return false
	}

	// 5. All fake-client scenarios (no document access, ignored range, shorter, past end,
	//    unwritten actualRange, surrogates, text changed, secure input, focus loss, two sessions, Office).
	scen_passed, scen_total, scen_ok := check_fake_client_scenarios()
	if !scen_ok {
		return false
	}

	// 5b. Candidate panel, menu, and drawing-failure fallback scenarios (S06).
	panel_passed, panel_total, panel_ok := check_panel_and_menu()
	if !panel_ok || !check_live_sequences() {
		return false
	}
	scen_passed += panel_passed
	scen_total += panel_total

	// 6. Verify path_ok_failures == 0 (design 14).
	path_fails := imk.runtime_table().total_path_ok_failures
	if path_fails != 0 {
		fmt.eprintf("self-test FAIL: path_ok_failures=%d (must be 0)\n", path_fails)
		return false
	}

	// 6b. Model worker integration scenario on real dictionary (S08).
	imk.runtime_destroy()
	scen_total += 1
	if !check_model_worker_integration(eng) {
		return false
	}
	scen_passed += 1

	// 6c. Range correction controller flow on real dictionary (S10).
	scen_total += 1
	if !check_range_correction(eng) {
		return false
	}
	scen_passed += 1

	// 6d. Soak mid-focus lost-second-half and exact reading detection (S13 low 2).
	scen_total += 1
	if !check_soak_lost_second_half_detection(eng) {
		return false
	}
	scen_passed += 1

	// 6e. English eval settled-state scoring vs passing mid-word English switch.
	scen_total += 1
	if !check_english_eval_passing_switch(eng) {
		return false
	}
	scen_passed += 1

	// 7. Missing/bad dictionary fallback scenario (design 14) with empty dictfile.View{}.
	scen_total += 1
	if !check_dict_error_fallback() {
		return false
	}
	scen_passed += 1

	// 8. Real genmai model settling, pause-change reporting, and in-process reload / memory release (G3).
	real_ran, pause_changed, pause_total, real_ok := check_real_model_settling_and_reload(eng, model_dir)
	if !real_ok {
		return false
	}
	if real_ran {
		scen_total += 1
		scen_passed += 1
	}

	if real_ran {
		fmt.printf(
			"konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=%d/%d scenarios=%d/%d panel=%d/%d path_ok_failures=%d real_model=OK pause_changes=%d/%d\n",
			matched,
			total_rows,
			scen_passed,
			scen_total,
			panel_passed,
			panel_total,
			path_fails,
			pause_changed,
			pause_total,
		)
	} else {
		fmt.printf(
			"konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=%d/%d scenarios=%d/%d panel=%d/%d path_ok_failures=%d\n",
			matched,
			total_rows,
			scen_passed,
			scen_total,
			panel_passed,
			panel_total,
			path_fails,
		)
	}
	return true
}

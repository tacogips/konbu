#+test
#+build darwin
package imk

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"

// ---------------------------------------------------------------------------
// Synthetic dictionary builder for offline controller tests (no downloads)
// ---------------------------------------------------------------------------

@(private = "package")
Test_Dict_Entry :: struct {
	key:   string,
	value: string,
	lid:   u16,
	rid:   u16,
	cost:  u16,
}

@(private = "package")
Test_Romaji_Rule :: struct {
	inp:   string,
	out:   string,
	carry: string,
}

@(private = "package")
Test_Mock_Dict :: struct {
	view:              dictfile.View,
	key_bytes:         [dynamic]u8,
	key_offsets:       [dynamic]u32,
	key_slots:         []u32,
	key_tokens:        [dynamic]u32,
	tokens:            [dynamic]u64,
	value_bytes:       [dynamic]u8,
	value_offsets:     [dynamic]u32,
	value_slots:       []u32,
	value_tok_offsets: []u32,
	value_tok_indices: []u32,
	connections:       []i16,
	segmenter_bits:    []u8,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rule_entries:  [dynamic]dictfile.Pos_Rule_Entry,
	pos_rule_names:    [dynamic]u8,
	rom_entries:       [dynamic]dictfile.Romaji_Entry,
	rom_str_bytes:     [dynamic]u8,
}

@(private = "package")
test_mock_dict_destroy :: proc(m: ^Test_Mock_Dict) {
	delete(m.key_bytes)
	delete(m.key_offsets)
	delete(m.key_slots)
	delete(m.key_tokens)
	delete(m.tokens)
	delete(m.value_bytes)
	delete(m.value_offsets)
	delete(m.value_slots)
	delete(m.value_tok_offsets)
	delete(m.value_tok_indices)
	delete(m.connections)
	delete(m.segmenter_bits)
	delete(m.penalties)
	delete(m.pos_classes)
	delete(m.pos_rule_entries)
	delete(m.pos_rule_names)
	delete(m.rom_entries)
	delete(m.rom_str_bytes)
}

@(private = "package")
build_test_mock_dict :: proc(
	extra_entries: []Test_Dict_Entry = nil,
	extra_romaji: []Test_Romaji_Rule = nil,
) -> Test_Mock_Dict {
	entries := [?]Test_Dict_Entry{
		{"きょう", "今日", 3, 3, 2000},
		{"きょう", "京", 3, 3, 4500},
		{"きょう", "強", 3, 3, 5000},
		{"きょ", "許", 3, 3, 2500},
		{"きょ", "虚", 3, 3, 3000},
		{"うは", "右派", 3, 3, 2500},
		{"きょうは", "共和", 3, 3, 3500},
		{"は", "は", 5, 5, 1000},
		{"は", "葉", 3, 3, 3000},
		{"は", "歯", 3, 3, 3200},
		{"いい", "いい", 3, 3, 2000},
		{"てんき", "天気", 3, 3, 2000},
		{"てんき", "転機", 3, 3, 3500},
		{"です", "です", 5, 5, 1000},
		{"あした", "明日", 3, 3, 2000},
		{"あめ", "雨", 3, 3, 2000},
		{"。", "。", 6, 6, 500},
		{"、", "、", 6, 6, 500},
		{"にほん", "日本", 3, 3, 2000},
		{"はし", "橋", 3, 3, 2000},
		{"はし", "箸", 3, 3, 2100},
		{"はし", "端", 3, 3, 2200},
		{"はし", "梯", 3, 3, 2300},
		{"はし", "嘴", 3, 3, 2400},
		{"はし", "階", 3, 3, 2500},
		{"はし", "波止", 3, 3, 2600},
		{"はし", "土師", 3, 3, 2700},
		{"はし", "羽柴", 3, 3, 2800},
		{"はし", "橋脚", 3, 3, 2900},
		{"はし", "端渓", 3, 3, 3000},
		{"はし", "箸置", 3, 3, 3100},
		{"おつかれ", "おつ", 3, 3, 2000},
		{"かめ", "かめら", 3, 3, 2000},
		{"きかい", "機会", 3, 3, 2000},
		{"きかい", "機械", 3, 3, 2500},
		{"がっこう", "学校", 3, 3, 2000},
	}
	romaji := [?]Test_Romaji_Rule{
		{".", "。", ""},
		{",", "、", ""},
		{"kyo", "きょ", ""},
		{"shi", "し", ""},
		{"tsu", "つ", ""},
		{"nn", "ん", ""},
		{"n", "ん", ""},
		{"a", "あ", ""},
		{"i", "い", ""},
		{"u", "う", ""},
		{"e", "え", ""},
		{"o", "お", ""},
		{"ka", "か", ""},
		{"ki", "き", ""},
		{"sa", "さ", ""},
		{"su", "す", ""},
		{"ta", "た", ""},
		{"te", "て", ""},
		{"de", "で", ""},
		{"ni", "に", ""},
		{"ha", "は", ""},
		{"ho", "ほ", ""},
		{"me", "め", ""},
		{"re", "れ", ""},
	}

	pos_count :: u32(8)
	m := Test_Mock_Dict{}
	append(&m.key_offsets, 0)
	append(&m.key_tokens, 0)
	append(&m.value_offsets, 0)

	key_map := make(map[string]u32)
	defer delete(key_map)
	val_map := make(map[string]u32)
	defer delete(val_map)

	Key_Bucket :: struct {
		key:  string,
		toks: [dynamic]dict.Token,
	}
	buckets := make([dynamic]Key_Bucket)
	defer {
		for &b in buckets {
			delete(b.toks)
		}
		delete(buckets)
	}

	for ent in entries {
		vidx, vok := val_map[ent.value]
		if !vok {
			vidx = u32(len(m.value_offsets) - 1)
			append(&m.value_bytes, ..transmute([]u8)ent.value)
			append(&m.value_offsets, u32(len(m.value_bytes)))
			val_map[ent.value] = vidx
		}
		kidx, kok := key_map[ent.key]
		if !kok {
			kidx = u32(len(buckets))
			key_map[ent.key] = kidx
			append(&buckets, Key_Bucket{key = ent.key})
		}
		append(&buckets[kidx].toks, dict.Token{
			lid       = ent.lid,
			rid       = ent.rid,
			cost      = ent.cost,
			value_idx = vidx,
		})
	}
	for ent in extra_entries {
		vidx, vok := val_map[ent.value]
		if !vok {
			vidx = u32(len(m.value_offsets) - 1)
			append(&m.value_bytes, ..transmute([]u8)ent.value)
			append(&m.value_offsets, u32(len(m.value_bytes)))
			val_map[ent.value] = vidx
		}
		kidx, kok := key_map[ent.key]
		if !kok {
			kidx = u32(len(buckets))
			key_map[ent.key] = kidx
			append(&buckets, Key_Bucket{key = ent.key})
		}
		append(&buckets[kidx].toks, dict.Token{
			lid       = ent.lid,
			rid       = ent.rid,
			cost      = ent.cost,
			value_idx = vidx,
		})
	}

	for &b in buckets {
		enc, _ := dictfile.encode_key_alloc(b.key)
		defer delete(enc)
		append(&m.key_bytes, ..enc)
		append(&m.key_offsets, u32(len(m.key_bytes)))
		slice.sort_by(b.toks[:], proc(a, b: dict.Token) -> bool {
			if a.cost != b.cost do return a.cost < b.cost
			return a.value_idx < b.value_idx
		})
		for tok in b.toks {
			append(&m.tokens, dict.pack_token(tok))
		}
		append(&m.key_tokens, u32(len(m.tokens)))
	}

	key_count := u32(len(buckets))
	kcap := u32(16)
	for u64(key_count) * 4 >= u64(kcap) * 3 do kcap <<= 1
	m.key_slots = make([]u32, int(kcap))
	for ki in u32(0) ..< key_count {
		ks := m.key_offsets[ki]
		ke := m.key_offsets[ki + 1]
		h := dict.key_hash(m.key_bytes[ks:ke])
		p := h & (kcap - 1)
		for m.key_slots[p] != 0 do p = (p + 1) & (kcap - 1)
		m.key_slots[p] = ki + 1
	}

	val_count := u32(len(m.value_offsets) - 1)
	vcap := u32(16)
	for u64(val_count) * 4 >= u64(vcap) * 3 do vcap <<= 1
	m.value_slots = make([]u32, int(vcap))
	for vi in u32(0) ..< val_count {
		vs := m.value_offsets[vi]
		ve := m.value_offsets[vi + 1]
		h := dict.key_hash(m.value_bytes[vs:ve])
		p := h & (vcap - 1)
		for m.value_slots[p] != 0 do p = (p + 1) & (vcap - 1)
		m.value_slots[p] = vi + 1
	}

	m.value_tok_offsets = make([]u32, int(val_count) + 1)
	m.value_tok_indices = make([]u32, len(m.tokens))
	{
		val_counts := make([]u32, int(val_count))
		defer delete(val_counts)
		for tok_word in m.tokens {
			tok := dict.unpack_token(tok_word)
			if tok.value_idx < val_count {
				val_counts[tok.value_idx] += 1
			}
		}
		acc: u32 = 0
		for vi in u32(0) ..< val_count {
			m.value_tok_offsets[vi] = acc
			acc += val_counts[vi]
		}
		m.value_tok_offsets[val_count] = acc
		cursors := make([]u32, int(val_count))
		defer delete(cursors)
		copy(cursors, m.value_tok_offsets[:val_count])
		for tok_word, ti in m.tokens {
			tok := dict.unpack_token(tok_word)
			if tok.value_idx < val_count {
				pos := cursors[tok.value_idx]
				m.value_tok_indices[pos] = u32(ti)
				cursors[tok.value_idx] = pos + 1
			}
		}
	}
	m.connections = make([]i16, int(pos_count * pos_count))
	m.segmenter_bits = make([]u8, (int(pos_count * pos_count) + 7) / 8)
	for rid in u32(0) ..< pos_count {
		for lid in u32(0) ..< pos_count {
			if !(rid == 3 && lid == 5) {
				bit := rid * pos_count + lid
				m.segmenter_bits[bit >> 3] |= (u8(1) << (bit & 7))
			}
		}
	}
	m.penalties = make([]u16, int(pos_count) * 2)
	m.pos_classes = make([]u64, int(pos_count))

	rule_names := [?]struct { name: string, id: u16 }{
		{"Unknown", 1},
		{"Number", 2},
		{"FirstName", 4},
	}
	for rn, idx in rule_names {
		off := u32(len(m.pos_rule_names))
		append(&m.pos_rule_names, ..transmute([]u8)rn.name)
		append(&m.pos_rule_entries, dictfile.Pos_Rule_Entry{
			name_off = u32le(off),
			name_len = u16le(len(rn.name)),
			first_id = u16le(rn.id),
		})
		m.pos_classes[rn.id] |= (u64(1) << u64(idx))
	}

	for r in romaji {
		in_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.inp)
		out_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.out)
		car_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.carry)
		append(&m.rom_entries, dictfile.Romaji_Entry{
			in_off    = u32le(in_off),
			out_off   = u32le(out_off),
			carry_off = u32le(car_off),
			in_len    = u8(len(r.inp)),
			out_len   = u8(len(r.out)),
			carry_len = u8(len(r.carry)),
		})
	}
	for r in extra_romaji {
		in_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.inp)
		out_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.out)
		car_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.carry)
		append(&m.rom_entries, dictfile.Romaji_Entry{
			in_off    = u32le(in_off),
			out_off   = u32le(out_off),
			carry_off = u32le(car_off),
			in_len    = u8(len(r.inp)),
			out_len   = u8(len(r.out)),
			carry_len = u8(len(r.carry)),
		})
	}

	m.view = dictfile.View{
		pos_count         = pos_count,
		key_bytes         = m.key_bytes[:],
		key_offsets       = m.key_offsets[:],
		key_slots         = m.key_slots,
		key_tokens        = m.key_tokens[:],
		tokens            = m.tokens[:],
		value_bytes       = m.value_bytes[:],
		value_offsets     = m.value_offsets[:],
		value_slots       = m.value_slots,
		value_tok_offsets = m.value_tok_offsets,
		value_tok_indices = m.value_tok_indices,
		connections       = m.connections,
		segmenter_bits    = m.segmenter_bits,
		penalties         = m.penalties,
		pos_classes       = m.pos_classes,
		pos_rules         = dictfile.Pos_Rules_View{
			entries    = m.pos_rule_entries[:],
			name_bytes = m.pos_rule_names[:],
		},
		romaji = dictfile.Romaji_View{
			entries   = m.rom_entries[:],
			str_bytes = m.rom_str_bytes[:],
		},
	}
	return m
}

@(private = "package")
send_ascii_string :: proc(ctrl: rawptr, s: string) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	all_handled := true
	for r in s {
		ev := make_key_event(engine.Key{kind = .Char, r = r})
		if !controller_send_key_event(ctrl, ev) {
			all_handled = false
		}
	}
	return all_handled
}

@(private = "package")
send_key :: proc(ctrl: rawptr, k: engine.Key) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ev := make_key_event(k)
	return controller_send_key_event(ctrl, ev)
}

@(private = "file")
g_test_secure: bool
@(private = "file")
g_test_clock_ns: i64

@(private = "file")
test_secure_hook :: proc() -> bool {
	return g_test_secure
}

@(private = "file")
test_clock_hook :: proc() -> i64 {
	return g_test_clock_ns
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

@(test)
test_controller_selectors_and_menu :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	sel_ok, bad_sel := verify_controller_selectors()
	testing.expect(t, sel_ok)
	testing.expect_value(t, bad_sel, "")

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	testing.expect_value(t, controller_recognized_events(ctrl), NSEVENT_MASK_KEY_DOWN)
	controller_hide_palettes(ctrl)

	Settings_Log :: struct {
		calls:   int,
		last_id: Session_ID,
	}
	slog: Settings_Log
	runtime_table().on_open_settings = proc(user: rawptr, sid: Session_ID) {
		l := (^Settings_Log)(user)
		l.calls += 1
		l.last_id = sid
	}
	runtime_table().on_open_settings_user = &slog

	testing.expect(t, session_table_set_model_status(runtime_table(), .Ready, "genmai-90M"))

	menu_obj := controller_menu(ctrl)
	testing.expect(t, menu_obj != nil)
	n_items := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_obj), "numberOfItems")
	testing.expect(t, n_items >= 6)

	// Verify mode items, model state item, and commands built by gekko:native_menu.
	jp_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Mode_Japanese))
	rm_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Mode_Roman))
	model_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Model_Status))
	live_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Toggle_Live))
	commit_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Commit_Composition))
	settings_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Open_Settings))
	testing.expect(t, jp_item != nil && rm_item != nil && model_item != nil && live_item != nil && commit_item != nil && settings_item != nil)

	testing.expect_value(t, intrinsics.objc_send(NS.Integer, (^NS.Object)(jp_item), "state"), NS.Integer(1))
	testing.expect_value(t, intrinsics.objc_send(NS.Integer, (^NS.Object)(rm_item), "state"), NS.Integer(0))
	testing.expect(t, !intrinsics.objc_send(bool, (^NS.Object)(model_item), "isEnabled"))
	m_title_buf: [256]u8
	m_title, m_ok := copy_nsstring_utf8(intrinsics.objc_send(rawptr, (^NS.Object)(model_item), "title"), m_title_buf[:])
	testing.expect(t, m_ok)
	testing.expect_value(t, m_title, "モデル: genmai-90M（準備完了）")
	testing.expect(t, session_table_set_model_status(runtime_table(), .Missing, "genmai-90M"))
	menu_missing := controller_menu(ctrl)
	testing.expect(t, menu_missing != nil)
	ms_missing := intrinsics.objc_send(rawptr, (^NS.Object)(menu_missing), "itemWithTag:", NS.Integer(Menu_Tag.Model_Status))
	testing.expect(t, ms_missing != nil)
	mm_title, mm_ok := copy_nsstring_utf8(intrinsics.objc_send(rawptr, (^NS.Object)(ms_missing), "title"), m_title_buf[:])
	testing.expect(t, mm_ok)
	testing.expect_value(t, mm_title, "モデル: genmai-90M 未導入（辞書のみ）")
	// Check localized Japanese menu command titles as well.
	jp_title, jp_ok := copy_nsstring_utf8(intrinsics.objc_send(rawptr, (^NS.Object)(jp_item), "title"), m_title_buf[:])
	testing.expect(t, jp_ok)
	testing.expect_value(t, jp_title, TEXT_MENU_MODE_ROMAJI)
	rm_title, rm_ok := copy_nsstring_utf8(intrinsics.objc_send(rawptr, (^NS.Object)(rm_item), "title"), m_title_buf[:])
	testing.expect(t, rm_ok)
	testing.expect_value(t, rm_title, TEXT_MENU_MODE_ROMAN)
	live_title, live_ok := copy_nsstring_utf8(intrinsics.objc_send(rawptr, (^NS.Object)(live_item), "title"), m_title_buf[:])
	testing.expect(t, live_ok)
	testing.expect_value(t, live_title, TEXT_MENU_LIVE_CONVERSION)
	set_title, set_ok := copy_nsstring_utf8(intrinsics.objc_send(rawptr, (^NS.Object)(settings_item), "title"), m_title_buf[:])
	testing.expect(t, set_ok)
	testing.expect_value(t, set_title, TEXT_MENU_OPEN_SETTINGS)
	testing.expect(t, !intrinsics.objc_send(bool, (^NS.Object)(commit_item), "isEnabled"))
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(settings_item), "isEnabled"))

	entry, found := session_table_lookup(runtime_table(), id)
	testing.expect(t, found)
	testing.expect(t, entry.sess.comp.live)

	// Trigger Toggle_Live via menuAction: with the NSMenuItem directly.
	controller_menu_action(ctrl, live_item)
	testing.expect(t, !entry.sess.comp.live)
	controller_menu_action(ctrl, live_item)
	testing.expect(t, entry.sess.comp.live)

	// Trigger Toggle_Live via IMK's real NSDictionary sender keyed by kIMKCommandMenuItemName (L2).
	cmd_key := command_menu_item_key()
	testing.expect(t, cmd_key != nil)
	dict_cls := ObjC.objc_lookUpClass("NSDictionary")
	testing.expect(t, dict_cls != nil)
	cmd_dict := intrinsics.objc_send(
		rawptr,
		(^NS.Object)(dict_cls),
		"dictionaryWithObject:forKey:",
		(^NS.Object)(live_item),
		(^NS.Object)(cmd_key),
	)
	testing.expect(t, cmd_dict != nil)

	controller_menu_action(ctrl, cmd_dict)
	testing.expect(t, !entry.sess.comp.live)
	controller_menu_action(ctrl, cmd_dict)
	testing.expect(t, entry.sess.comp.live)

	// Trigger Settings... and Mode_Roman through NSMenu.performActionForItemAtIndex: (AppKit dispatch).
	settings_idx := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_obj), "indexOfItemWithTag:", NS.Integer(Menu_Tag.Open_Settings))
	testing.expect(t, settings_idx >= 0)
	intrinsics.objc_send(nil, (^NS.Object)(menu_obj), "performActionForItemAtIndex:", settings_idx)
	testing.expect_value(t, slog.calls, 1)
	testing.expect_value(t, slog.last_id, id)

	rm_idx := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_obj), "indexOfItemWithTag:", NS.Integer(Menu_Tag.Mode_Roman))
	testing.expect(t, rm_idx >= 0)
	intrinsics.objc_send(nil, (^NS.Object)(menu_obj), "performActionForItemAtIndex:", rm_idx)
	testing.expect(t, entry.input_mode == .Roman)

	// Switch back to Japanese mode via NSDictionary dispatch.
	jp_dict := intrinsics.objc_send(
		rawptr,
		(^NS.Object)(dict_cls),
		"dictionaryWithObject:forKey:",
		(^NS.Object)(jp_item),
		(^NS.Object)(cmd_key),
	)
	controller_menu_action(ctrl, jp_dict)
	testing.expect(t, entry.input_mode == .Romaji)

	// While composing, Commit Composition is enabled and commits the marked text.
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, fc.has_marked)
	menu_comp := controller_menu(ctrl)
	testing.expect(t, menu_comp != nil)
	commit_comp := intrinsics.objc_send(rawptr, (^NS.Object)(menu_comp), "itemWithTag:", NS.Integer(Menu_Tag.Commit_Composition))
	testing.expect(t, commit_comp != nil && intrinsics.objc_send(bool, (^NS.Object)(commit_comp), "isEnabled"))
	commit_idx := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_comp), "indexOfItemWithTag:", NS.Integer(Menu_Tag.Commit_Composition))
	intrinsics.objc_send(nil, (^NS.Object)(menu_comp), "performActionForItemAtIndex:", commit_idx)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "今日")

	// An NSDictionary missing kIMKCommandMenuItemName must be safely ignored.
	other_key := nsstring_autoreleased("OtherKey")
	empty_cmd_dict := intrinsics.objc_send(
		rawptr,
		(^NS.Object)(dict_cls),
		"dictionaryWithObject:forKey:",
		(^NS.Object)(live_item),
		(^NS.Object)(other_key),
	)
	testing.expect(t, empty_cmd_dict != nil)
	controller_menu_action(ctrl, empty_cmd_dict)
	testing.expect(t, entry.sess.comp.live)
}

@(test)
test_controller_dict_error_kana_fallback :: proc(t: ^testing.T) {
	eng, eerr := engine.init(dictfile.View{})
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	entry, found := session_table_lookup(runtime_table(), id)
	testing.expect(t, found)
	testing.expect(t, !entry.sess.comp.live)

	// Menu must name the dictionary problem at item 0, show model state, and disable Live Conversion (design 14).
	menu_obj := controller_menu(ctrl)
	testing.expect(t, menu_obj != nil)
	n_items := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_obj), "numberOfItems")
	testing.expect(t, n_items >= 8)

	status_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemAtIndex:", NS.Integer(0))
	testing.expect(t, status_item != nil)
	testing.expect_value(t, Menu_Tag(intrinsics.objc_send(NS.Integer, (^NS.Object)(status_item), "tag")), Menu_Tag.Dict_Status)
	testing.expect(t, !intrinsics.objc_send(bool, (^NS.Object)(status_item), "isEnabled"))
	title_ns := intrinsics.objc_send(rawptr, (^NS.Object)(status_item), "title")
	title_buf: [256]u8
	title_str, title_ok := copy_nsstring_utf8(title_ns, title_buf[:])
	testing.expect(t, title_ok)
	testing.expect_value(t, title_str, TEXT_MENU_DICT_UNAVAILABLE)

	live_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Toggle_Live))
	testing.expect(t, live_item != nil)
	testing.expect_value(t, Menu_Tag(intrinsics.objc_send(NS.Integer, (^NS.Object)(live_item), "tag")), Menu_Tag.Toggle_Live)
	testing.expect(t, !intrinsics.objc_send(bool, (^NS.Object)(live_item), "isEnabled"))
	testing.expect_value(t, intrinsics.objc_send(NS.Integer, (^NS.Object)(live_item), "state"), NS.Integer(0))

	// Attempting to toggle Live Conversion while dict_error=true must keep live disabled.
	dict_cls := ObjC.objc_lookUpClass("NSDictionary")
	cmd_dict := intrinsics.objc_send(
		rawptr,
		(^NS.Object)(dict_cls),
		"dictionaryWithObject:forKey:",
		(^NS.Object)(live_item),
		(^NS.Object)(command_menu_item_key()),
	)
	controller_menu_action(ctrl, cmd_dict)
	testing.expect(t, !entry.sess.comp.live)

	// Type multi-character romaji (crossing the 2-kana classic request threshold), press Space twice, and commit.
	testing.expect(t, send_ascii_string(ctrl, "kyouhaiitenkidesu."))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "きょうはいいてんきです。")

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "きょうはいいてんきです。")

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "きょうはいいてんきです。")

	// In Choose mode, a single Enter closes the list and commits the composition in one step.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "きょうはいいてんきです。")

	// Verify syllabic n, doubled consonant, tch, and final-n flush commit as kana.
	testing.expect(t, send_ascii_string(ctrl, "konbu,gakkou,matcha,hon"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "きょうはいいてんきです。こんぶ、がっこう、まっちゃ、ほん")
	testing.expect_value(t, runtime_table().total_path_ok_failures, u64(0))
}

@(test)
test_controller_session_lifecycle_and_main_queue :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc1: Fake_Client
	testing.expect(t, fake_client_init(&fc1, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc1)
	c1 := fake_client_table(&fc1)

	ctrl1 := create_controller_for_test()
	testing.expect(t, ctrl1 != nil)
	id1 := controller_session_id(ctrl1)
	testing.expect(t, id1 != 0)
	testing.expect(t, session_set_client_override(runtime_table(), id1, &c1))

	// Repeated activateServer: keeps the exact same session id and does not add entries.
	controller_activate(ctrl1)
	testing.expect_value(t, controller_session_id(ctrl1), id1)
	controller_activate(ctrl1)
	controller_activate(ctrl1)
	testing.expect_value(t, controller_session_id(ctrl1), id1)
	testing.expect_value(t, len(runtime_table().entries), 1)

	// Main-queue callback sees active session client.
	Callback_Probe :: struct {
		id:    Session_ID,
		ran:   bool,
		found: bool,
	}
	probe_fn :: proc "c" (raw: rawptr) {
		context = runtime.default_context()
		p := (^Callback_Probe)(raw)
		_, ok := lookup_session_client(p.id)
		p.found = ok
		p.ran = true
	}

	p_live := Callback_Probe{id = id1}
	dispatch_main_async(&p_live, probe_fn)
	pump_main_runloop(0.02)
	testing.expect(t, p_live.ran)
	testing.expect(t, p_live.found)

	// Enqueue callback, then close controller BEFORE main queue runs -> finds no client.
	p_closed := Callback_Probe{id = id1}
	dispatch_main_async(&p_closed, probe_fn)
	controller_will_close(ctrl1)
	testing.expect_value(t, len(runtime_table().entries), 0)
	pump_main_runloop(0.02)
	testing.expect(t, p_closed.ran)
	testing.expect(t, !p_closed.found)

	// Unknown/closed session passes keys through safely.
	testing.expect(t, !send_ascii_string(ctrl1, "a"))

	// Releasing after inputControllerWillClose is harmless (dealloc runs second).
	release_controller(ctrl1)
	testing.expect_value(t, len(runtime_table().entries), 0)

	// Second controller released directly (without inputControllerWillClose) removes itself in dealloc.
	ctrl2 := create_controller_for_test()
	testing.expect(t, ctrl2 != nil)
	id2 := controller_session_id(ctrl2)
	testing.expect(t, id2 != 0 && id2 != id1)
	testing.expect(t, session_set_client_override(runtime_table(), id2, &c1))
	controller_activate(ctrl2)

	p_dealloc := Callback_Probe{id = id2}
	dispatch_main_async(&p_dealloc, probe_fn)
	release_controller(ctrl2)
	testing.expect_value(t, len(runtime_table().entries), 0)
	pump_main_runloop(0.02)
	testing.expect(t, p_dealloc.ran)
	testing.expect(t, !p_dealloc.found)
}

@(test)
test_controller_scenarios_undo_secure_focus_two_sessions_and_office :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	runtime_table().is_secure_input = test_secure_hook
	runtime_table().now_mono_ns = test_clock_hook
	g_test_secure = false
	g_test_clock_ns = 1_000_000_000

	// 1. Live typing + context read once at start + Enter + Undo + re-commit.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前置", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyouhaiitenki"))
		entry, _ := session_table_lookup(runtime_table(), id)
		// Context must be read exactly ONCE at composition start, never while marked text exists.
		testing.expect_value(t, entry.context_read_calls, 1)
		testing.expect_value(t, entry.ctx_left, "前置")
		testing.expect(t, fc.has_marked)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前置今日はいい天気")

		// Undo restores the commit into marked text.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Undo}))
		testing.expect(t, fc.has_marked)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前置今日はいい天気")

		// 60 s expiry clears undo: Control+Backspace after 61 s passes through.
		g_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Undo}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前置今日はいい天気")
	}

	// 2. Undo rejected when client has no document access, ignores replacementRange, or text changed.
	for mode_idx in 0 ..< 3 {
		cfg := Fake_Client_Config{bundle_id = "com.apple.TextEdit"}
		if mode_idx == 0 do cfg.no_document_access = true
		if mode_idx == 1 do cfg.ignore_replacement_range = true

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", cfg))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "今日")

		if mode_idx == 2 {
			// External edit changes committed text before Undo.
			testing.expect(t, fake_client_replace_external_bytes(&fc, 0, u32(len("今日")), "明日"))
		}

		_ = send_key(ctrl, engine.Key{kind = .Undo})
		testing.expect(t, !fc.has_marked)
		expected := "明日" if mode_idx == 2 else "今日"
		testing.expect_value(t, fake_client_text(&fc), expected)
	}

	// 3. Secure input: reads no context, passes keys through, and commits active composition on transition.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "secret_left", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		g_test_secure = true
		testing.expect(t, !send_ascii_string(ctrl, "kyou"))
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.context_read_calls, 0)
		testing.expect_value(t, fc.selected_range_calls, 0)
		testing.expect_value(t, fc.string_from_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "secret_left")

		// Start composing when secure is off, then enable secure mid-composition -> text committed, not lost.
		g_test_secure = false
		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, fc.has_marked)
		g_test_secure = true
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "secret_left今日")
		g_test_secure = false
	}

	// 4. Focus loss while composing inserts displayed text (never dropped) and clears undo.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyouhaii"))
		testing.expect(t, fc.has_marked)
		controller_deactivate(ctrl)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日はいい")

		// Reactivating keeps session id, undo is cleared.
		controller_activate(ctrl)
		testing.expect_value(t, controller_session_id(ctrl), id)
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Undo}))
	}

	// 5. Two concurrent sessions with separate controllers and separate Fake_Clients.
	{
		fc_a, fc_b: Fake_Client
		testing.expect(t, fake_client_init(&fc_a, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_a)
		testing.expect(t, fake_client_init(&fc_b, "", Fake_Client_Config{bundle_id = "com.apple.Notes"}))
		defer fake_client_destroy(&fc_b)
		c_a := fake_client_table(&fc_a)
		c_b := fake_client_table(&fc_b)

		ctrl_a := create_controller_for_test()
		defer release_controller(ctrl_a)
		ctrl_b := create_controller_for_test()
		defer release_controller(ctrl_b)

		id_a := controller_session_id(ctrl_a)
		id_b := controller_session_id(ctrl_b)
		testing.expect(t, id_a != 0 && id_b != 0 && id_a != id_b)
		testing.expect(t, session_set_client_override(runtime_table(), id_a, &c_a))
		testing.expect(t, session_set_client_override(runtime_table(), id_b, &c_b))

		controller_activate(ctrl_a)
		testing.expect(t, send_ascii_string(ctrl_a, "kyou"))
		controller_deactivate(ctrl_a) // focus switch commits session A
		testing.expect_value(t, fake_client_text(&fc_a), "今日")

		controller_activate(ctrl_b)
		testing.expect(t, send_ascii_string(ctrl_b, "ashitahaame."))
		testing.expect(t, send_key(ctrl_b, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_b), "明日は雨。")
		testing.expect_value(t, fake_client_text(&fc_a), "今日")
	}

	// 6. Microsoft Word, Excel and PowerPoint: selectedRange is NEVER called, even at composition start.
	for bid in ([3]string{"com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint"}) {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "prefix", Fake_Client_Config{bundle_id = bid}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		_ = send_key(ctrl, engine.Key{kind = .Undo})

		testing.expect_value(t, fc.selected_range_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "prefix今日")
	}

	// 7. Shorter range, range past end (clamped & throwing), unwritten actualRange, and surrogate pairs at both limits.
	{
		// Place emoji right across BOTH default (80-UTF-16-unit) context limits (L1):
		//   left_side:  "a" [0,1) + "😀" [1,3) + 79*'a' [3,82) -> cursor at 82, cursor-80 = 2 splits "😀"!
		//   right_side: 79*'c' [82,161) + "😀" [161,163) + "z" [163,164) -> cursor+80 = 162 splits "😀"!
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

		configs := [?]Fake_Client_Config{
			{bundle_id = "com.apple.TextEdit", shorter_range_limit = 5, shorter_keep_tail = true},
			{bundle_id = "com.apple.TextEdit", throw_past_end = false},
			{bundle_id = "com.apple.TextEdit", throw_past_end = true},
			{bundle_id = "com.apple.TextEdit", unwritten_actual_range = true},
			{bundle_id = "com.apple.TextEdit", surrogate_mode = .Expand},
			{bundle_id = "com.apple.TextEdit", surrogate_mode = .Shrink},
			{bundle_id = "com.apple.TextEdit", surrogate_mode = .Broken_Half},
		}

		for cfg, ci in configs {
			fc: Fake_Client
			init_str := "短文" if (ci == 1 || ci == 2) else doc_init
			testing.expect(t, fake_client_init(&fc, init_str, cfg))
			defer fake_client_destroy(&fc)
			if ci != 1 && ci != 2 {
				fake_client_set_cursor_byte(&fc, u32(len(left_side)))
			}
			c := fake_client_table(&fc)

			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)

			testing.expect(t, send_ascii_string(ctrl, "kyou"))
			entry, efound := session_table_lookup(runtime_table(), id)
			testing.expect(t, efound)
			testing.expect(t, utf8.valid_string(entry.ctx_left))
			testing.expect(t, utf8.valid_string(entry.ctx_right))
			if ci == 4 {
				testing.expect_value(t, entry.ctx_left, want_expand_left)
				testing.expect_value(t, entry.ctx_right, want_expand_right)
			} else if ci == 5 || ci == 6 {
				testing.expect_value(t, entry.ctx_left, rep_a)
				testing.expect_value(t, entry.ctx_right, rep_c)
			}

			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect(t, !fc.has_marked)

			expected_doc: string
			if ci == 1 || ci == 2 {
				expected_doc = "短文今日"
				testing.expect_value(t, fake_client_text(&fc), expected_doc)
			} else {
				exp := strings.concatenate({left_side, "今日", right_side})
				defer delete(exp)
				testing.expect_value(t, fake_client_text(&fc), exp)
			}
		}
	}

	// 8. Roman mode switch commits active composition and passes subsequent keys through; Cmd+key commits and passes.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		// Cmd+C commits active composition and passes through.
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Pass_Mod, mods = {.Command}}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日")

		// Start new composition then switch to Roman mode -> commits first, then passes keys through.
		testing.expect(t, send_ascii_string(ctrl, "ame"))
		controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Roman")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日雨")
		testing.expect(t, !send_ascii_string(ctrl, "abc"))

		// Switch back to Japanese mode.
		controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Japanese")
		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		controller_commit(ctrl)
		testing.expect_value(t, fake_client_text(&fc), "今日雨今日")
	}

	testing.expect_value(t, runtime_table().total_path_ok_failures, u64(0))
}

// P1: Failed client insertion must never lose composition text, must never offer undo before
// confirmation, must never blindly repeat an unknown insertion, and must never write into
// another client or under secure input.
@(test)
test_controller_commit_safety_all_triggers_and_failure_modes :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	runtime_table().is_secure_input = test_secure_hook
	runtime_table().now_mono_ns = test_clock_hook
	g_test_secure = false
	g_test_clock_ns = 1_000_000_000

	// 1. Return fails once (pre-mutation): typing あ, Return, い gives あい exactly once,
	//    and undo is NOT offered before confirmation.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")

		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		testing.expect_value(t, entry.sess.comp.undo, u16(0))
		testing.expect(t, !entry.undo_available)
		testing.expect(t, fc.has_marked)
		// Pressing Undo while insertion is unconfirmed must NOT undo or confirm-and-undo.
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Undo}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))

		// Typing い retries あ (now succeeds) and marks い -> あい exactly once!
		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, fc.has_marked)

		// Final Return confirms い -> あい unmarked, undo now offered.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, !fc.has_marked)
		testing.expect(t, entry.undo_available)
	}

	// 2. commitComposition: fails once (pre-mutation): あ, commitComposition:, い -> あい exactly once.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 1
		controller_commit(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		testing.expect(t, !entry.undo_available)

		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, !fc.has_marked)
	}

	// 3. Mode change fails once (pre-mutation):
	//    (a) switch to Roman (fails), switch back to Japanese, type い -> あい once;
	//    (b) switch to Roman (fails), type key in Roman mode -> flushes あ before pass-through!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 1
		controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Roman")
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))

		// Switch back to Japanese mode -> retries あ (succeeds), then type い.
		controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Japanese")
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)

		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, !fc.has_marked)

		// Subcase (b): fail on switch to Roman, then type in Roman mode -> flushes pending before passing through.
		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 1
		controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Roman")
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'い'}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, !fc.has_marked)
		// Client receives the passed-through 'い' right after committed 'あ'.
		testing.expect(t, c.insert_text(c.data, "い", NOT_FOUND_RANGE))
		testing.expect_value(t, fake_client_text(&fc), "あいあい")
	}

	// 4. Focus loss (deactivateServer:) fails once (pre-mutation):
	//    (a) refocus SAME client, type い -> あい exactly once;
	//    (b) refocus DIFFERENT client -> NOTHING from client A is written into client B!
	{
		fc_a, fc_b: Fake_Client
		testing.expect(t, fake_client_init(&fc_a, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_a)
		testing.expect(t, fake_client_init(&fc_b, "", Fake_Client_Config{bundle_id = "com.apple.Notes"}))
		defer fake_client_destroy(&fc_b)
		c_a := fake_client_table(&fc_a)
		c_b := fake_client_table(&fc_b)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c_a))
		controller_activate(ctrl)

		// Subcase (a): same client refocuses after failed focus loss.
		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc_a.config.throw_on_insert_count = 1
		controller_deactivate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		testing.expect(t, fc_a.has_marked)

		controller_activate(ctrl)
		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_a), "あい")
		testing.expect(t, !fc_a.has_marked)

		// Subcase (b): different client B receives focus after client A's focus-loss insert failed.
		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc_a.config.throw_on_insert_count = 1
		controller_deactivate(ctrl)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))

		// Switch target client to B; typing い into B must NEVER write A's "あ" into B.
		testing.expect(t, session_set_client_override(runtime_table(), id, &c_b))
		controller_activate(ctrl)
		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_b), "い")
		testing.expect(t, !fc_b.has_marked)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
	}

	// 5a. Live-mode prefix commit at the length limit (>40 kana with settled segments) fails once (pre-mutation),
	//     leaving BOTH pending_insert > 0 and reading > 0; then typing い gives all characters once!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		entry, _ := session_table_lookup(runtime_table(), id)
		// Type 10x "kyouha" (40 kana = 10x "今日は") -> stays at 40 kana with settled prefix.
		for _ in 0 ..< 10 {
			testing.expect(t, send_ascii_string(ctrl, "kyouha"))
		}
		testing.expect_value(t, entry.sess.comp.reading, u16(40))
		testing.expect(t, entry.sess.comp.settled > 0)

		// 41st kana ('a' -> 'あ') triggers settled prefix commit at the 40-kana cap; fail insert_text once.
		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		testing.expect(t, entry.sess.comp.reading > 0)
		testing.expect_value(t, entry.sess.comp.pending_insert + entry.sess.comp.reading, u16(41))
		testing.expect(t, fc.has_marked)
		want_prefix := strings.repeat("今日は", 10)
		defer delete(want_prefix)
		want_41 := strings.concatenate({want_prefix, "あ"})
		defer delete(want_41)
		testing.expect_value(t, fake_client_text(&fc), want_41)

		// Next key 'i' ('い'): retries prefix commit (succeeds), then appends 'い' to remaining composition.
		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		want_42 := strings.concatenate({want_prefix, "あい"})
		defer delete(want_42)
		testing.expect_value(t, fake_client_text(&fc), want_42)
		testing.expect(t, !fc.has_marked)
	}

	// 5b. Classic-mode cap trim at 48 kana (single raw segment -> pending_insert == 48, reading == 0)
	//     fails once (pre-mutation), keeps all 48 kana intact on screen, then typing い gives 48あ + い once!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		entry, _ := session_table_lookup(runtime_table(), id)
		session_toggle_live(runtime_table(), id, &c)
		testing.expect(t, !entry.sess.comp.live)

		for _ in 0 ..< 47 {
			testing.expect(t, send_ascii_string(ctrl, "a"))
		}
		testing.expect_value(t, entry.sess.comp.reading, u16(47))

		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(48))
		testing.expect_value(t, entry.sess.comp.reading, u16(0))
		want_48 := strings.repeat("あ", 48)
		defer delete(want_48)
		testing.expect_value(t, fake_client_text(&fc), want_48)

		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		want_49 := strings.concatenate({want_48, "い"})
		defer delete(want_49)
		testing.expect_value(t, fake_client_text(&fc), want_49)
		testing.expect(t, !fc.has_marked)
	}

	// 6. Failure AFTER document mutation (post-mutation exception):
	//    (a) with document access -> detected as Confirmed, undo offered, typing い gives あい once (no doubling);
	//    (b) without document access -> detected as Unknown, never retried blindly, undo NOT offered, typing い gives あい once.
	for no_doc in ([2]bool{false, true}) {
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"",
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", no_document_access = no_doc},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_after_insert_count = 1
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, entry.undo_available, !no_doc)
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)

		inserts_before_i := fc.insert_text_calls
		testing.expect(t, send_ascii_string(ctrl, "i"))
		// Must NOT have retried insert_text for あ!
		testing.expect_value(t, fc.insert_text_calls, inserts_before_i)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, !fc.has_marked)
	}

	// 7. Unknown failure (no document access + markedRange throws + insert throws):
	//    never retried blindly, undo NOT offered.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"",
				Fake_Client_Config{
					bundle_id             = "com.apple.TextEdit",
					no_document_access    = true,
					throw_on_marked_range = true,
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, !entry.undo_available)
		inserts_after_enter := fc.insert_text_calls

		testing.expect(t, send_ascii_string(ctrl, "i"))
		// Must NOT blindly retry the unknown insertion!
		testing.expect_value(t, fc.insert_text_calls, inserts_after_enter)
	}

	// 8. Secure input entered while a failed pending commit exists: NOTHING is written under secure input.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, _ := session_table_lookup(runtime_table(), id)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		inserts_before_secure := fc.insert_text_calls
		marks_before_secure := fc.set_marked_calls

		g_test_secure = true
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'x'}))
		testing.expect_value(t, fc.insert_text_calls, inserts_before_secure)
		testing.expect_value(t, fc.set_marked_calls, marks_before_secure)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		g_test_secure = false
	}

	// 9. Persistent pre-mutation failure (fails twice in a row, then recovers):
	//    あ, Return (fail #1), い (pre-key retry fail #2, no double-retry in apply_step_to_client),
	//    Return (pre-key retry succeeds #3 for あ, Enter commits #4 for い) -> あい once!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 2
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		testing.expect_value(t, fc.insert_text_calls, 1)

		testing.expect(t, send_ascii_string(ctrl, "i"))
		// H2 regression: exactly one retry per key event (call #2 failed), so あ stays pending and
		// combined pending + marked ("あい") remains visible on screen.
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		testing.expect_value(t, entry.sess.comp.reading, u16(1))
		testing.expect_value(t, fc.insert_text_calls, 2)
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, fc.has_marked)

		// Now insert_text succeeds: Return flushes pending あ (#3) AND commits active い (#4) -> あい once!
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, fc.insert_text_calls, 4)
		testing.expect_value(t, fake_client_text(&fc), "あい")
		testing.expect(t, !fc.has_marked)
		testing.expect(t, entry.undo_available)
	}

	testing.expect_value(t, runtime_table().total_path_ok_failures, u64(0))
}

// H1, H2, H3, M1 regressions for staged commits, panel callbacks, Roman mode recovery, and secure input.
@(test)
test_controller_commit_safety_h1_h2_h3_m1_regressions :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.is_secure_input = test_secure_hook
	st.now_mono_ns = test_clock_hook
	g_test_secure = false
	g_test_clock_ns = 1_000_000_000

	want_prefix := strings.repeat("今日は", 10)
	defer delete(want_prefix)
	want_41_n := strings.concatenate({want_prefix, "ん"})
	defer delete(want_41_n)
	want_41_a := strings.concatenate({want_prefix, "あ"})
	defer delete(want_41_a)

	// H1: 40 settled kana + pending 'n' followed by Enter, commitComposition:, deactivateServer:,
	//     Roman mode switch, and entering secure input must commit all 41 kana atomically.
	for trigger in 0 ..< 5 {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)

		for _ in 0 ..< 10 {
			testing.expect(t, send_ascii_string(ctrl, "kyouha"))
		}
		testing.expect_value(t, entry.sess.comp.reading, u16(40))
		testing.expect(t, entry.sess.comp.settled > 0)
		testing.expect(t, send_ascii_string(ctrl, "n"))
		testing.expect_value(t, entry.sess.kana_state.pending_len, u8(1))

		switch trigger {
		case 0: // Enter
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		case 1: // commitComposition:
			controller_commit(ctrl)
		case 2: // deactivateServer:
			controller_deactivate(ctrl)
		case 3: // Roman mode switch
			controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Roman")
			testing.expect(t, entry.input_mode == .Roman)
			testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'x'}))
		case 4: // Entering secure input
			g_test_secure = true
			testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'x'}))
			g_test_secure = false
		}

		testing.expect_value(t, fake_client_text(&fc), want_41_n)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, entry.sess.comp.reading, u16(0))
		testing.expect_value(t, entry.sess.kana_state.pending_len, u8(0))
	}

	// H2: Panel hover and click while pending_insert > 0 neither trigger insert_text on the same client
	//     nor write anything into a different client.
	{
		fc_a, fc_b: Fake_Client
		testing.expect(t, fake_client_init(&fc_a, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_a)
		fc_a.window_level = 20
		fc_a.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
		testing.expect(t, fake_client_init(&fc_b, "", Fake_Client_Config{bundle_id = "com.apple.Notes"}))
		defer fake_client_destroy(&fc_b)
		c_a := fake_client_table(&fc_a)
		c_b := fake_client_table(&fc_b)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c_a))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		p := runtime_panel()

		for _ in 0 ..< 10 {
			testing.expect(t, send_ascii_string(ctrl, "kyouha"))
		}
		// Keep insert_text failing across typing "hashi" and opening Choose with Space so pending_insert > 0 stays active.
		fc_a.config.throw_on_insert_count = 20
		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		testing.expect(t, entry.sess.comp.reading > 0)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, panel.is_open(p))
		testing.expect(t, entry.sess.comp.pending_insert > 0)

		lay := panel.current_layout(p)
		testing.expect(t, lay.visible_count >= 2)
		row1_x := f64(lay.row_rects[1].left) + f64(lay.row_rects[1].width) * 0.5
		row1_y := f64(lay.row_rects[1].top) + f64(lay.row_rects[1].height) * 0.5

		// Same client hover must NOT call insert_text and must preserve combined pending + preview marked text.
		inserts_before_hover := fc_a.insert_text_calls
		testing.expect(t, controller_hover_panel(ctrl, row1_x, row1_y))
		testing.expect_value(t, fc_a.insert_text_calls, inserts_before_hover)
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		pending_surf_a, _, _ := engine.session_pending_commit(&entry.sess)
		testing.expect(t, strings.has_prefix(fake_client_text(&fc_a), pending_surf_a))

		// Different client hover (on a different row so on_hover fires) and click must NOT write anything
		// (neither insert_text nor set_marked_text) to client B.
		row0_x := f64(lay.row_rects[0].left) + f64(lay.row_rects[0].width) * 0.5
		row0_y := f64(lay.row_rects[0].top) + f64(lay.row_rects[0].height) * 0.5
		testing.expect(t, session_set_client_override(st, id, &c_b))
		_ = controller_hover_panel(ctrl, row0_x, row0_y)
		testing.expect_value(t, fc_b.insert_text_calls, 0)
		testing.expect_value(t, fc_b.set_marked_calls, 0)
		testing.expect_value(t, fake_client_text(&fc_b), "")
		testing.expect(t, !panel.is_open(p))

		// Re-open panel on client A while pending_insert > 0; click on client B must also do zero writes to B.
		testing.expect(t, session_set_client_override(st, id, &c_a))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, panel.is_open(p))
		lay2 := panel.current_layout(p)
		row1_x2 := f64(lay2.row_rects[1].left) + f64(lay2.row_rects[1].width) * 0.5
		row1_y2 := f64(lay2.row_rects[1].top) + f64(lay2.row_rects[1].height) * 0.5
		testing.expect(t, session_set_client_override(st, id, &c_b))
		_ = controller_click_panel(ctrl, row1_x2, row1_y2)
		testing.expect_value(t, fc_b.insert_text_calls, 0)
		testing.expect_value(t, fc_b.set_marked_calls, 0)
		testing.expect_value(t, fake_client_text(&fc_b), "")
		testing.expect(t, !panel.is_open(p))

		// Re-open panel on client A and click on client A: must NOT call insert_text while choosing.
		testing.expect(t, session_set_client_override(st, id, &c_a))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, panel.is_open(p))
		lay3 := panel.current_layout(p)
		row1_x3 := f64(lay3.row_rects[1].left) + f64(lay3.row_rects[1].width) * 0.5
		row1_y3 := f64(lay3.row_rects[1].top) + f64(lay3.row_rects[1].height) * 0.5
		inserts_before_click := fc_a.insert_text_calls
		testing.expect(t, controller_click_panel(ctrl, row1_x3, row1_y3))
		testing.expect_value(t, fc_a.insert_text_calls, inserts_before_click)
		testing.expect(t, !panel.is_open(p))
		testing.expect(t, entry.sess.comp.pending_insert > 0)

		// Recover client A and commit cleanly.
		fc_a.config.throw_on_insert_count = 0
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc_a.has_marked)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, entry.sess.comp.reading, u16(0))
	}

	// H3: Failed 40-kana prefix commit followed by Roman mode switch (retry fails again) and
	//     Roman keystrokes must commit BOTH the pending prefix and the active tail with zero lost chars.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)

		for _ in 0 ..< 10 {
			testing.expect(t, send_ascii_string(ctrl, "kyouha"))
		}
		// Fail #1 on 41st kana cap trim, fail #2 on Roman mode switch retry, fail #3 on first Roman keystroke.
		fc.config.throw_on_insert_count = 3
		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		testing.expect(t, entry.sess.comp.reading > 0)
		testing.expect_value(t, fake_client_text(&fc), want_41_a)
		testing.expect(t, fc.has_marked)

		controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Roman")
		testing.expect(t, entry.input_mode == .Roman)
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		testing.expect(t, entry.sess.comp.reading > 0)
		testing.expect_value(t, fake_client_text(&fc), want_41_a)

		// First Roman keystroke still fails retry (#3): combined marked text stays intact.
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'x'}))
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		testing.expect(t, entry.sess.comp.reading > 0)
		testing.expect_value(t, fake_client_text(&fc), want_41_a)
		testing.expect(t, fc.has_marked)

		// Next Roman keystroke succeeds: flushes pending prefix AND commits remaining active tail!
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'y'}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, entry.sess.comp.reading, u16(0))
		testing.expect(t, entry.sess.comp.mode == .Empty)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), want_41_a)
	}

	// M1: controller_commit, controller_set_mode, session_toggle_live, and panel callbacks
	//     perform ZERO client writes when g_test_secure = true with a pending commit.
	for action in 0 ..< 5 {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.window_level = 20
		fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		p := runtime_panel()

		if action < 3 {
			// Stage a failed pending commit on 'a' + Return.
			testing.expect(t, send_ascii_string(ctrl, "a"))
			fc.config.throw_on_insert_count = 1
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, entry.sess.comp.pending_insert, u16(1))
		} else {
			// Stage a failed pending prefix commit + open Choose panel for hover/click under secure input.
			for _ in 0 ..< 10 {
				testing.expect(t, send_ascii_string(ctrl, "kyouha"))
			}
			fc.config.throw_on_insert_count = 20
			testing.expect(t, send_ascii_string(ctrl, "hashi"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
			testing.expect(t, panel.is_open(p))
			testing.expect(t, entry.sess.comp.pending_insert > 0)
			fc.config.throw_on_insert_count = 0
		}

		inserts_before := fc.insert_text_calls
		marks_before := fc.set_marked_calls
		g_test_secure = true

		switch action {
		case 0:
			controller_commit(ctrl)
		case 1:
			controller_set_mode(ctrl, "dev.tacogips.inputmethod.konbu.Roman")
		case 2:
			session_toggle_live(st, id, &c)
		case 3:
			lay := panel.current_layout(p)
			hx := f64(lay.row_rects[1].left) + f64(lay.row_rects[1].width) * 0.5
			hy := f64(lay.row_rects[1].top) + f64(lay.row_rects[1].height) * 0.5
			_ = controller_hover_panel(ctrl, hx, hy)
		case 4:
			lay := panel.current_layout(p)
			cx := f64(lay.row_rects[1].left) + f64(lay.row_rects[1].width) * 0.5
			cy := f64(lay.row_rects[1].top) + f64(lay.row_rects[1].height) * 0.5
			_ = controller_click_panel(ctrl, cx, cy)
		}

		g_test_secure = false
		testing.expect_value(t, fc.insert_text_calls, inserts_before)
		testing.expect_value(t, fc.set_marked_calls, marks_before)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, entry.sess.comp.secure)
		testing.expect(t, entry.pending_client_data == nil)
		testing.expect(t, !panel.is_open(p))
	}

	testing.expect_value(t, st.total_path_ok_failures, u64(0))
}

// H1 regression: failed 40-kana prefix commit + active tail on Client A followed by switching
// to Client B must never write set_marked_text("") or insert_text into Client B on pass-through
// keys (preserving Client B's selected text), must clear Client A's cached context even when
// deactivateServer: did not run, and must freshly read Client B's surrounding context on typing.
@(test)
test_controller_cross_client_pending_tail_reset_and_context :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.is_secure_input = test_secure_hook
	st.now_mono_ns = test_clock_hook
	g_test_secure = false
	g_test_clock_ns = 1_000_000_000

	// 1. Pass-through keys on Client B (with selected text) after failed 40-kana prefix commit + active tail
	//    on Client A, tested both with failed deactivateServer: retry and without deactivateServer:.
	pass_keys := [?]engine.Key{
		{kind = .Pass_Mod, mods = {.Command}},    // Cmd+C
		{kind = .Escape},                         // Escape
		{kind = .Backspace, mods = {.Control}},   // Control+Backspace
		{kind = .Backspace},                      // Backspace
		{kind = .Enter},                          // Enter
		{kind = .Space},                          // Space
		{kind = .Left},                           // Arrow
	}
	for with_deactivate in ([2]bool{true, false}) {
		for key in pass_keys {
			fc_a, fc_b: Fake_Client
			testing.expect(t, fake_client_init(&fc_a, "Ａ前", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc_a)
			testing.expect(t, fake_client_init(&fc_b, "選択中", Fake_Client_Config{bundle_id = "com.apple.Notes"}))
			defer fake_client_destroy(&fc_b)
			fc_b.sel_start_u16 = 0
			fc_b.sel_len_u16 = 3
			c_a := fake_client_table(&fc_a)
			c_b := fake_client_table(&fc_b)

			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(st, id, &c_a))
			controller_activate(ctrl)
			entry, _ := session_table_lookup(st, id)

			for _ in 0 ..< 10 {
				testing.expect(t, send_ascii_string(ctrl, "kyouha"))
			}
			testing.expect_value(t, entry.sess.comp.reading, u16(40))
			testing.expect(t, entry.has_context)
			testing.expect_value(t, entry.ctx_left, "Ａ前")

			// Fail prefix commit on 41st kana ('a'); if testing deactivateServer:, also fail its retry.
			fc_a.config.throw_on_insert_count = 2 if with_deactivate else 1
			testing.expect(t, send_ascii_string(ctrl, "a"))
			testing.expect(t, entry.sess.comp.pending_insert > 0)
			testing.expect(t, entry.sess.comp.reading > 0)

			if with_deactivate {
				controller_deactivate(ctrl)
				testing.expect(t, entry.sess.comp.pending_insert > 0)
				testing.expect(t, entry.sess.comp.reading > 0)
			}

			// Switch to Client B with selected text "選択中" ({0, 3}).
			testing.expect(t, session_set_client_override(st, id, &c_b))
			if with_deactivate {
				controller_activate(ctrl)
			}

			testing.expect(t, !send_key(ctrl, key))
			testing.expect_value(t, fc_b.insert_text_calls, 0)
			testing.expect_value(t, fc_b.set_marked_calls, 0)
			testing.expect_value(t, fake_client_text(&fc_b), "選択中")
			testing.expect_value(t, fc_b.sel_start_u16, u32(0))
			testing.expect_value(t, fc_b.sel_len_u16, u32(3))
			testing.expect(t, !fc_b.has_marked)
			testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
			testing.expect_value(t, entry.sess.comp.reading, u16(0))
			testing.expect(t, entry.sess.comp.mode == .Empty)
			testing.expect(t, !entry.has_context)
			testing.expect_value(t, entry.ctx_left, "")
			testing.expect_value(t, entry.ctx_right, "")
		}
	}

	// 2. Typing 'i' in Client B after failed 40-kana prefix commit + active tail on Client A:
	//    (a) Client B empty (after failed deactivateServer:) -> Client B text is "い" and context freshly read;
	//    (b) Client B with surrounding text "Ｂ前｜後" (without deactivateServer:) -> Client A's cached "Ａ前"
	//        is discarded, Client B's context ("Ｂ前", "｜後") is freshly read, and only "い" is inserted.
	for with_deactivate in ([2]bool{true, false}) {
		fc_a, fc_b: Fake_Client
		testing.expect(t, fake_client_init(&fc_a, "Ａ前", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_a)
		initial_b := "" if with_deactivate else "Ｂ前｜後"
		testing.expect(t, fake_client_init(&fc_b, initial_b, Fake_Client_Config{bundle_id = "com.apple.Notes"}))
		defer fake_client_destroy(&fc_b)
		if !with_deactivate {
			fc_b.sel_start_u16 = 2 // between "Ｂ前" and "｜後"
			fc_b.sel_len_u16 = 0
		}
		c_a := fake_client_table(&fc_a)
		c_b := fake_client_table(&fc_b)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c_a))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)

		for _ in 0 ..< 10 {
			testing.expect(t, send_ascii_string(ctrl, "kyouha"))
		}
		testing.expect_value(t, entry.sess.comp.reading, u16(40))
		testing.expect(t, entry.has_context)
		testing.expect_value(t, entry.ctx_left, "Ａ前")

		fc_a.config.throw_on_insert_count = 2 if with_deactivate else 1
		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect(t, entry.sess.comp.pending_insert > 0)
		testing.expect(t, entry.sess.comp.reading > 0)

		if with_deactivate {
			controller_deactivate(ctrl)
			testing.expect(t, entry.sess.comp.pending_insert > 0)
			testing.expect(t, entry.sess.comp.reading > 0)
		}

		testing.expect(t, session_set_client_override(st, id, &c_b))
		if with_deactivate {
			controller_activate(ctrl)
		}

		ctx_reads_before := entry.context_read_calls
		testing.expect(t, send_ascii_string(ctrl, "i"))
		testing.expect_value(t, entry.context_read_calls, ctx_reads_before + 1)
		testing.expect(t, entry.has_context)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, fc_b.insert_text_calls, 0)
		testing.expect(t, fc_b.has_marked)
		if with_deactivate {
			testing.expect_value(t, entry.ctx_left, "")
			testing.expect_value(t, entry.ctx_right, "")
			testing.expect_value(t, fake_client_text(&fc_b), "い")
		} else {
			testing.expect_value(t, entry.ctx_left, "Ｂ前")
			testing.expect_value(t, entry.ctx_right, "｜後")
			testing.expect_value(t, fake_client_text(&fc_b), "Ｂ前い｜後")
		}

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc_b.has_marked)
		testing.expect_value(t, fc_b.insert_text_calls, 1)
		if with_deactivate {
			testing.expect_value(t, fake_client_text(&fc_b), "い")
		} else {
			testing.expect_value(t, fake_client_text(&fc_b), "Ｂ前い｜後")
		}
	}

	testing.expect_value(t, st.total_path_ok_failures, u64(0))
}

@(test)
test_controller_candidate_panel_controls_and_draw_failure :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.window_level = 40
	fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	p := runtime_panel()
	st := runtime_table()

	// 1. Live conversion never initializes or opens the panel (design 11.1).
	testing.expect(t, send_ascii_string(ctrl, "kyouhaii"))
	testing.expect(t, !st.panel_initialized)
	testing.expect(t, !panel.is_open(p))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "今日はいい")
	testing.expect(t, !st.panel_initialized)

	// 2. Classic conversion: 1st Space converts in place (no panel), 2nd Space opens panel.
	session_toggle_live(st, id, &c)
	testing.expect(t, send_ascii_string(ctrl, "kyouhaiitenki"))
	testing.expect_value(t, fake_client_text(&fc), "今日はいいきょうはいいてんき")
	testing.expect(t, !panel.is_open(p))

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, !panel.is_open(p))
	testing.expect_value(t, fake_client_text(&fc), "今日はいい今日はいい天気")

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	testing.expect(t, !panel.is_overlay_visible(p))
	testing.expect_value(t, panel.last_level(p), i32(41))
	testing.expect_value(t, panel.focused(p), 0)

	// Down / Up arrows move focus and preview in marked text.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
	testing.expect_value(t, panel.focused(p), 1)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Up}))
	testing.expect_value(t, panel.focused(p), 0)

	// Right / Left arrows switch focused segment and reload panel candidates.
	entry, _ := session_table_lookup(st, id)
	testing.expect_value(t, entry.sess.focused_seg, 0)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Right}))
	testing.expect(t, entry.sess.focused_seg > 0)
	testing.expect_value(t, panel.focused(p), 0)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Left}))
	testing.expect_value(t, entry.sess.focused_seg, 0)

	// Shift+Left shrinks segment 0, Shift+Right grows it back, keeping panel open and synced.
	orig_end := entry.sess.display_segs[0].end
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Left, mods = {.Shift}}))
	testing.expect(t, panel.is_open(p))
	testing.expect(t, entry.sess.display_segs[0].end < orig_end)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Right, mods = {.Shift}}))
	testing.expect(t, panel.is_open(p))
	testing.expect_value(t, entry.sess.display_segs[0].end, orig_end)

	// Down then Escape closes panel and restores candidate 0 surface.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
	testing.expect(t, fake_client_text(&fc) != "今日はいい今日はいい天気")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, !panel.is_open(p))
	testing.expect_value(t, fake_client_text(&fc), "今日はいい今日はいい天気")

	// Re-open, hidePalettes hides panel cleanly.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	controller_hide_palettes(ctrl)
	testing.expect(t, !panel.is_open(p))

	// Commit and finish previous composition cleanly before switching to fresh Fake_Client.
	controller_commit(ctrl)
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !panel.is_open(p))

	// 3. Page Down, Page Up, and paged digit selection (12+ candidates for "はし").
	fc2: Fake_Client
	testing.expect(t, fake_client_init(&fc2, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc2)
	fc2.window_level = 10
	fc2.first_rect = Rect{x = 180, y = 350, w = 2, h = 18}
	c2 := fake_client_table(&fc2)
	testing.expect(t, session_set_client_override(st, id, &c2))

	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space})) // Convert
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space})) // Choose
	testing.expect(t, panel.is_open(p))
	testing.expect(t, panel.row_count(p) > panel.MAX_VISIBLE_ROWS)
	testing.expect_value(t, panel.current_page(p).page, 1)
	testing.expect(t, panel.current_page(p).total_pages >= 2)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Down}))
	testing.expect_value(t, panel.focused(p), 9)
	testing.expect_value(t, panel.current_page(p).page, 2)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Up}))
	testing.expect_value(t, panel.focused(p), 0)
	testing.expect_value(t, panel.current_page(p).page, 1)

	// Page Down, then press digit '2': must choose exact visible slot 2 from panel viewport.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Down}))
	digit2_idx, digit2_ok := panel.digit_row(p, 2)
	testing.expect(t, digit2_ok)
	seg_cands, _ := engine.session_seg_candidates(&entry.sess)
	want_digit_surf := strings.clone(seg_cands[digit2_idx].surface)
	defer delete(want_digit_surf)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = '2'}))
	testing.expect(t, !panel.is_open(p))
	testing.expect_value(t, fake_client_text(&fc2), want_digit_surf)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc2.has_marked)
	testing.expect_value(t, fake_client_text(&fc2), want_digit_surf)

	// 4. Click on a paged row selects and commits the exact clicked candidate.
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Down}))
	lay := panel.current_layout(p)
	testing.expect(t, lay.visible_count >= 4)
	click_idx := lay.row_indices[3]
	seg_cands2, _ := engine.session_seg_candidates(&entry.sess)
	want_click_surf := strings.clone(seg_cands2[click_idx].surface)
	defer delete(want_click_surf)

	click_x := f64(lay.row_rects[3].left) + f64(lay.row_rects[3].width) * 0.5
	click_y := f64(lay.row_rects[3].top) + f64(lay.row_rects[3].height) * 0.5
	testing.expect(t, controller_click_panel(ctrl, click_x, click_y))
	testing.expect(t, !panel.is_open(p))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc2.has_marked)
	want_after_click := strings.concatenate({want_digit_surf, want_click_surf})
	defer delete(want_after_click)
	testing.expect_value(t, fake_client_text(&fc2), want_after_click)

	// 5. Drawing failure keeps keyboard selection (arrows, Page Down, digits, Return) working.
	fail_draw :: proc(pp: ^panel.Panel, _: panel.Rect, _: i32) -> panel.Error {
		_, rerr := panel.render(pp, 0.0)
		return rerr if rerr != .None else .Render_Failed
	}
	st.panel_show_override = fail_draw
	defer { st.panel_show_override = nil }
	fails_before := st.panel_draw_failures

	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, st.panel_draw_failures > fails_before)
	testing.expect(t, st.last_panel_err != .None)

	// Navigate with Down + Page_Down + Page_Up + Down + Return even though drawing failed.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Down}))
	testing.expect_value(t, panel.focused(p), 9)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Up}))
	testing.expect_value(t, panel.focused(p), 0)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
	testing.expect_value(t, panel.focused(p), 1)
	seg_cands3, _ := engine.session_seg_candidates(&entry.sess)
	want_fail_surf := strings.clone(seg_cands3[1].surface)
	defer delete(want_fail_surf)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter})) // one-Return commit of candidate 1
	testing.expect(t, !fc2.has_marked)
	fail_space := " " if engine.trailing_typed_english_gets_space(want_fail_surf) else ""
	want_final := strings.concatenate({want_after_click, want_fail_surf, fail_space})
	defer delete(want_final)
	testing.expect_value(t, fake_client_text(&fc2), want_final)
	testing.expect(t, !panel.is_overlay_visible(p))
	testing.expect_value(t, st.total_path_ok_failures, u64(0))
}

@(test)
test_controller_panel_hover_and_stale_overlay_guards :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.window_level = 30
	fc.first_rect = Rect{x = 220, y = 420, w = 2, h = 18}
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	p := runtime_panel()
	st := runtime_table()
	entry, _ := session_table_lookup(st, id)

	// 1. M1 regression: pointer hover synchronizes engine.Session.focused_cand, marked-text preview,
	//    Down/Up arrow navigation, Escape restore, and Return confirmation.
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	testing.expect(t, panel.is_overlay_presented(p))

	lay := panel.current_layout(p)
	testing.expect(t, lay.visible_count >= 5)
	seg_cands, _ := engine.session_seg_candidates(&entry.sess)
	want_c0, err0 := strings.clone(seg_cands[0].surface)
	testing.expect_value(t, err0, runtime.Allocator_Error.None)
	defer delete(want_c0)
	want_c3, err3 := strings.clone(seg_cands[3].surface)
	testing.expect_value(t, err3, runtime.Allocator_Error.None)
	defer delete(want_c3)
	want_c4, err4 := strings.clone(seg_cands[4].surface)
	testing.expect_value(t, err4, runtime.Allocator_Error.None)
	defer delete(want_c4)
	want_c2, err2 := strings.clone(seg_cands[2].surface)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer delete(want_c2)

	// Hover slot 3 -> focused_cand, panel.focused, and marked-text preview all move to 3.
	hx3 := f64(lay.row_rects[3].left) + f64(lay.row_rects[3].width) * 0.5
	hy3 := f64(lay.row_rects[3].top) + f64(lay.row_rects[3].height) * 0.5
	testing.expect(t, controller_hover_panel(ctrl, hx3, hy3))
	testing.expect_value(t, panel.focused(p), 3)
	testing.expect_value(t, entry.sess.focused_cand, 3)
	testing.expect_value(t, fake_client_text(&fc), want_c3)

	// Down steps from 3 -> 4, Up steps back to 3 (not snapping from stale index 0).
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
	testing.expect_value(t, panel.focused(p), 4)
	testing.expect_value(t, entry.sess.focused_cand, 4)
	testing.expect_value(t, fake_client_text(&fc), want_c4)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Up}))
	testing.expect_value(t, panel.focused(p), 3)
	testing.expect_value(t, entry.sess.focused_cand, 3)
	testing.expect_value(t, fake_client_text(&fc), want_c3)

	// Escape after hover closes panel and restores candidate 0.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, !panel.is_open(p))
	testing.expect_value(t, fake_client_text(&fc), want_c0)

	// Re-open, hover slot 2, then press single Return: closes panel and commits hovered text in one step.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	lay2 := panel.current_layout(p)
	hx2 := f64(lay2.row_rects[2].left) + f64(lay2.row_rects[2].width) * 0.5
	hy2 := f64(lay2.row_rects[2].top) + f64(lay2.row_rects[2].height) * 0.5
	testing.expect(t, controller_hover_panel(ctrl, hx2, hy2))
	testing.expect_value(t, panel.focused(p), 2)
	testing.expect_value(t, entry.sess.focused_cand, 2)
	testing.expect_value(t, fake_client_text(&fc), want_c2)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter})) // one-Return commit of hovered candidate 2
	testing.expect(t, !panel.is_open(p))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), want_c2)

	// 2. L1 regression: segment switch when firstRect fails (!has_rect) hides the native overlay
	//    so stale pixels from segment 0 are not left on screen, and subsequent Down keeps it hidden
	//    while keyboard selection still commits the right candidate for segment 1.
	fc2: Fake_Client
	testing.expect(t, fake_client_init(&fc2, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc2)
	fc2.window_level = 20
	fc2.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
	c2 := fake_client_table(&fc2)
	testing.expect(t, session_set_client_override(st, id, &c2))

	testing.expect(t, send_ascii_string(ctrl, "kyouhaiitenki"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	testing.expect(t, panel.is_overlay_presented(p))
	testing.expect_value(t, entry.sess.focused_seg, 0)

	// Fail firstRect before switching to segment 1.
	fc2.config.throw_on_first_rect = true
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Right}))
	testing.expect(t, entry.sess.focused_seg > 0)
	testing.expect_value(t, st.last_panel_err, panel.Error.Placement_Failed)
	testing.expect(t, panel.is_open(p))
	testing.expect(t, !panel.is_overlay_presented(p))
	testing.expect(t, !panel.is_overlay_visible(p))

	// Pressing Down on segment 1 must keep the native overlay hidden (not re-present at seg 0's frame)
	// while still moving keyboard focus and previewing segment 1's candidate 1.
	seg1_cands, _ := engine.session_seg_candidates(&entry.sess)
	testing.expect(t, len(seg1_cands) >= 2)
	want_seg1_c1, err_s1 := strings.clone(seg1_cands[1].surface)
	testing.expect_value(t, err_s1, runtime.Allocator_Error.None)
	defer delete(want_seg1_c1)

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
	testing.expect_value(t, panel.focused(p), 1)
	testing.expect_value(t, entry.sess.focused_cand, 1)
	testing.expect(t, !panel.is_overlay_presented(p))
	testing.expect(t, !panel.is_overlay_visible(p))

	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter})) // one-Return commit of whole composition with seg 1 cand 1
	testing.expect(t, !panel.is_open(p))
	testing.expect(t, !fc2.has_marked)
	testing.expect(t, strings.contains(fake_client_text(&fc2), want_seg1_c1))

	// Re-enabling firstRect allows future opens to present cleanly again.
	fc2.config.throw_on_first_rect = false
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	testing.expect(t, panel.is_overlay_presented(p))

	// 3. L1 regression: stale panel_cands_gen blocks panel digit routing so digits never read a
	//    stale segment's paged viewport, and stale click hides the panel without choosing.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Page_Down}))
	d2_page2, d2_ok := panel.digit_row(p, 2)
	testing.expect(t, d2_ok && d2_page2 != 1)

	// Simulate panel generation lagging behind entry.sess.seg_cands_gen while panel still holds page 2.
	entry.sess.focused_cand = 0
	entry.sess.cand_scroll = 0
	st.panel_cands_gen -= 1

	hashi_cands, _ := engine.session_seg_candidates(&entry.sess)
	want_h1, err_h1 := strings.clone(hashi_cands[1].surface)
	testing.expect_value(t, err_h1, runtime.Allocator_Error.None)
	defer delete(want_h1)

	// Digit '2' must NOT map to page-2 index (d2_page2); it bypasses stale panel viewport and chooses index 1.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = '2'}))
	testing.expect(t, !panel.is_open(p))
	testing.expect_value(t, entry.sess.display_segs[0].surface, want_h1)

	// Stale generation click hides panel cleanly without mutating composition.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	lay3 := panel.current_layout(p)
	st.panel_cands_gen -= 1
	cx := f64(lay3.row_rects[2].left) + f64(lay3.row_rects[2].width) * 0.5
	cy := f64(lay3.row_rects[2].top) + f64(lay3.row_rects[2].height) * 0.5
	_ = controller_click_panel(ctrl, cx, cy)
	testing.expect(t, !panel.is_open(p))
	testing.expect_value(t, st.panel_owner, Session_ID(0))
	testing.expect(t, entry.sess.comp.mode == .Choose)
	controller_commit(ctrl)
	testing.expect_value(t, st.total_path_ok_failures, u64(0))

	// 4. L1 regression: reload set_rows OOM failure hides panel and clears panel_owner/panel_cands_gen.
	Gate :: struct {
		backing: mem.Allocator,
		fail:    bool,
	}
	gate_proc :: proc(
		data: rawptr,
		mode: mem.Allocator_Mode,
		size, alignment: int,
		old_mem: rawptr,
		old_size: int,
		loc: runtime.Source_Code_Location,
	) -> ([]byte, mem.Allocator_Error) {
		g := (^Gate)(data)
		if g.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
			return nil, .Out_Of_Memory
		}
		return g.backing.procedure(g.backing.data, mode, size, alignment, old_mem, old_size, loc)
	}
	gate := Gate{backing = context.allocator, fail = false}
	gated_alloc := mem.Allocator{procedure = gate_proc, data = &gate}

	local_st: Session_Table
	testing.expect(t, session_table_init(&local_st, &eng, live_default = true, panel_unattended = true))
	defer {
		gate.fail = false
		local_st.allocator = context.allocator
		session_table_destroy(&local_st)
	}
	sid, sid_ok := session_table_create(&local_st, nil)
	testing.expect(t, sid_ok)
	session_activate(&local_st, sid)
	local_st.allocator = gated_alloc

	fc3: Fake_Client
	testing.expect(t, fake_client_init(&fc3, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc3)
	fc3.window_level = 15
	fc3.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
	c3 := fake_client_table(&fc3)

	for ch in "kyouhaiitenki" {
		testing.expect(t, session_handle_key(&local_st, sid, &c3, engine.Key{kind = .Char, r = ch}))
	}
	testing.expect(t, session_handle_key(&local_st, sid, &c3, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(&local_st.cand_panel))
	testing.expect_value(t, local_st.panel_owner, sid)

	gate.fail = true
	testing.expect(t, session_handle_key(&local_st, sid, &c3, engine.Key{kind = .Right}))
	gate.fail = false
	testing.expect_value(t, local_st.last_panel_err, panel.Error.Out_Of_Memory)
	testing.expect_value(t, local_st.panel_owner, Session_ID(0))
	testing.expect_value(t, local_st.panel_cands_gen, u64(0))
	testing.expect(t, !panel.is_open(&local_st.cand_panel))
	testing.expect(t, !panel.is_overlay_presented(&local_st.cand_panel))
}

@(private = "package")
make_raw_char_event :: proc(chars: string, kc: u16 = 0, flags: NS.UInteger = 0) -> rawptr {
	cls := (^NS.Object)(ObjC.objc_lookUpClass("NSEvent"))
	if cls == nil {
		return nil
	}
	ns_chars := (^NS.Object)(nsstring_autoreleased(chars))
	ev := intrinsics.objc_send(
		^NS.Object,
		cls,
		"keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
		NSEVENT_TYPE_KEY_DOWN,
		NS.Point{x = 0, y = 0},
		flags,
		f64(0),
		NS.Integer(0),
		(^NS.Object)(nil),
		ns_chars,
		ns_chars,
		bool(false),
		kc,
	)
	return rawptr(ev)
}

@(test)
test_lp3_sdk_input_mode_property_tag :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	// Type 'a' -> active marked composition "あ".
	testing.expect(t, send_ascii_string(ctrl, "a"))
	testing.expect(t, fc.has_marked)

	// Send real macOS SDK kTextServiceInputModePropertyTag directly from TextServices.h via ObjC.
	sdk_tag := sdk_input_mode_property_tag()
	testing.expect_value(t, sdk_tag, TEXT_SERVICE_INPUT_MODE_TAG)
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		ns_roman := nsstring_autoreleased(INPUT_MODE_ROMAN)
		intrinsics.objc_send(nil, (^NS.Object)(ctrl), "setValue:forTag:client:", ns_roman, sdk_tag, rawptr(nil))
	}

	entry, found := session_table_lookup(runtime_table(), id)
	testing.expect(t, found)
	testing.expect(t, entry.input_mode == .Roman)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "あ")
	testing.expect_value(t, fc.insert_text_calls, 1)

	// Subsequent keys pass through in Roman mode.
	testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'i'}))
	testing.expect(t, !fc.has_marked)

	// Unrelated property tag ('immd' = 0x696D6D64) and unknown mode identifier must have NO effect.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		ns_jp := nsstring_autoreleased(INPUT_MODE_JAPANESE)
		intrinsics.objc_send(nil, (^NS.Object)(ctrl), "setValue:forTag:client:", ns_jp, i64(0x696D6D64), rawptr(nil))
		ns_other := nsstring_autoreleased("com.example.UnknownMode")
		intrinsics.objc_send(nil, (^NS.Object)(ctrl), "setValue:forTag:client:", ns_other, sdk_tag, rawptr(nil))
	}
	testing.expect(t, entry.input_mode == .Roman)

	// Switching back with SDK tag enables Japanese input again.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		ns_jp := nsstring_autoreleased(INPUT_MODE_JAPANESE)
		intrinsics.objc_send(nil, (^NS.Object)(ctrl), "setValue:forTag:client:", ns_jp, sdk_tag, rawptr(nil))
	}
	testing.expect(t, entry.input_mode == .Romaji)
	testing.expect(t, send_ascii_string(ctrl, "i"))
	testing.expect(t, fc.has_marked)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "あい")
}

@(test)
test_lp7_field_switch_clears_bos_state :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	// Make connection cost sensitive to BOS rid=3 (from "今日"):
	// Give "はし"->"箸" lid=4, and make conn[3,4] strongly preferred over conn[3,3], while from BOS (0), "橋" (2000) < "箸" (2100).
	pos_count := int(mock.view.pos_count)
	// Update token for "箸" to have lid=4, rid=4.
	for i in 0 ..< len(mock.tokens) {
		tok := dict.unpack_token(mock.tokens[i])
		vs := mock.value_offsets[tok.value_idx]
		ve := mock.value_offsets[tok.value_idx + 1]
		if string(mock.value_bytes[vs:ve]) == "箸" {
			tok.lid = 4
			tok.rid = 4
			mock.tokens[i] = dict.pack_token(tok)
		}
	}
	mock.connections[3 * pos_count + 4] = -600
	mock.connections[3 * pos_count + 3] = 600

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	// Fresh controller in empty field B -> "hashi" produces "橋".
	fc_fresh: Fake_Client
	testing.expect(t, fake_client_init(&fc_fresh, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_fresh)
	c_fresh := fake_client_table(&fc_fresh)
	ctrl_fresh := create_controller_for_test()
	defer release_controller(ctrl_fresh)
	id_fresh := controller_session_id(ctrl_fresh)
	testing.expect(t, session_set_client_override(runtime_table(), id_fresh, &c_fresh))
	controller_activate(ctrl_fresh)
	testing.expect(t, send_ascii_string(ctrl_fresh, "hashi"))
	testing.expect(t, send_key(ctrl_fresh, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc_fresh), "橋")

	// Reused controller: type "kyou" in field A, deactivate (implicit focus commit), switch to empty field B.
	fc_a, fc_b: Fake_Client
	testing.expect(t, fake_client_init(&fc_a, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_a)
	testing.expect(t, fake_client_init(&fc_b, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_b)
	c_a := fake_client_table(&fc_a)
	c_b := fake_client_table(&fc_b)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c_a))
	controller_activate(ctrl)
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	controller_deactivate(ctrl)
	testing.expect_value(t, fake_client_text(&fc_a), "今日")

	testing.expect(t, session_set_client_override(runtime_table(), id, &c_b))
	controller_activate(ctrl)
	entry, found := session_table_lookup(runtime_table(), id)
	testing.expect(t, found)
	testing.expect_value(t, entry.sess.bos_rid, u16(0))
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc_b), "橋")

	// Also verify explicit Enter before deactivation + third field C preserves session id and clears bos_rid.
	fc_c: Fake_Client
	testing.expect(t, fake_client_init(&fc_c, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_c)
	c_c := fake_client_table(&fc_c)

	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	gen_before := entry.sess.comp.gen
	controller_deactivate(ctrl)

	testing.expect(t, session_set_client_override(runtime_table(), id, &c_c))
	controller_activate(ctrl)
	testing.expect_value(t, controller_session_id(ctrl), id)
	testing.expect(t, entry.sess.comp.gen >= gen_before)
	testing.expect_value(t, entry.sess.bos_rid, u16(0))
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc_c), "橋")
}

@(test)
test_lp9_multichar_key_events :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	// 1. Decomposed kana "か\u3099" -> must compose as complete "が" (not "か"), plus handakuten "は\u309A" -> "ぱ" and precomposed "が".
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("か\u3099")))
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("は\u309A")))
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("が")))
	}
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "がぱが")

	// 2. Multiple ASCII scalars "abc" -> must pass through completely (never consuming just "あ").
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		ev := make_raw_char_event("abc")
		used := controller_send_key_event(ctrl, ev)
		testing.expect(t, !used)
	}
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "がぱが")

	// 3. Emoji ZWJ sequence -> pass through completely without consuming prefix scalar.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		ev := make_raw_char_event("👨‍👩‍👧‍👦")
		used := controller_send_key_event(ctrl, ev)
		testing.expect(t, !used)
	}
	testing.expect(t, !fc.has_marked)

	// 4. String longer than the 64-byte local buffer -> pass through completely without truncating.
	{
		long_str := strings.repeat("a", 80)
		defer delete(long_str)
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		ev := make_raw_char_event(long_str)
		used := controller_send_key_event(ctrl, ev)
		testing.expect(t, !used)
	}
	testing.expect(t, !fc.has_marked)
}

@(test)
test_lp10_context_rollover_prefix_and_undo :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	// 1. Classic rollover: doc "左😀|右", type 'a', Space (.Convert), 'i' -> commits "あ", starts "い", ctx_left == "左😀あ".
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "左😀右", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("左😀")))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, send_ascii_string(ctrl, "i"))

		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, entry.has_context)
		testing.expect_value(t, entry.ctx_left, "左😀あ")
		testing.expect_value(t, entry.ctx_right, "右")
		testing.expect_value(t, entry.context_read_calls, 2)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fc.marked_start_u16, u32(4))
	}

	// 2. Sentence-end rollover in live mode: doc "左😀|右", type "a.", then "i" -> ctx_left == "左😀あ。".
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "左😀右", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("左😀")))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "a.i"))

		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, entry.has_context)
		testing.expect_value(t, entry.ctx_left, "左😀あ。")
		testing.expect_value(t, entry.ctx_right, "右")
		testing.expect_value(t, entry.context_read_calls, 2)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fc.marked_start_u16, u32(5))
	}

	// 3. Cap prefix commit: live mode >40 kana -> ctx_left advances with committed prefix without re-reading document.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		// Type enough syllables to trigger cap prefix trim (>48 kana).
		for _ in 0 ..< 20 {
			testing.expect(t, send_ascii_string(ctrl, "kyou"))
		}
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, fc.insert_text_calls >= 1)
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.has_context)
		testing.expect(t, len(entry.ctx_left) > 0)
		testing.expect_value(t, entry.context_read_calls, 1)
	}

	// 4. Undo reacquires surrounding context around the restored commit range before marking.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "左😀右", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("左😀")))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "左😀橋右")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Undo}))

		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.has_context)
		testing.expect_value(t, entry.ctx_left, "左😀")
		testing.expect_value(t, entry.ctx_right, "右")
	}
}

@(test)
test_ll4_secure_input_all_entry_points :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	runtime_table().is_secure_input = test_secure_hook
	g_test_secure = false
	defer { g_test_secure = false }

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "左右", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "左右きょう")
	fire_calm_pause_for_test(runtime_table())
	testing.expect_value(t, fake_client_text(&fc), "左右今日")

	marks_before := fc.set_marked_calls
	reads_before := fc.string_from_calls
	inserts_before := fc.insert_text_calls

	// Switch secure input ON, then send Tab (previously untranslated and ignored secure check!).
	g_test_secure = true
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		tab_ev := make_raw_char_event("\t", KEYCODE_TAB)
		testing.expect(t, !controller_send_key_event(ctrl, tab_ev))
	}
	entry, found := session_table_lookup(runtime_table(), id)
	testing.expect(t, found)
	testing.expect(t, entry.sess.comp.secure)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fc.insert_text_calls, inserts_before + 1)
	testing.expect_value(t, fc.set_marked_calls, marks_before)
	testing.expect_value(t, fc.string_from_calls, reads_before)
	// No typed text remains in engine output buffers.
	testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
	testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")

	// Toggle Live via menu action under secure input: may flip setting, must NOT touch client.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		menu := controller_menu(ctrl)
		item := intrinsics.objc_send(rawptr, (^NS.Object)(menu), "itemWithTag:", NS.Integer(Menu_Tag.Toggle_Live))
		controller_menu_action(ctrl, item)
	}
	testing.expect_value(t, fc.set_marked_calls, marks_before)
	testing.expect_value(t, fc.insert_text_calls, inserts_before + 1)

	// F5 and ordinary 'x' pass through with zero client calls.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		f5_ev := make_raw_char_event("\uF708", 0x60)
		testing.expect(t, !controller_send_key_event(ctrl, f5_ev))
	}
	testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'x'}))
	testing.expect_value(t, fc.set_marked_calls, marks_before)
	testing.expect_value(t, fc.string_from_calls, reads_before)
	testing.expect_value(t, fc.insert_text_calls, inserts_before + 1)

	// Verify each remaining entry point ALSO notices secure input when it is the FIRST call after secure turns on:
	// (a) F5 first, (b) controller_menu first, (c) SDK mode change first, (d) controller_activate first,
	// (e) menuAction: .Commit_Composition after menu built non-secure (L1),
	// (f) menuAction: .Open_Settings after menu built non-secure (L1).
	settings_calls := 0
	on_settings_cb :: proc(user: rawptr, id: Session_ID) {
		_ = id
		if user != nil {
			(^int)(user)^ += 1
		}
	}
	runtime_table().on_open_settings = on_settings_cb
	runtime_table().on_open_settings_user = rawptr(&settings_calls)
	defer {
		runtime_table().on_open_settings = nil
		runtime_table().on_open_settings_user = nil
	}

	for entry_case in 0 ..< 6 {
		g_test_secure = false
		settings_calls = 0
		fc2: Fake_Client
		testing.expect(t, fake_client_init(&fc2, "前置", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc2)
		c2 := fake_client_table(&fc2)

		ctrl2 := create_controller_for_test()
		defer release_controller(ctrl2)
		id2 := controller_session_id(ctrl2)
		testing.expect(t, session_set_client_override(runtime_table(), id2, &c2))
		controller_activate(ctrl2)

		testing.expect(t, send_ascii_string(ctrl2, "kyou"))
		testing.expect(t, fc2.has_marked)
		m0 := fc2.set_marked_calls
		i0 := fc2.insert_text_calls
		r0 := fc2.string_from_calls

		pool := NS.AutoreleasePool.alloc()->init()
		pre_menu: rawptr
		if entry_case == 4 || entry_case == 5 {
			// Build menu BEFORE secure input activates, simulating secure input turning on
			// between imp_menu and imp_menu_action (L1).
			pre_menu = controller_menu(ctrl2)
		}

		g_test_secure = true
		switch entry_case {
		case 0: // F5 key
			testing.expect(t, !controller_send_key_event(ctrl2, make_raw_char_event("\uF708", 0x60)))
		case 1: // Menu build
			menu2 := controller_menu(ctrl2)
			commit_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu2), "itemWithTag:", NS.Integer(Menu_Tag.Commit_Composition))
			testing.expect(t, commit_item != nil && !intrinsics.objc_send(bool, (^NS.Object)(commit_item), "isEnabled"))
		case 2: // Mode change via SDK tag
			ns_roman := nsstring_autoreleased(INPUT_MODE_ROMAN)
			intrinsics.objc_send(nil, (^NS.Object)(ctrl2), "setValue:forTag:client:", ns_roman, sdk_input_mode_property_tag(), rawptr(nil))
		case 3: // Activation
			controller_activate(ctrl2)
		case 4: // menuAction: .Commit_Composition
			commit_item := intrinsics.objc_send(rawptr, (^NS.Object)(pre_menu), "itemWithTag:", NS.Integer(Menu_Tag.Commit_Composition))
			testing.expect(t, commit_item != nil)
			controller_menu_action(ctrl2, commit_item)
		case 5: // menuAction: .Open_Settings
			settings_item := intrinsics.objc_send(rawptr, (^NS.Object)(pre_menu), "itemWithTag:", NS.Integer(Menu_Tag.Open_Settings))
			testing.expect(t, settings_item != nil)
			controller_menu_action(ctrl2, settings_item)
			testing.expect_value(t, settings_calls, 1)
		}
		pool->drain()

		e2, ok2 := session_table_lookup(runtime_table(), id2)
		testing.expect(t, ok2)
		testing.expect(t, e2.sess.comp.secure)
		testing.expect(t, !fc2.has_marked)
		testing.expect_value(t, fc2.insert_text_calls, i0 + 1)
		testing.expect_value(t, fc2.set_marked_calls, m0)
		testing.expect_value(t, fc2.string_from_calls, r0)
		testing.expect_value(t, fake_client_text(&fc2), "前置今日")
		testing.expect_value(t, strings.to_string(e2.sess.out_inserted), "")
		testing.expect_value(t, strings.to_string(e2.sess.out_inserted_read), "")
		testing.expect_value(t, strings.to_string(e2.sess.out_marked), "")
		testing.expect_value(t, strings.to_string(e2.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(e2.sess.last_commit_reading), "")
		testing.expect_value(t, e2.sess.reading_bytes, 0)
	}
}

@(test)
test_ll5_privacy_timer_without_key :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	g_test_clock_ns = 1_000_000_000
	runtime_table().now_mono_ns = test_clock_hook

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "左右秘密", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	// 1. Commit "今日", advance clock past 60 s and pump main run loop WITHOUT sending any key.
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	entry, found := session_table_lookup(runtime_table(), id)
	testing.expect(t, found)
	testing.expect(t, entry.undo_available)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "今日")

	g_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	pump_main_runloop(0.05)

	testing.expect(t, !entry.undo_available)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")

	// 2. Open composition for > 60 s: cached context clears without any key.
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, entry.has_context)
	testing.expect(t, len(entry.ctx_left) > 0)

	g_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	pump_main_runloop(0.05)

	testing.expect(t, !entry.has_context)
	testing.expect_value(t, entry.ctx_left, "")
	testing.expect_value(t, entry.ctx_right, "")
	// Open composition itself remains intact and commits cleanly.
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "左右秘密今日今日")

	// 3. Stale timer from an older commit must NEVER clear a newer commit.
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	gen1 := entry.undo_privacy_gen
	testing.expect(t, gen1 != 0)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "今日")

	// 30 seconds later, commit a newer word ("明日").
	g_test_clock_ns += 30 * 1_000_000_000
	testing.expect(t, send_ascii_string(ctrl, "ashita"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	gen2 := entry.undo_privacy_gen
	testing.expect(t, gen2 != 0 && gen2 != gen1)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "明日")

	// Advance 31 seconds (61 s after commit #1, only 31 s after commit #2):
	// firing stale gen1 AND pumping the real timer must leave commit #2 intact.
	g_test_clock_ns += 31 * 1_000_000_000
	testing.expect(t, !session_privacy_timer_fire(runtime_table(), id, gen1))
	pump_main_runloop(0.05)
	testing.expect(t, entry.undo_available)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "明日")

	// Advance another 30 seconds (61 s after commit #2):
	// firing stale gen1 STILL clears nothing, while firing gen2 (or pumping runloop) clears commit #2.
	g_test_clock_ns += 30 * 1_000_000_000
	testing.expect(t, !session_privacy_timer_fire(runtime_table(), id, gen1))
	testing.expect(t, entry.undo_available)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "明日")

	testing.expect(t, session_privacy_timer_fire(runtime_table(), id, gen2))
	testing.expect(t, !entry.undo_available)
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
	testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")
	testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
	testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")
}

@(private = "file")
g_test_privacy_orig_schedule: proc(st: ^Session_Table, id: Session_ID, gen: u64, delay_ns: i64)
@(private = "file")
g_test_privacy_last_delay_ns: i64 = -1
@(private = "file")
g_test_privacy_schedule_calls: int = 0

@(private = "file")
test_privacy_schedule_spy :: proc(st: ^Session_Table, id: Session_ID, gen: u64, delay_ns: i64) {
	g_test_privacy_last_delay_ns = delay_ns
	g_test_privacy_schedule_calls += 1
	if g_test_privacy_orig_schedule != nil {
		g_test_privacy_orig_schedule(st, id, gen, delay_ns)
	}
}

@(test)
test_ll5_privacy_timer_staggered_deadlines :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	g_test_clock_ns = 10_000_000_000
	runtime_table().now_mono_ns = test_clock_hook
	g_test_privacy_orig_schedule = runtime_table().on_schedule_privacy
	g_test_privacy_last_delay_ns = -1
	g_test_privacy_schedule_calls = 0
	runtime_table().on_schedule_privacy = test_privacy_schedule_spy
	defer {
		g_test_privacy_orig_schedule = nil
	}

	// 1. Single session privacy timer lifecycle with LP4 undo invalidation on pending romaji:
	//    commit at t=0s arms 60s timer; pending 'k' at t=50s invalidates undo (LP4) and arms
	//    60s context timer; Backspace at t=51s clears context and disarms timer; a fresh commit
	//    at t=100s expires at t=161s via the main-queue timer without any further key.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "左右秘密", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, entry.undo_available)
		testing.expect(t, !entry.has_context)
		testing.expect_value(t, g_test_privacy_last_delay_ns, PRIVACY_EXPIRE_NS)
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, PRIVACY_EXPIRE_NS)

		// At t = 50s, press pending consonant 'k': invalidates undo (LP4) and reads context (deadline t=110s).
		g_test_clock_ns += 50 * 1_000_000_000
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'k'}))
		testing.expect(t, !entry.undo_available)
		testing.expect(t, entry.has_context)
		testing.expect_value(t, g_test_privacy_last_delay_ns, PRIVACY_EXPIRE_NS)
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, PRIVACY_EXPIRE_NS)

		// At t = 51s, Backspace cancels 'k': context clears, no privacy state remains, timer disarms.
		g_test_clock_ns += 1 * 1_000_000_000
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
		testing.expect(t, !entry.undo_available)
		testing.expect(t, !entry.has_context)
		testing.expect_value(t, g_test_privacy_last_delay_ns, i64(0))
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(0))

		// Fresh commit at t = 100s expires at t = 161s without any key, keeping exact remaining delay at t = 150s.
		g_test_clock_ns = 100_000_000_000
		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, entry.undo_available)
		g_test_clock_ns += 50 * 1_000_000_000
		rem, has_p := session_expire_all_privacy(runtime_table())
		testing.expect(t, has_p)
		testing.expect_value(t, rem, i64(10) * 1_000_000_000)

		g_test_clock_ns += 11 * 1_000_000_000
		pump_main_runloop(0.05)
		testing.expect(t, !entry.undo_available)
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(0))
	}

	// 2. Two sessions staggered deadlines: Session A commits at t=0s, Session B reads/commits at t=50s.
	{
		g_test_clock_ns = 200_000_000_000

		fc_a: Fake_Client
		testing.expect(t, fake_client_init(&fc_a, "前A", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_a)
		c_a := fake_client_table(&fc_a)

		fc_b: Fake_Client
		testing.expect(t, fake_client_init(&fc_b, "前B", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_b)
		c_b := fake_client_table(&fc_b)

		ctrl_a := create_controller_for_test()
		defer release_controller(ctrl_a)
		id_a := controller_session_id(ctrl_a)
		testing.expect(t, session_set_client_override(runtime_table(), id_a, &c_a))
		controller_activate(ctrl_a)

		ctrl_b := create_controller_for_test()
		defer release_controller(ctrl_b)
		id_b := controller_session_id(ctrl_b)
		testing.expect(t, session_set_client_override(runtime_table(), id_b, &c_b))
		controller_activate(ctrl_b)

		// Session A commits "今日" at t = 0s (deadline t = 60s).
		testing.expect(t, send_ascii_string(ctrl_a, "kyou"))
		testing.expect(t, send_key(ctrl_a, engine.Key{kind = .Enter}))
		entry_a, ok_a := session_table_lookup(runtime_table(), id_a)
		entry_b, ok_b := session_table_lookup(runtime_table(), id_b)
		testing.expect(t, ok_a && ok_b)
		testing.expect(t, entry_a.undo_available)
		testing.expect_value(t, g_test_privacy_last_delay_ns, PRIVACY_EXPIRE_NS)

		// At t = 50s, Session B reads context and commits "明日" (deadline t = 110s).
		// Both operations must preserve Session A's earlier 10s deadline.
		g_test_clock_ns += 50 * 1_000_000_000
		testing.expect(t, send_ascii_string(ctrl_b, "ashita"))
		testing.expect(t, entry_b.has_context)
		testing.expect_value(t, g_test_privacy_last_delay_ns, i64(10) * 1_000_000_000)
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(10) * 1_000_000_000)

		testing.expect(t, send_key(ctrl_b, engine.Key{kind = .Enter}))
		testing.expect(t, entry_b.undo_available)
		testing.expect_value(t, g_test_privacy_last_delay_ns, i64(10) * 1_000_000_000)
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(10) * 1_000_000_000)

		// At t = 61s, Session A expires while Session B stays intact with 49s remaining.
		g_test_clock_ns += 11 * 1_000_000_000
		pump_main_runloop(0.05)
		testing.expect(t, !entry_a.undo_available)
		testing.expect_value(t, strings.to_string(entry_a.sess.last_commit_surface), "")
		testing.expect(t, entry_b.undo_available)
		testing.expect_value(t, strings.to_string(entry_b.sess.last_commit_surface), "明日")
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(49) * 1_000_000_000)

		// At t = 111s, Session B expires and the timer disarms.
		g_test_clock_ns += 50 * 1_000_000_000
		pump_main_runloop(0.05)
		testing.expect(t, !entry_b.undo_available)
		testing.expect_value(t, strings.to_string(entry_b.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(entry_b.sess.last_commit_reading), "")
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(0))
	}
}

@(test)
test_ll5_invalidated_undo_and_inserted_buffers_scrubbed :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	// 1. Commit "今日" with Enter, type 'a', cancel with Backspace or Escape/Escape -> all undo/output buffers empty.
	for cancel_with_escape in ([2]bool{false, true}) {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "秘密", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, entry.undo_available)
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "今日")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "きょう")
		// Consumed insert output buffers are scrubbed immediately after apply_step_to_client.
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")

		// Typing 'a' invalidates undo -> last_commit_* cleared immediately.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, !entry.undo_available)
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")

		if cancel_with_escape {
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
		} else {
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
		}
		testing.expect(t, !entry.undo_available)
		testing.expect(t, !entry.has_context)
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_marked), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_pending), "")
		testing.expect_value(t, entry.sess.reading_bytes, 0)
		testing.expect_value(t, runtime_table().last_privacy_delay_ns, i64(0))
	}

	// 2. Rollover commit (classic mode) and cap prefix commit (live mode) do not leave out_inserted resident.
	{
		testing.expect(t, runtime_init(&eng, live_default = false, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, !entry.undo_available)
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")
	}
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		for _ in 0 ..< 20 {
			testing.expect(t, send_ascii_string(ctrl, "kyou"))
		}
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, fc.insert_text_calls >= 1)
		testing.expect(t, !entry.undo_available)
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted), "")
		testing.expect_value(t, strings.to_string(entry.sess.out_inserted_read), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_surface), "")
		testing.expect_value(t, strings.to_string(entry.sess.last_commit_reading), "")
	}
}

// L1-composition-bugs controller regressions for LP12 (live toggle updates marked text to raw kana)
// and LT12 (cap-triggering flush consumes Space/Enter and never passes extra host key).
@(test)
test_l1_lp12_controller_live_toggle_and_lt12_cap_flush :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, eerr := engine.init(mock.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// LP12: Live Edit "今日" -> toggle live off -> client marked text becomes raw "きょう", Enter inserts "きょう";
	// also test pending romaji ("今日k" -> "きょうk"), Choose (list stays open), and Convert -> live on.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect_value(t, fake_client_text(&fc), "きょう")
		fire_calm_pause_for_test(runtime_table())
		testing.expect_value(t, fake_client_text(&fc), "今日")
		testing.expect(t, fc.has_marked)

		session_toggle_live(runtime_table(), id, &c)
		testing.expect_value(t, fake_client_text(&fc), "きょう")
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fc.insert_text_calls, 0)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "きょう")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fc.insert_text_calls, 1)

		// Toggle live back ON, type "kyouk" (pending 'k'), pause -> "今日k", toggle live OFF -> "きょうk".
		session_toggle_live(runtime_table(), id, &c)
		testing.expect(t, send_ascii_string(ctrl, "kyouk"))
		testing.expect_value(t, fake_client_text(&fc), "きょうきょうk")
		fire_calm_pause_for_test(runtime_table())
		testing.expect_value(t, fake_client_text(&fc), "きょう今日k")
		session_toggle_live(runtime_table(), id, &c)
		testing.expect_value(t, fake_client_text(&fc), "きょうきょうk")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
		testing.expect_value(t, fake_client_text(&fc), "きょう")

		// Toggle live back ON, type "kyou", open Choose via Space, toggle live OFF: list stays open,
		// Escape returns to Convert (without committing), live ON returns to Edit, Enter commits.
		session_toggle_live(runtime_table(), id, &c)
		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, entry.sess.comp.mode == .Choose)
		session_toggle_live(runtime_table(), id, &c)
		testing.expect(t, entry.sess.comp.mode == .Choose)
		testing.expect_value(t, fc.insert_text_calls, 1)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
		testing.expect(t, entry.sess.comp.mode == .Convert)
		testing.expect_value(t, fc.insert_text_calls, 1)
		// Toggle live ON from Convert -> live Edit, no insertion.
		session_toggle_live(runtime_table(), id, &c)
		testing.expect(t, entry.sess.comp.mode == .Edit)
		testing.expect_value(t, fc.insert_text_calls, 1)
		// Re-open Choose, toggle live OFF, and confirm a single Enter commits in one step.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, entry.sess.comp.mode == .Choose)
		session_toggle_live(runtime_table(), id, &c)
		testing.expect(t, entry.sess.comp.mode == .Choose)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, entry.sess.comp.mode == .Empty)
		testing.expect_value(t, fc.insert_text_calls, 2)
	}

	// LT12: Classic mode, 46 'A' + pending "ny" and 47 'A' + pending "n", Space and Enter must be consumed
	// (return true) and insert all 48 characters without passing a space or newline to the host app;
	// empty composition still passes Space and Enter through.
	for trigger in ([?]engine.Key_Kind{.Space, .Enter}) {
		Cap_Spec :: struct {
			n_a:    int,
			pend:   string,
			suffix: string,
		}
		specs := [?]Cap_Spec{
			{47, "n", "ん"},
			{46, "ky", "ky"},
		}
		for sp in specs {
			testing.expect(t, runtime_init(&eng, live_default = false, use_system_secure_input = false, panel_unattended = true))
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)

			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)

			for _ in 0 ..< sp.n_a {
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'A'}))
			}
			for ch in sp.pend {
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = ch}))
			}

			handled := send_key(ctrl, engine.Key{kind = trigger})
			testing.expectf(t, handled, "LT12 controller %v (%d+%s): expected handled=true, got false", trigger, sp.n_a, sp.pend)
			want_a := strings.repeat("A", sp.n_a)
			defer delete(want_a)
			want_doc, _ := strings.concatenate({want_a, sp.suffix})
			defer delete(want_doc)
			testing.expect_value(t, fake_client_text(&fc), want_doc)
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, fc.insert_text_calls, 1)

			// Subsequent trigger on genuinely empty session passes through.
			testing.expect(t, !send_key(ctrl, engine.Key{kind = trigger}))
		}
	}
}

// ---------------------------------------------------------------------------
// L2-client-state-bugs regression tests (LP1, LP2, LP4, LP6, LP8, LL2, LL3)
// ---------------------------------------------------------------------------

// Helper wrapper that can intercept specific Fake_Client calls for L2 scenarios.
@(private = "file")
L2_Client_Hook :: struct {
	base:                  Client,
	fc:                    ^Fake_Client,
	fail_marked_once:      bool,
	fail_marked_always:    bool,
	fail_string_always:    bool,
	noop_set_marked_once:  bool,
	override_marked_once:  bool,
	override_marked_val:   UTF16_Range,
	on_selected_range:     proc(h: ^L2_Client_Hook),
	on_set_marked:         proc(h: ^L2_Client_Hook),
	on_insert_text:        proc(h: ^L2_Client_Hook),
	ctrl:                  rawptr,
	trigger_on_call:       int,
	calls_after_trigger:   int,
	nested_client_calls:   int,
	nested_mutated_sess:   bool,
	triggered:             bool,
}

@(private = "file")
l2_record_call :: proc(h: ^L2_Client_Hook) {
	if h.triggered {
		h.calls_after_trigger += 1
	}
}

@(private = "file")
l2_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	return h.base.supports_property(h.base.data, prop)
}

@(private = "file")
l2_bundle_id :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	return h.base.bundle_identifier(h.base.data, allocator)
}

@(private = "file")
l2_selected_range :: proc(data: rawptr) -> (UTF16_Range, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	r, ok := h.base.selected_range(h.base.data)
	if h.on_selected_range != nil && !h.triggered &&
		(h.trigger_on_call == 0 || h.fc.selected_range_calls == h.trigger_on_call) {
		h.triggered = true
		h.on_selected_range(h)
	}
	return r, ok
}

@(private = "file")
l2_marked_range :: proc(data: rawptr) -> (UTF16_Range, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	if h.fail_marked_always {
		h.fc.marked_range_calls += 1
		return NOT_FOUND_RANGE, false
	}
	if h.fail_marked_once {
		h.fail_marked_once = false
		h.fc.marked_range_calls += 1
		return NOT_FOUND_RANGE, false
	}
	if h.override_marked_once {
		h.override_marked_once = false
		h.fc.marked_range_calls += 1
		return h.override_marked_val, true
	}
	return h.base.marked_range(h.base.data)
}

@(private = "file")
l2_string_from_range :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	if h.fail_string_always {
		h.fc.string_from_calls += 1
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}
	return h.base.string_from_range(h.base.data, req, allocator)
}

@(private = "file")
l2_insert_text :: proc(data: rawptr, s: string, rep: UTF16_Range) -> bool {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	if h.on_insert_text != nil && !h.triggered &&
		(h.trigger_on_call == 0 || h.fc.insert_text_calls + 1 == h.trigger_on_call) {
		ok := h.base.insert_text(h.base.data, s, rep)
		h.triggered = true
		h.on_insert_text(h)
		return ok
	}
	return h.base.insert_text(h.base.data, s, rep)
}

@(private = "file")
l2_set_marked :: proc(data: rawptr, s: string, sel: UTF16_Range, rep: UTF16_Range) -> bool {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	if h.noop_set_marked_once {
		h.noop_set_marked_once = false
		h.fc.set_marked_calls += 1
		return true
	}
	if h.on_set_marked != nil && !h.triggered &&
		(h.trigger_on_call == 0 || h.fc.set_marked_calls + 1 == h.trigger_on_call) {
		h.triggered = true
		h.on_set_marked(h)
		return h.base.set_marked_text(h.base.data, s, sel, rep)
	}
	return h.base.set_marked_text(h.base.data, s, sel, rep)
}

@(private = "file")
l2_window_level :: proc(data: rawptr) -> (i32, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	return h.base.window_level(h.base.data)
}

@(private = "file")
l2_first_rect :: proc(data: rawptr, req: UTF16_Range) -> (Rect, UTF16_Range, bool) {
	h := (^L2_Client_Hook)(data)
	l2_record_call(h)
	return h.base.first_rect(h.base.data, req)
}

@(private = "file")
l2_hook_client :: proc(h: ^L2_Client_Hook) -> Client {
	return Client{
		data              = h,
		supports_property = l2_supports,
		bundle_identifier = l2_bundle_id,
		selected_range    = l2_selected_range,
		marked_range      = l2_marked_range,
		string_from_range = l2_string_from_range,
		insert_text       = l2_insert_text,
		set_marked_text   = l2_set_marked,
		window_level      = l2_window_level,
		first_rect        = l2_first_rect,
	}
}

@(test)
test_lp1_indeterminate_undo_reconciliation :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// Reusable per-client wrapper (keeps stable Client identity across failure and recovery).
	LP1_Wrap :: struct {
		base:                 Client,
		fc:                   ^Fake_Client,
		fail_marked_at_call:  int,
		fail_marked_from:     int,
		fail_str_from:        int,
		noop_set_marked_once: bool,
		override_mr_at_call:  int,
		override_mr_val:      UTF16_Range,
	}
	w_sup :: proc(d: rawptr, p: u32) -> (bool, bool) { w := (^LP1_Wrap)(d); return w.base.supports_property(w.base.data, p) }
	w_bid :: proc(d: rawptr, a: runtime.Allocator) -> (string, bool) { w := (^LP1_Wrap)(d); return w.base.bundle_identifier(w.base.data, a) }
	w_sel :: proc(d: rawptr) -> (UTF16_Range, bool) { w := (^LP1_Wrap)(d); return w.base.selected_range(w.base.data) }
	w_mr :: proc(d: rawptr) -> (UTF16_Range, bool) {
		w := (^LP1_Wrap)(d)
		next := w.fc.marked_range_calls + 1
		if (w.fail_marked_from > 0 && next >= w.fail_marked_from) ||
			(w.fail_marked_at_call > 0 && next == w.fail_marked_at_call) {
			w.fc.marked_range_calls += 1
			return NOT_FOUND_RANGE, false
		}
		if w.override_mr_at_call > 0 && next == w.override_mr_at_call {
			w.fc.marked_range_calls += 1
			return w.override_mr_val, true
		}
		return w.base.marked_range(w.base.data)
	}
	w_str :: proc(d: rawptr, req: UTF16_Range, a: runtime.Allocator) -> (String_Result, bool) {
		w := (^LP1_Wrap)(d)
		if w.fail_str_from > 0 && w.fc.string_from_calls + 1 >= w.fail_str_from {
			w.fc.string_from_calls += 1
			return String_Result{actual = NOT_FOUND_RANGE}, false
		}
		return w.base.string_from_range(w.base.data, req, a)
	}
	w_ins :: proc(d: rawptr, s: string, rep: UTF16_Range) -> bool { w := (^LP1_Wrap)(d); return w.base.insert_text(w.base.data, s, rep) }
	w_mk :: proc(d: rawptr, s: string, sel: UTF16_Range, rep: UTF16_Range) -> bool {
		w := (^LP1_Wrap)(d)
		if w.noop_set_marked_once {
			w.noop_set_marked_once = false
			w.fc.set_marked_calls += 1
			return true
		}
		return w.base.set_marked_text(w.base.data, s, sel, rep)
	}
	make_lp1_client :: proc(w: ^LP1_Wrap) -> Client {
		return Client{
			data              = w,
			supports_property = w_sup,
			bundle_identifier = w_bid,
			selected_range    = w_sel,
			marked_range      = w_mr,
			string_from_range = w_str,
			insert_text       = w_ins,
			set_marked_text   = w_mk,
		}
	}

	// 1. Equal strings ("あ" / "あ"): setMarkedText succeeds, post-call markedRange fails once,
	//    then client recovers. Next char ('i' + Return), direct Return, and focus loss must all
	//    preserve "あ" once and complete without overwriting it.
	for follow in 0 ..< 3 {
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := LP1_Wrap{base = fake_client_table(&fc), fc = &fc}
		c := make_lp1_client(&w)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)

		// Fail the post-setMarkedText marked_range call once during undo.
		w.fail_marked_at_call = fc.marked_range_calls + 2
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		w.fail_marked_at_call = 0

		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)

		if follow == 0 {
			// Type 'i' then Return: must combine with restored "あ" -> "あい", never overwrite "あ" with "い".
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'i'}))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "あい")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else if follow == 1 {
			_ = send_key(ctrl, engine.Key{kind = .Enter})
			testing.expect_value(t, fake_client_text(&fc), "あ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else {
			controller_deactivate(ctrl)
			testing.expect_value(t, fake_client_text(&fc), "あ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		}
	}

	// 2. Prefix direction 1 ("おつ" committed, "おつかれ" marked on undo, post markedRange fails once):
	//    reconciliation on next char, Return, and focus loss leaves no lost text or stale mark.
	for follow in 0 ..< 3 {
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := LP1_Wrap{base = fake_client_table(&fc), fc = &fc}
		c := make_lp1_client(&w)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "otsukare"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "今日はおつ")

		w.fail_marked_at_call = fc.marked_range_calls + 2
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		w.fail_marked_at_call = 0

		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)

		if follow == 0 {
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "今日はおつあ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else if follow == 1 {
			_ = send_key(ctrl, engine.Key{kind = .Enter})
			testing.expect_value(t, fake_client_text(&fc), "今日はおつ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else {
			controller_deactivate(ctrl)
			testing.expect_value(t, fake_client_text(&fc), "今日はおつ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		}
	}

	// 3. Prefix direction 2 (strict prefix: restored_marked_text "かめ" is a strict prefix of
	//    committed_text "かめら"), exercising both (a) mark-created and (b) no-op outcomes with
	//    post-undo markedRange failure followed by next char, Return, and focus loss.
	for noop_mode in 0 ..< 2 {
		for follow in 0 ..< 3 {
			testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "今日は", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			w := LP1_Wrap{base = fake_client_table(&fc), fc = &fc}
			c := make_lp1_client(&w)

			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)

			testing.expect(t, send_ascii_string(ctrl, "kame"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "今日はかめら")

			if noop_mode == 0 {
				w.fail_marked_at_call = fc.marked_range_calls + 2
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
				w.fail_marked_at_call = 0
			} else {
				w.noop_set_marked_once = true
				w.override_mr_at_call = fc.marked_range_calls + 2
				w.override_mr_val = UTF16_Range{location = 3, length = 0}
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
				w.override_mr_at_call = 0
			}

			entry, found := session_table_lookup(runtime_table(), id)
			testing.expect(t, found)

			if follow == 0 {
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'i'}))
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
				testing.expect_value(t, fake_client_text(&fc), "今日はかめらい")
				testing.expect(t, !fc.has_marked)
				testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
			} else if follow == 1 {
				_ = send_key(ctrl, engine.Key{kind = .Enter})
				testing.expect_value(t, fake_client_text(&fc), "今日はかめら")
				testing.expect(t, !fc.has_marked)
				testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
			} else {
				controller_deactivate(ctrl)
				testing.expect_value(t, fake_client_text(&fc), "今日はかめら")
				testing.expect(t, !fc.has_marked)
				testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
			}
		}
	}

	// 4. Persistent markedRange failure: must NOT let a new mark overwrite the unresolved mark.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := LP1_Wrap{base = fake_client_table(&fc), fc = &fc}
		c := make_lp1_client(&w)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あ")

		w.fail_marked_from = fc.marked_range_calls + 2
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		// markedRange STILL fails on next key 'i': must NOT overwrite the unresolved "あ" mark with "い"!
		_ = send_key(ctrl, engine.Key{kind = .Char, r = 'i'})
		testing.expect_value(t, fake_client_text(&fc), "あ")
		// Focus loss under persistent failure must not erase "あ" either.
		controller_deactivate(ctrl)
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}

	// 5. Non-prefix both-read-fail ("天気" / "てんき", both markedRange and stringFromRange fail during undo,
	//    then client recovers): typing further, Return, and focus loss preserve text with no stale mark.
	for follow in 0 ..< 3 {
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := LP1_Wrap{base = fake_client_table(&fc), fc = &fc}
		c := make_lp1_client(&w)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "tennki"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")

		w.fail_marked_from = fc.marked_range_calls + 2
		// Allow pre-verify string_from_range + left/right context reads, then fail post-verify reads.
		w.fail_str_from = fc.string_from_calls + 4
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		w.fail_marked_from = 0
		w.fail_str_from = 0

		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)

		if follow == 0 {
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "今日は天気あ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else if follow == 1 {
			_ = send_key(ctrl, engine.Key{kind = .Enter})
			testing.expect_value(t, fake_client_text(&fc), "今日は天気")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else {
			controller_deactivate(ctrl)
			testing.expect_value(t, fake_client_text(&fc), "今日は天気")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		}
	}
}

@(private = "file")
compose_mode_empty :: proc() -> type_of(Session_Entry{}.sess.comp.mode) {
	return .Empty
}

@(test)
test_lp2_mark_tracking_refused_initial_and_failed_clear :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// 1. Selected "既存" ({0, 2}), refuse first setMarkedText, type 'a', restore client,
	//    then press Backspace, Escape, or lose focus -> "既存" must remain untouched and selected!
	for action in 0 ..< 3 {
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "既存", Fake_Client_Config{bundle_id = "com.apple.TextEdit", throw_on_set_marked = true}))
		defer fake_client_destroy(&fc)
		fake_client_set_selection_u16(&fc, 0, 2)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		_ = send_key(ctrl, engine.Key{kind = .Char, r = 'a'})
		testing.expect_value(t, fake_client_text(&fc), "既存")
		testing.expect(t, !fc.has_marked)
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())

		// Restore normal client behavior.
		fc.config.throw_on_set_marked = false
		if action == 0 {
			_ = send_key(ctrl, engine.Key{kind = .Backspace})
		} else if action == 1 {
			_ = send_key(ctrl, engine.Key{kind = .Escape})
		} else {
			controller_deactivate(ctrl)
		}
		testing.expect_value(t, fake_client_text(&fc), "既存")
		testing.expect_value(t, fc.sel_start_u16, u32(0))
		testing.expect_value(t, fc.sel_len_u16, u32(2))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
	}

	// 2. Reverse failure (failed clear): mark "あ" succeeds, then throw_on_set_marked on Backspace.
	//    Visible and internal composition state must agree (marked=true => mode!=Empty), and after
	//    client recovers, Backspace/focus loss clears/commits so no stale mark stays visible.
	for recovery in 0 ..< 2 {
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, fc.has_marked)

		fc.config.throw_on_set_marked = true
		_ = send_key(ctrl, engine.Key{kind = .Backspace})
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		// Visible mark is still "あ" -> internal state must NOT falsely say Empty!
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.sess.comp.mode != .Empty)

		// Restore client: Backspace clears cleanly; focus loss commits cleanly (no stale mark).
		fc.config.throw_on_set_marked = false
		if recovery == 0 {
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
			testing.expect_value(t, fake_client_text(&fc), "")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		} else {
			controller_deactivate(ctrl)
			testing.expect_value(t, fake_client_text(&fc), "あ")
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		}
	}

	// 3. Collapsed cursor + refused initial mark, plus indeterminate initial mark (throw_on_set_marked
	//    AND throw_on_marked_range) followed by recovery + Backspace/Escape/focus loss.
	for action in 0 ..< 3 {
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "既存", Fake_Client_Config{
			bundle_id             = "com.apple.TextEdit",
			throw_on_set_marked   = true,
			throw_on_marked_range = true,
		}))
		defer fake_client_destroy(&fc)
		fake_client_set_selection_u16(&fc, 0, 2)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		_ = send_key(ctrl, engine.Key{kind = .Char, r = 'a'})
		testing.expect_value(t, fake_client_text(&fc), "既存")
		testing.expect(t, !fc.has_marked)

		fc.config.throw_on_set_marked = false
		fc.config.throw_on_marked_range = false
		if action == 0 {
			_ = send_key(ctrl, engine.Key{kind = .Backspace})
		} else if action == 1 {
			_ = send_key(ctrl, engine.Key{kind = .Escape})
			_ = send_key(ctrl, engine.Key{kind = .Escape})
		} else {
			controller_deactivate(ctrl)
		}
		testing.expect_value(t, fake_client_text(&fc), "既存")
		testing.expect_value(t, fc.sel_start_u16, u32(0))
		testing.expect_value(t, fc.sel_len_u16, u32(2))
		testing.expect(t, !fc.has_marked)
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
	}

	// 4. Failed clear on Escape (classic mode) keeps visible and internal state in agreement.
	{
		testing.expect(t, runtime_init(&eng, live_default = false, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, fc.has_marked)

		fc.config.throw_on_set_marked = true
		_ = send_key(ctrl, engine.Key{kind = .Escape})
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.sess.comp.mode != .Empty)

		fc.config.throw_on_set_marked = false
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
		testing.expect_value(t, fake_client_text(&fc), "")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
	}

	// 5. Refused initial mark immediately after a rollover commit (classic Convert + char and
	//    live sentence-end rollover): confirmed insertText: cleared the old mark, so refusing
	//    the new composition's first setMarkedText must abort the unbacked composition (LP2)
	//    so Backspace, Escape, and focus loss preserve any selection and pass keys through.
	for rollover_kind in 0 ..< 2 {
		for action in 0 ..< 3 {
			live := rollover_kind == 1
			testing.expect(t, runtime_init(&eng, live_default = live, use_system_secure_input = false, panel_unattended = true))
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)

			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)

			expected_doc: string
			if rollover_kind == 0 {
				testing.expect(t, send_ascii_string(ctrl, "kyou"))
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
				expected_doc = "今日"
			} else {
				testing.expect(t, send_ascii_string(ctrl, "a."))
				expected_doc = "あ。"
			}
			testing.expect(t, fc.has_marked)

			// Trigger rollover commit while client refuses the initial setMarkedText of the new composition.
			fc.config.throw_on_set_marked = true
			_ = send_key(ctrl, engine.Key{kind = .Char, r = 'i'})

			testing.expect_value(t, fake_client_text(&fc), expected_doc)
			testing.expect(t, !fc.has_marked)
			entry, found := session_table_lookup(runtime_table(), id)
			testing.expect(t, found)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())

			// Restore client and select the committed text; Backspace/Escape must pass through and
			// focus loss must not overwrite the selection with the refused "い".
			fc.config.throw_on_set_marked = false
			fake_client_set_selection_u16(&fc, 0, 2)
			if action == 0 {
				testing.expect(t, !send_key(ctrl, engine.Key{kind = .Backspace}))
			} else if action == 1 {
				testing.expect(t, !send_key(ctrl, engine.Key{kind = .Escape}))
			} else {
				controller_deactivate(ctrl)
			}
			testing.expect_value(t, fake_client_text(&fc), expected_doc)
			testing.expect_value(t, fc.sel_start_u16, u32(0))
			testing.expect_value(t, fc.sel_len_u16, u32(2))
			testing.expect(t, !fc.has_marked)
			testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
		}
	}
}

@(test)
test_lp4_undo_requires_commit_range_and_invalidates_on_pending_romaji :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// 1. Repeated identical text ("あいあ"): moving cursor back to after the earlier "あ" (offset 1)
	//    must NOT allow Control+Backspace to reopen offset 0.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "あい", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あいあ")

		// Move cursor left twice (passed through to application -> cursor at UTF-16 offset 1).
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Left}))
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Left}))
		fake_client_set_cursor_u16(&fc, 1)

		// Control+Backspace must be refused; document untouched!
		_ = send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}})
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あいあ")
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
	}

	// 2. Pending romaji ('k' then Backspace) must invalidate prior undo, matching full kana behavior.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あ")

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'k'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")

		// Undo must now be unavailable!
		undo_used := send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}})
		testing.expect(t, !undo_used)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}

	// 3. Supplementary character before commit ("😀あ" + commit "あ" -> "😀ああ", UTF-16 offsets 0..2, 2..3, 3..4):
	//    moving cursor directly to offset 3 (after first "あ") refuses undo; staying at offset 4 allows it.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "😀あ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "😀ああ")
		testing.expect_value(t, fc.sel_start_u16, u32(4))

		// Direct selection jump to offset 3 (immediately after the earlier "あ"): undo refused, document intact.
		fake_client_set_cursor_u16(&fc, 3)
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "😀ああ")
	}
}

@(test)
test_lp6_nested_callbacks_serialized_no_duplicate_or_stale_mark :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// 1. Nested commitComposition: during setMarkedText("あ") -> must produce "あ" ONCE, no stale mark.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)

		hook := L2_Client_Hook{
			base          = fake_client_table(&fc),
			fc            = &fc,
			ctrl          = ctrl,
			on_set_marked = proc(h: ^L2_Client_Hook) {
				controller_commit(h.ctrl)
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		controller_deactivate(ctrl)
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)
	}

	// 2. Nested deactivateServer: during setMarkedText("あ") -> "あ" once, no stale mark, inactive.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)

		hook := L2_Client_Hook{
			base          = fake_client_table(&fc),
			fc            = &fc,
			ctrl          = ctrl,
			on_set_marked = proc(h: ^L2_Client_Hook) {
				controller_deactivate(h.ctrl)
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, !entry.active)
	}

	// 3. Nested commitComposition: during insertText("あ") -> "あ" once, no stale mark.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)

		hook := L2_Client_Hook{
			base           = fake_client_table(&fc),
			fc             = &fc,
			ctrl           = ctrl,
			on_insert_text = proc(h: ^L2_Client_Hook) {
				controller_commit(h.ctrl)
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)
	}

	// 4. Nested deactivateServer: during insertText("あ") -> "あ" once, no stale mark, inactive.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)

		hook := L2_Client_Hook{
			base           = fake_client_table(&fc),
			fc             = &fc,
			ctrl           = ctrl,
			on_insert_text = proc(h: ^L2_Client_Hook) {
				controller_deactivate(h.ctrl)
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, !entry.active)
	}

	// 5. Nested menu, setValue:forTag:client:, and menuAction: during setMarkedText while
	//    secure input turns on must NOT reentrantly call client.insert_text or mutate entry.sess
	//    while the outer callback is in flight; deferred secure check + mode switch drain once
	//    the outer callback finishes (LP6).
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		runtime_table().is_secure_input = test_secure_hook
		g_test_secure = false
		defer { g_test_secure = false }

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)

		hook := L2_Client_Hook{
			base          = fake_client_table(&fc),
			fc            = &fc,
			ctrl          = ctrl,
			on_set_marked = proc(h: ^L2_Client_Hook) {
				g_test_secure = true
				calls_before := h.calls_after_trigger
				entry_id := controller_session_id(h.ctrl)
				e_before, ok_before := session_table_lookup(runtime_table(), entry_id)
				mode_before := e_before.sess.comp.mode if ok_before else compose_mode_empty()
				sec_before := e_before.sess.comp.secure if ok_before else false

				menu_obj := controller_menu(h.ctrl)
				controller_set_mode(h.ctrl, INPUT_MODE_ROMAN)
				if menu_obj != nil {
					item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Toggle_Live))
					if item != nil {
						controller_menu_action(h.ctrl, item)
					}
				}
				h.nested_client_calls = h.calls_after_trigger - calls_before
				if e_after, ok_after := session_table_lookup(runtime_table(), entry_id); ok_after {
					if e_after.sess.comp.mode != mode_before || e_after.sess.comp.secure != sec_before {
						h.nested_mutated_sess = true
					}
				}
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		// Zero reentrant client calls and zero session mutation during nested menu/mode/menuAction!
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.nested_client_calls, 0)
		testing.expect(t, !hook.nested_mutated_sess)
		// After outer callback drains deferred secure check + mode + toggle: "あ" committed once,
		// no stale mark, Roman mode applied, composition empty, live toggled off.
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)
		entry, found := session_table_lookup(runtime_table(), id)
		testing.expect(t, found)
		testing.expect(t, entry.input_mode == .Roman)
		testing.expect(t, !entry.sess.comp.live)
		testing.expect_value(t, entry.sess.comp.mode, compose_mode_empty())
	}
}

@(test)
test_lp8_inactive_session_passes_keys_through :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "前後", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fake_client_set_cursor_u16(&fc, 1)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))

	// 1. Before initial activateServer: keys pass through with zero client calls.
	testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	testing.expect_value(t, fc.selected_range_calls, 0)
	testing.expect_value(t, fc.set_marked_calls, 0)
	testing.expect_value(t, fc.insert_text_calls, 0)
	testing.expect_value(t, fake_client_text(&fc), "前後")

	// 2. Activate, type "kyou", deactivate, then deliver a late 'a' while inactive.
	controller_activate(ctrl)
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	controller_deactivate(ctrl)
	testing.expect_value(t, fake_client_text(&fc), "前今日後")

	sel_before := fc.selected_range_calls
	mark_before := fc.set_marked_calls
	ins_before := fc.insert_text_calls
	testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	testing.expect(t, !session_handle_key(runtime_table(), id, &c, engine.Key{kind = .Char, r = 'a'}))
	testing.expect_value(t, fc.selected_range_calls, sel_before)
	testing.expect_value(t, fc.set_marked_calls, mark_before)
	testing.expect_value(t, fc.insert_text_calls, ins_before)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "前今日後")

	// 3. Reactivate keeps the same session ID and starts a clean composition.
	controller_activate(ctrl)
	testing.expect_value(t, controller_session_id(ctrl), id)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "前今日あ後")

	// 4. After inputControllerWillClose, keys pass through with zero client calls.
	controller_will_close(ctrl)
	sel_closed := fc.selected_range_calls
	mark_closed := fc.set_marked_calls
	ins_closed := fc.insert_text_calls
	testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'i'}))
	testing.expect(t, !session_handle_key(runtime_table(), id, &c, engine.Key{kind = .Char, r = 'i'}))
	testing.expect_value(t, fc.selected_range_calls, sel_closed)
	testing.expect_value(t, fc.set_marked_calls, mark_closed)
	testing.expect_value(t, fc.insert_text_calls, ins_closed)
	testing.expect_value(t, fake_client_text(&fc), "前今日あ後")
}

@(test)
test_ll2_close_during_client_calls_asan :: proc(t: ^testing.T) {
	// Under -sanitize:address, Odin's test runner uses a rollback stack allocator that bypasses
	// libc free() and masks heap-use-after-free; use runtime.heap_allocator() under ASan so
	// every Session_Entry free goes straight through ASan quarantine!
	ll2_alloc := context.allocator
	when .Address in ODIN_SANITIZER_FLAGS {
		ll2_alloc = runtime.heap_allocator()
	}

	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view, allocator = ll2_alloc)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// Case 1: Close during selectedRange of context read.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = ll2_alloc, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "文脈", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		hook := L2_Client_Hook{
			base              = fake_client_table(&fc),
			fc                = &fc,
			ctrl              = ctrl,
			on_selected_range = proc(h: ^L2_Client_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		_ = send_key(ctrl, engine.Key{kind = .Char, r = 'a'})
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, len(runtime_table().entries), 0)
	}

	// Case 2: Close during setMarkedText.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = ll2_alloc, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		hook := L2_Client_Hook{
			base          = fake_client_table(&fc),
			fc            = &fc,
			ctrl          = ctrl,
			on_set_marked = proc(h: ^L2_Client_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		_ = send_key(ctrl, engine.Key{kind = .Char, r = 'a'})
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, len(runtime_table().entries), 0)
	}

	// Case 3: Close during insertText in commitComposition:.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = ll2_alloc, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		hook := L2_Client_Hook{
			base           = fake_client_table(&fc),
			fc             = &fc,
			ctrl           = ctrl,
			on_insert_text = proc(h: ^L2_Client_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		c := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		controller_commit(ctrl)
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, len(runtime_table().entries), 0)
	}

	// Case 4: Close during selectedRange of undo.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = ll2_alloc, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))

		hook := L2_Client_Hook{
			base              = c,
			fc                = &fc,
			ctrl              = ctrl,
			on_selected_range = proc(h: ^L2_Client_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		hc := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &hc))

		_ = send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}})
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, len(runtime_table().entries), 0)
	}

	// Case 5: Close during setMarkedText of live toggle.
	{
		testing.expect(t, runtime_init(&eng, live_default = false, use_system_secure_input = false, allocator = ll2_alloc, panel_unattended = true))
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_ascii_string(ctrl, "kyou"))

		hook := L2_Client_Hook{
			base          = c,
			fc            = &fc,
			ctrl          = ctrl,
			on_set_marked = proc(h: ^L2_Client_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		hc := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &hc))

		session_toggle_live(runtime_table(), id, &hc)
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, len(runtime_table().entries), 0)
	}

	// Case 6: Close + release controller during insertText inside controller_menu when secure
	// input becomes active (LL2 / H1: imp_menu must re-lookup entry after enter_secure_if_needed).
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = ll2_alloc, panel_unattended = true))
		runtime_table().is_secure_input = test_secure_hook
		g_test_secure = false
		defer { g_test_secure = false }

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))

		hook := L2_Client_Hook{
			base           = c,
			fc             = &fc,
			ctrl           = ctrl,
			on_insert_text = proc(h: ^L2_Client_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		hc := l2_hook_client(&hook)
		testing.expect(t, session_set_client_override(runtime_table(), id, &hc))

		g_test_secure = true
		menu_obj := controller_menu(ctrl)
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect(t, menu_obj == nil)
		testing.expect_value(t, len(runtime_table().entries), 0)
	}
}

@(test)
test_ll3_dealloc_off_main_thread_cleans_table_and_safe_lookup :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))

	ctrl := create_controller_for_test()
	id := controller_session_id(ctrl)
	testing.expect(t, id != 0)
	controller_activate(ctrl)
	testing.expect_value(t, len(runtime_table().entries), 1)

	// Release controller on a background thread without an earlier inputControllerWillClose.
	th := thread.create_and_start_with_poly_data(ctrl, proc(c: rawptr) {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		release_controller(c)
	})
	testing.expect(t, th != nil)
	if th != nil {
		thread.destroy(th)
	}

	// Even BEFORE the main queue drains, lookup_session_client must NOT touch the freed controller.
	_, ok_before := lookup_session_client(id)
	testing.expect(t, !ok_before)

	// After draining the main queue, the entry must be removed from the table.
	pump_main_runloop(0.05)
	testing.expect_value(t, len(runtime_table().entries), 0)
	_, ok_after := lookup_session_client(id)
	testing.expect(t, !ok_after)
}

// LP15 (controller + panel + engine end-to-end): After every Down (including 9th Down),
// Page_Down, Page_Up, wheel scroll, and rendering failure, the rendered digit, click target,
// panel.digit_row, and pressing the digit key select the exact same candidate, and page_info
// matches the visible rows.
@(test)
test_l4_lp15_panel_engine_digit_click_and_page_agreement :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.window_level = 20
	fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))
	controller_activate(ctrl)

	p := runtime_panel()
	st := runtime_table()
	entry, _ := session_table_lookup(st, id)

	// Open candidates for "hashi" (12+ rows -> 2 pages).
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, panel.is_open(p))
	n_rows := panel.row_count(p)
	testing.expect(t, n_rows > panel.MAX_VISIBLE_ROWS)

	// Step Down 9 times: focus reaches index 9, viewport starts at index 1.
	for _ in 0 ..< 9 {
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
	}
	testing.expect_value(t, panel.focused(p), 9)
	testing.expect_value(t, entry.sess.focused_cand, 9)

	// Panel digit 1, click on slot 0, and pressing digit key '1' (even if panel is bypassed or fails)
	// must all select row index 1!
	lay := panel.current_layout(p)
	d1, d1_ok := panel.digit_row(p, 1)
	testing.expect(t, d1_ok && d1 == 1)
	testing.expect_value(t, lay.row_indices[0], 1)
	click_hit := panel.row_at(p, f64(lay.row_rects[0].left) + 10, f64(lay.row_rects[0].top) + 10)
	testing.expect_value(t, click_hit, 1)

	// Wheel-scroll panel down to the bottom page: page_info must show page 2/2 and digit '1'
	// must select the first visible scrolled row even if panel routing falls back to engine.
	testing.expect(t, panel.scroll(p, panel.ROW_HEIGHT * f64(n_rows)))
	pi_bot := panel.current_page(p)
	testing.expect_value(t, pi_bot.page, pi_bot.total_pages)
	scrolled_first := pi_bot.first_visible
	d1_scroll, d1_scroll_ok := panel.digit_row(p, 1)
	testing.expect(t, d1_scroll_ok && d1_scroll == scrolled_first)

	// Verify keyboard-only fallback (when panel fails to draw / is not owned) agrees with scrolled_first!
	seg_cands, _ := engine.session_seg_candidates(&entry.sess)
	want_surf := strings.clone(seg_cands[scrolled_first].surface)
	defer delete(want_surf)

	// Simulate panel unavailable so digit '1' goes straight through engine.session_key:
	saved_owner := st.panel_owner
	st.panel_owner = 0
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = '1'}))
	st.panel_owner = saved_owner
	testing.expect_value(t, fake_client_text(&fc), want_surf)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))

	// Also verify agreement after rendering failure (.Render_Failed) across Down x 9, Page_Down,
	// wheel scroll, click, and digit key selection.
	fail_render :: proc(pp: ^panel.Panel, _: panel.Rect, _: i32) -> panel.Error {
		_, rerr := panel.render(pp, 0.0)
		return rerr if rerr != .None else .Render_Failed
	}
	st.panel_show_override = fail_render
	defer { st.panel_show_override = nil }

	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, st.last_panel_err != .None)
	for _ in 0 ..< 9 {
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
		p_first := panel.current_page(p).first_visible
		e_first, _ := engine.session_cand_viewport(&entry.sess)
		testing.expect_value(t, e_first, p_first)
		pd1, pd1_ok := panel.digit_row(p, 1)
		ed1, ed1_ok := engine.session_digit_candidate(&entry.sess, 1)
		testing.expect(t, pd1_ok && ed1_ok && pd1 == ed1)
	}
	seg_cands_rf, _ := engine.session_seg_candidates(&entry.sess)
	want_rf_d1 := strings.clone(seg_cands_rf[1].surface)
	defer delete(want_rf_d1)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = '1'}))
	testing.expect_value(t, entry.sess.display_segs[0].surface, want_rf_d1)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
}

@(test)
test_jis_kana_and_romaji_input_modes :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)
	eng, eerr := engine.init(mock.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc: Fake_Client
	if !testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"})) do return
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ctrl := create_controller_for_test()
	if !testing.expect(t, ctrl != nil) do return
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	if !testing.expect(t, session_set_client_override(runtime_table(), id, &client)) do return
	controller_activate(ctrl)

	controller_set_mode(ctrl, INPUT_MODE_KANA)
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11))) // か
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("@", 0x21))) // が
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("[", 0x1E))) // ぱ
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("E", 0x0E, NSEVENT_MOD_SHIFT))) // ぃ
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("¥", 0x5D))) // ー
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("_", 0x5E))) // ろ

	controller_set_mode(ctrl, INPUT_MODE_JAPANESE)
	testing.expect_value(t, fake_client_text(&fc), "がぱぃーろ")
	testing.expect(t, send_ascii_string(ctrl, "ka"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "がぱぃーろか")

	menu := controller_menu(ctrl)
	if !testing.expect(t, menu != nil) do return
	kana_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu), "itemWithTag:", NS.Integer(Menu_Tag.Mode_Kana))
	if !testing.expect(t, kana_item != nil) do return
	controller_menu_action(ctrl, kana_item)
	session_toggle_live(runtime_table(), id, &client)
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("g", 0x05))) // き
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event(")", 0x19, NSEVENT_MOD_SHIFT))) // ょ
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("4", 0x15))) // う
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "がぱぃーろか今日")

	entry, found := session_table_lookup(runtime_table(), id)
	if !testing.expect(t, found) do return
	engine.session_set_punctuation(&entry.sess, .Comma_Period)
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11)))
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("@", 0x21)))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
	testing.expect_value(t, fake_client_text(&fc), "がぱぃーろか今日")
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event(">", 0x2F, NSEVENT_MOD_SHIFT)))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "がぱぃーろか今日．")

	controller_set_mode(ctrl, INPUT_MODE_ROMAN)
	testing.expect(t, !controller_send_key_event(ctrl, make_raw_char_event("t", 0x11)))
	testing.expect_value(t, fake_client_text(&fc), "がぱぃーろか今日．")
}

@(test)
test_kana_event_boundaries :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	_, multi := translate_nsevent(make_raw_char_event("ab", 0x00), true)
	testing.expect(t, !multi)
	composed, ok := translate_nsevent(make_raw_char_event("か\u3099", 0x00), true)
	testing.expect(t, ok && composed.r == 'が' && !composed.jis_kana)
	option, opt_ok := translate_nsevent(make_raw_char_event("å", 0x00, NSEVENT_MOD_OPTION), true)
	testing.expect(t, opt_ok && option.r == 'å' && !option.jis_kana)

	question_flags := NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT
	question_forms := [?]string{"¿", "?", "？"}
	for text in question_forms {
		key, matched := translate_nsevent(make_raw_char_event(text, 0x2C, question_flags), true)
		testing.expect(t, matched && key.r == '?' && key.jis_kana && key.latin == '?')
	}
	latin, latin_ok := translate_nsevent(make_raw_char_event("¿", 0x2C, question_flags), false)
	testing.expect(t, latin_ok && latin.r == '¿' && !latin.jis_kana)
	dot, dot_ok := translate_nsevent(make_raw_char_event("?", 0x2C, NSEVENT_MOD_SHIFT), true)
	testing.expect(t, dot_ok && dot.r == '・' && dot.jis_kana)
	_, suffix_ok := translate_nsevent(make_raw_char_event("¿a", 0x2C, question_flags), true)
	testing.expect(t, !suffix_ok)

	one := make_raw_char_event("1", 0x12)
	normal, normal_ok := translate_nsevent(one, true)
	testing.expect(t, normal_ok && normal.r == 'ぬ' && normal.jis_kana)
	digit, digit_ok := translate_nsevent(one, true, true)
	testing.expect(t, digit_ok && digit.r == '1' && !digit.jis_kana)
	small, small_ok := translate_nsevent(make_raw_char_event("#", 0x14, NSEVENT_MOD_SHIFT), true, true)
	testing.expect(t, small_ok && small.r == 'ぁ' && small.jis_kana)
}

// K1 Acceptance #4 & #5: full behavioral matrix for direct JIS kana typing across live/classic,
// candidate digit selection, ANSI keyboard fallback, modifiers (Cmd/Ctrl/Opt/CapsLock),
// secure input, settled prefix, cap trim, mid-composition mode switches, undo, and range check.
@(test)
test_k1_kana_mode_full_matrix :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)
	eng, eerr := engine.init(mock.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	runtime_table().is_secure_input = test_secure_hook
	g_test_secure = false
	defer {
		g_test_secure = false
	}

	fc: Fake_Client
	if !testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"})) do return
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ctrl := create_controller_for_test()
	if !testing.expect(t, ctrl != nil) do return
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	if !testing.expect(t, session_set_client_override(runtime_table(), id, &client)) do return
	controller_activate(ctrl)
	controller_set_mode(ctrl, INPUT_MODE_KANA)

	// 1. Live mode + candidate selection: number-row digit '2' chooses 2nd candidate (NOT 'ふ'),
	//    while Shift+3 ('ぁ') commits and starts a new composition.
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し -> stays はし until pause
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "はし")
	fire_calm_pause_for_test(runtime_table())
	testing.expect_value(t, fake_client_text(&fc), "橋")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space})) // Choose: 1=橋, 2=fd (typed letters), 3=箸, 4=端
	{
		e_k1, ok_k1 := session_table_lookup(runtime_table(), id)
		if !testing.expect(t, ok_k1) do return
		k1_cands, _ := engine.session_seg_candidates(&e_k1.sess)
		testing.expect(t, len(k1_cands) >= 3 && k1_cands[0].surface == "橋" && k1_cands[1].surface == "fd" && k1_cands[2].surface == "箸")
	}
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("3", 0x14))) // digit 3 -> 箸
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸")

	// Shift+3 ('ぁ') while in Choose commits and starts new kana composition with 'ぁ'.
	// Own-choice learning is on by default, so after choosing 箸 for はし above, はし now proposes 箸.
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し -> 箸
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("#", 0x14, NSEVENT_MOD_SHIFT))) // ぁ
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁ")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁ")

	// 2. Non-JIS (ANSI) keyboard fallback without 0x5D/0x5E: Grave (0x32) -> ろ, Shift+Minus (0x1B) -> ー.
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("`", 0x32))) // ろ
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("_", 0x1B, NSEVENT_MOD_SHIFT))) // ー
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろー")

	// 3. Caps Lock does NOT break JIS kana mapping; Option bypasses JIS table; Command & Control commit and pass.
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("T", 0x11, NSEVENT_MOD_CAPS_LOCK))) // か
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("@", 0x21, NSEVENT_MOD_CAPS_LOCK))) // が
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーが")
	// Command+C commits "が" and passes through (returns false).
	testing.expect(t, !controller_send_key_event(ctrl, make_raw_char_event("c", 0x08, NSEVENT_MOD_COMMAND)))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーが")

	// Control+A while composing commits and passes through.
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("a", 0x00))) // ち
	testing.expect(t, !controller_send_key_event(ctrl, make_raw_char_event("a", 0x00, NSEVENT_MOD_CONTROL)))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち")

	// Option+key bypasses JIS kana table and uses characters (or passes through on dead key "").
	testing.expect(t, !controller_send_key_event(ctrl, make_raw_char_event("", 0x0E, NSEVENT_MOD_OPTION)))
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("¥", 0x10, NSEVENT_MOD_OPTION)))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥")

	// 4. Voiced kana commit + Control+Backspace undo restores final voiced reading "が" (not "か゛").
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11))) // か
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("@", 0x21))) // が
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥が")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Undo, mods = {.Control}}))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥が")
	entry_u, ok_u := session_table_lookup(runtime_table(), id)
	testing.expect(t, ok_u && entry_u.has_sess)
	if ok_u && entry_u.has_sess {
		testing.expect_value(t, entry_u.sess.comp.reading, u16(1))
	}
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥が")

	// 5. Mid-composition switch Romaji (with pending 'n') -> Kana commits flushed 'ん', then Kana types normally.
	controller_set_mode(ctrl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctrl, "kan")) // か + pending 'n'
	controller_set_mode(ctrl, INPUT_MODE_KANA)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥がかん")
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("[", 0x1E))) // ぱ
	controller_set_mode(ctrl, INPUT_MODE_ROMAN)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥がかんぱ")
	testing.expect(t, !controller_send_key_event(ctrl, make_raw_char_event("t", 0x11)))

	// 6. Secure input in Kana mode commits once and passes keys through without composing.
	controller_set_mode(ctrl, INPUT_MODE_KANA)
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11))) // か
	g_test_secure = true
	testing.expect(t, !controller_send_key_event(ctrl, make_raw_char_event("t", 0x11)))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸箸ぁろーがち¥がかんぱか")
	g_test_secure = false

	// 7. Range-correction findings shortcuts ('a' apply all, 'z' revert) work in Kana mode
	//    even though keyCode 0x00/0x06 map to ち/つ during normal typing.
	ev_a_fix := make_raw_char_event("a", 0x00)
	ev_z_fix := make_raw_char_event("z", 0x06)
	ka_fix, ok_a := translate_nsevent(ev_a_fix, kana_mode = true, choose_digits = false, fix_showing = true)
	kz_fix, ok_z := translate_nsevent(ev_z_fix, kana_mode = true, choose_digits = false, fix_showing = true)
	testing.expect(t, ok_a && ka_fix.kind == .Char && ka_fix.r == 'a')
	testing.expect(t, ok_z && kz_fix.kind == .Char && kz_fix.r == 'z')
	// Outside fix_showing, those exact same events map to ち and つ.
	ka_norm, ok_an := translate_nsevent(ev_a_fix, kana_mode = true, choose_digits = false, fix_showing = false)
	kz_norm, ok_zn := translate_nsevent(ev_z_fix, kana_mode = true, choose_digits = false, fix_showing = false)
	testing.expect(t, ok_an && ka_norm.r == 'ち')
	testing.expect(t, ok_zn && kz_norm.r == 'つ')

	// 8. K1 low finding #1: when the selection was moved outside while the findings panel
	//    shows in Kana mode, physical 'a' (0x00) and 'z' (0x06) close the findings flow and
	//    type JIS kana ち and つ (never leaking ASCII 'a'/'z' into romaji typing).
	controller_set_mode(ctrl, INPUT_MODE_KANA)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}) || !fc.has_marked)
	doc_before_k1 := strings.clone(fake_client_text(&fc))
	defer delete(doc_before_k1)
	entry_fx, ok_fx := session_table_lookup(runtime_table(), id)
	testing.expect(t, ok_fx && entry_fx != nil)
	if ok_fx && entry_fx != nil {
		// Enter Showing phase with expected selection [0, 2), then externally move selection to end.
		end_u16, _ := utf16_len_of_utf8(fake_client_text(&fc))
		entry_fx.fix_state.sm.phase = .Showing
		entry_fx.fix_state.sm.count = 1
		entry_fx.fix_state.expected_sel = UTF16_Range{location = 0, length = 2}
		fc.sel_start_u16 = end_u16
		fc.sel_len_u16 = 0

		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("a", KEYCODE_A)))
		testing.expect(t, entry_fx.fix_state.sm.phase == .Idle)
		testing.expect(t, fc.has_marked)
		want_a := strings.concatenate({doc_before_k1, "ち"})
		defer delete(want_a)
		testing.expect_value(t, fake_client_text(&fc), want_a)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))

		// Repeat for physical 'z' (KEYCODE_Z = 0x06) -> must type つ, never pending romaji 'z'.
		end_u16_2, _ := utf16_len_of_utf8(fake_client_text(&fc))
		entry_fx.fix_state.sm.phase = .Showing
		entry_fx.fix_state.sm.count = 1
		entry_fx.fix_state.expected_sel = UTF16_Range{location = 0, length = 2}
		fc.sel_start_u16 = end_u16_2
		fc.sel_len_u16 = 0

		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("z", KEYCODE_Z)))
		testing.expect(t, entry_fx.fix_state.sm.phase == .Idle)
		testing.expect(t, fc.has_marked)
		want_az := strings.concatenate({want_a, "つ"})
		defer delete(want_az)
		testing.expect_value(t, fake_client_text(&fc), want_az)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	}
}

@(test)
test_u2_one_return_choose_commit_undo_and_faults :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	sec_flag := false
	g_u2_sec := &sec_flag
	@(static) s_u2_sec: ^bool
	s_u2_sec = g_u2_sec
	defer s_u2_sec = nil
	is_sec :: proc() -> bool { return s_u2_sec != nil && s_u2_sec^ }

	// 1. Live mode: Space -> Down -> single Return closes panel, commits chosen candidate,
	//    and Control+Backspace restores the composition.
	{
		sec_flag = false
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		runtime_table().is_secure_input = is_sec

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		testing.expect(t, ctrl != nil)
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, ok := session_table_lookup(runtime_table(), id)
		testing.expect(t, ok)

		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, entry.sess.comp.mode == .Choose)
		testing.expect(t, panel.is_open(runtime_panel()))
		cands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(cands) >= 2)
		cand1, c1err := strings.clone(cands[1].surface)
		testing.expect_value(t, c1err, runtime.Allocator_Error.None)
		defer delete(cand1)

		cand1_committed := strings.concatenate({cand1, " " if engine.trailing_typed_english_gets_space(cand1) else ""})
		defer delete(cand1_committed)

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
		testing.expect_value(t, fake_client_text(&fc), cand1)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked)
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect(t, entry.sess.comp.mode == .Empty)
		testing.expect_value(t, fake_client_text(&fc), cand1_committed)
		testing.expect(t, entry.undo_available)

		// Control+Backspace restores composition from the committed chosen candidate.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.sess.comp.mode == .Edit)
		testing.expect_value(t, entry.sess.comp.reading, u16(2))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked)

		// Digit '2' and panel click still return without committing.
		before_doc, berr := strings.clone(fake_client_text(&fc))
		testing.expect_value(t, berr, runtime.Allocator_Error.None)
		defer delete(before_doc)
		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = '2'}))
		testing.expect(t, fc.has_marked)
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect(t, entry.sess.comp.mode == .Edit)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked)
		want_after_digit := strings.concatenate({before_doc, cand1_committed})
		defer delete(want_after_digit)
		testing.expect_value(t, fake_client_text(&fc), want_after_digit)
	}

	// 2. Client refuses commit from Choose (.Failed), late model result arrives, then retry confirms
	//    once without loss or duplication and enables undo.
	{
		sec_flag = false
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		runtime_table().is_secure_input = is_sec

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		testing.expect(t, ctrl != nil)
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		gen_before := entry.sess.comp.gen
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		cands, _ := engine.session_seg_candidates(&entry.sess)
		cand1, c1err := strings.clone(cands[1].surface)
		testing.expect_value(t, c1err, runtime.Allocator_Error.None)
		defer delete(cand1)
		cand1_committed := strings.concatenate({cand1, " " if engine.trailing_typed_english_gets_space(cand1) else ""})
		defer delete(cand1_committed)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))

		// Refuse insert_text on the one-Return commit from Choose.
		fc.config.throw_on_insert = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect(t, entry.sess.comp.mode == .Empty)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(2))
		testing.expect(t, !entry.undo_available)
		testing.expect_value(t, fake_client_text(&fc), cand1_committed)
		testing.expect(t, fc.has_marked)

		// Late model result for the same generation must be ignored.
		lp := [?]i32{-100, -50}
		lout, lerr := engine.session_scores(&entry.sess, gen_before, true, false, lp[:])
		testing.expect_value(t, lerr, engine.Error.None)
		testing.expect(t, !lout.effect.accepted)
		testing.expect(t, !lout.effect.apply)
		testing.expect_value(t, fake_client_text(&fc), cand1_committed)

		// Allow insert_text again; pressing Return retries and confirms once without duplication.
		fc.config.throw_on_insert = false
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect_value(t, fake_client_text(&fc), cand1_committed)
		testing.expect(t, entry.undo_available)
	}

	// 3. Indeterminate / partial commit from Choose (no document access + post-insert exception -> .Unknown):
	//    panel closes, never retried blindly, no undo, no duplication on subsequent typing.
	{
		sec_flag = false
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		runtime_table().is_secure_input = is_sec

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id          = "com.apple.TextEdit",
			no_document_access = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		testing.expect(t, ctrl != nil)
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		cands, _ := engine.session_seg_candidates(&entry.sess)
		cand1, c1err := strings.clone(cands[1].surface)
		testing.expect_value(t, c1err, runtime.Allocator_Error.None)
		defer delete(cand1)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))

		// Mutate then throw on insert_text with no document access -> .Unknown.
		fc.config.throw_after_insert = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, !entry.undo_available)

		// Next key must not duplicate cand1.
		fc.config.throw_after_insert = false
		testing.expect(t, send_ascii_string(ctrl, "a"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		cand1_unk_sp := " " if engine.trailing_typed_english_gets_space(cand1) else ""
		want_unk := strings.concatenate({cand1, cand1_unk_sp, "あ"})
		defer delete(want_unk)
		testing.expect_value(t, fake_client_text(&fc), want_unk)
	}

	// 4. Focus loss and secure input after a failed commit from Choose never lose or leak text.
	{
		sec_flag = false
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		runtime_table().is_secure_input = is_sec

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		testing.expect(t, ctrl != nil)
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		// Focus loss retries failed commit from Choose cleanly on same client.
		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		cands, _ := engine.session_seg_candidates(&entry.sess)
		cand1, c1err := strings.clone(cands[1].surface)
		testing.expect_value(t, c1err, runtime.Allocator_Error.None)
		defer delete(cand1)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
		fc.config.throw_on_insert = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(2))

		fc.config.throw_on_insert = false
		controller_deactivate(ctrl)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, !fc.has_marked)
		cand1_deact_sp := " " if engine.trailing_typed_english_gets_space(cand1) else ""
		want_deact := strings.concatenate({cand1, cand1_deact_sp})
		defer delete(want_deact)
		testing.expect_value(t, fake_client_text(&fc), want_deact)
		testing.expect(t, !entry.undo_available)

		// Re-activate, fail commit from Choose, then enable secure input: must NOT write pending text to secure field.
		controller_activate(ctrl)
		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))
		fc.config.throw_on_insert = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(2))

		fc.config.throw_on_insert = false
		inserts_before_sec := fc.insert_text_calls
		sec_flag = true
		testing.expect(t, !send_key(ctrl, engine.Key{kind = .Char, r = 'x'}))
		testing.expect_value(t, fc.insert_text_calls, inserts_before_sec)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, entry.sess.comp.secure)
	}
}

@(test)
test_candidate_anchor_measures_marked_line :: proc(t: ^testing.T) {
	client := Client{
		marked_range = proc(_: rawptr) -> (UTF16_Range, bool) {
			return {7, 2}, true
		},
		first_rect = proc(_: rawptr, req: UTF16_Range) -> (Rect, UTF16_Range, bool) {
			if req.location != 7 || req.length != 2 {
				return {}, req, false
			}
			return {2249, 748, 24, 14}, req, true
		},
	}
	rect, _, ok := query_caret_cocoa_rect(nil, &client)
	testing.expect(t, ok)
	testing.expect_value(t, rect.h, 14.0)
}

@(test)
test_u4_undo_in_imk_range_mode_all_scenarios :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, err := engine.init(mock.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	_, reg_ok := register_controller_class()
	testing.expect(t, reg_ok)

	// Helper: run all undo scenarios in both old mode (false) and IMK range mode (true).
	for imk_mode in ([2]bool{false, true}) {
		// 1. Undo then Return, and Undo twice (commit -> undo -> Return -> undo -> Return,
		//    plus commit -> undo -> immediate second Control+Backspace).
		{
			testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
			defer runtime_destroy()
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
				bundle_id      = "com.apple.TextEdit",
				imk_range_mode = imk_mode,
			}))
			defer fake_client_destroy(&fc)
			fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
			c := fake_client_table(&fc)

			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)
			entry, _ := session_table_lookup(runtime_table(), id)

			testing.expect(t, send_ascii_string(ctrl, "kikai"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")
			testing.expect(t, !fc.has_marked)

			// Undo #1 -> Return.
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")
			if imk_mode {
				testing.expect(t, entry.has_marked_offset)
				testing.expect_value(t, entry.marked_loc_offset, i64(2))
				raw_mr, _ := c.marked_range(c.data)
				testing.expect_value(t, raw_mr, UTF16_Range{7, 2})
			}
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")
			testing.expect(t, !fc.has_marked)
			testing.expect(t, !entry.has_marked_offset)
			testing.expect_value(t, entry.undo_commit_range, UTF16_Range{5, 2})

			// Undo #2 (proves commit range after first undo was corrected by marked_loc_offset!).
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")
			testing.expect(t, !fc.has_marked)

			// Immediate double Control+Backspace: first restores, second commits & passes through with no loss.
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			testing.expect(t, !send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")
			testing.expect(t, !fc.has_marked)
			testing.expect(t, !entry.has_marked_offset)
		}

		// 2. Undo then typing on and commit.
		{
			testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
			defer runtime_destroy()
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
				bundle_id      = "com.apple.TextEdit",
				imk_range_mode = imk_mode,
			}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)

			testing.expect(t, send_ascii_string(ctrl, "kikai"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")

			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			testing.expect(t, send_ascii_string(ctrl, "desu"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会です")
			testing.expect(t, !fc.has_marked)
		}

		// 3. Undo then Escape twice (clears marked text and resets offset cleanly).
		{
			testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
			defer runtime_destroy()
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
				bundle_id      = "com.apple.TextEdit",
				imk_range_mode = imk_mode,
			}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)
			entry, _ := session_table_lookup(runtime_table(), id)

			testing.expect(t, send_ascii_string(ctrl, "kikai"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機会")

			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
			testing.expect_value(t, fake_client_text(&fc), "abcdeきかい")
			testing.expect(t, fc.has_marked)
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
			testing.expect_value(t, fake_client_text(&fc), "abcde")
			testing.expect(t, !fc.has_marked)
			testing.expect(t, !entry.has_marked_offset)

			// Subsequent composition works cleanly with zero offset.
			testing.expect(t, send_ascii_string(ctrl, "tennki"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde天気")
			testing.expect(t, !fc.has_marked)
		}

		// 4. Undo of a choice made in the candidate list + candidate anchor below focused segment after undo.
		{
			testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
			defer runtime_destroy()
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
				bundle_id      = "com.apple.TextEdit",
				imk_range_mode = imk_mode,
			}))
			defer fake_client_destroy(&fc)
			fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
			c := fake_client_table(&fc)
			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)

			testing.expect(t, send_ascii_string(ctrl, "kikai"))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))  // kikai (index 1 under Point 5)
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))  // 機械 (index 2)
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter})) // one-Return commit of 機械
			testing.expect_value(t, fake_client_text(&fc), "abcde機械")
			testing.expect(t, !fc.has_marked)

			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			// Reopen candidate list after undo: anchor req must use true document location 5, never shifted 7.
			fc.last_first_rect_req = NOT_FOUND_RANGE
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
			testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{5, 2})
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))  // kikai
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Down}))  // 機械
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "abcde機械")
			testing.expect(t, !fc.has_marked)
		}

		// 5. Undo in Kana mode with voiced kana (か + ゛ + っ + こ + う -> 学校).
		{
			testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
			defer runtime_destroy()
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "前", Fake_Client_Config{
				bundle_id      = "com.apple.TextEdit",
				imk_range_mode = imk_mode,
			}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			pool := NS.AutoreleasePool.alloc()->init()
			defer pool->drain()
			ctrl := create_controller_for_test()
			defer release_controller(ctrl)
			id := controller_session_id(ctrl)
			testing.expect(t, session_set_client_override(runtime_table(), id, &c))
			controller_activate(ctrl)
			controller_set_mode(ctrl, INPUT_MODE_KANA)

			testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11))) // か
			testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("@", 0x21))) // ゛ -> が
			testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("Z", 0x06, NSEVENT_MOD_SHIFT))) // っ
			testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("b", 0x0B))) // こ
			testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("4", 0x15))) // う -> 学校
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "前学校")
			testing.expect(t, !fc.has_marked)

			testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
			testing.expect(t, fc.has_marked)
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape})) // show raw reading: precomposed がっこう
			testing.expect_value(t, fake_client_text(&fc), "前がっこう")
			testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "前がっこう")
			testing.expect(t, !fc.has_marked)
		}

		// 6. Undo in the middle of a longer text and at its start, plus non-BMP characters before & after.
		{
			Pos_Case :: struct {
				initial:    string,
				cursor_u16: u32,
				want_mid:   string,
				want_final: string,
			}
			pos_cases := [?]Pos_Case{
				{"前置きです。後ろの文。", 6, "前置きです。機会後ろの文。", "前置きです。きかい後ろの文。"},
				{"後ろの文。", 0, "機会後ろの文。", "きかい後ろの文。"},
				{"😀前後🎉", 3, "😀前機会後🎉", "😀前きかい後🎉"},
			}
			for pc in pos_cases {
				testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
				defer runtime_destroy()
				fc: Fake_Client
				testing.expect(t, fake_client_init(&fc, pc.initial, Fake_Client_Config{
					bundle_id      = "com.apple.TextEdit",
					imk_range_mode = imk_mode,
				}))
				defer fake_client_destroy(&fc)
				fake_client_set_cursor_u16(&fc, pc.cursor_u16)
				c := fake_client_table(&fc)
				ctrl := create_controller_for_test()
				defer release_controller(ctrl)
				id := controller_session_id(ctrl)
				testing.expect(t, session_set_client_override(runtime_table(), id, &c))
				controller_activate(ctrl)

				testing.expect(t, send_ascii_string(ctrl, "kikai"))
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
				testing.expect_value(t, fake_client_text(&fc), pc.want_mid)

				testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
				testing.expect(t, fc.has_marked)
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
				testing.expect_value(t, fake_client_text(&fc), pc.want_final)
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
				testing.expect_value(t, fake_client_text(&fc), pc.want_final)
				testing.expect(t, !fc.has_marked)
			}
		}

		// 7. Equal texts ("いい" / "いい") and prefix texts in both directions ("おつ"/"おつかれ", "かめら"/"かめ").
		{
			Eq_Case :: struct {
				romaji:    string,
				committed: string,
				raw_kana:  string,
			}
			eq_cases := [?]Eq_Case{
				{"ii", "いい", "いい"},
				{"otsukare", "おつ", "おつかれ"},
				{"kame", "かめら", "かめ"},
			}
			for ec in eq_cases {
				testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
				defer runtime_destroy()
				fc: Fake_Client
				testing.expect(t, fake_client_init(&fc, "前後", Fake_Client_Config{
					bundle_id      = "com.apple.TextEdit",
					imk_range_mode = imk_mode,
				}))
				defer fake_client_destroy(&fc)
				fake_client_set_cursor_u16(&fc, 1)
				c := fake_client_table(&fc)
				ctrl := create_controller_for_test()
				defer release_controller(ctrl)
				id := controller_session_id(ctrl)
				testing.expect(t, session_set_client_override(runtime_table(), id, &c))
				controller_activate(ctrl)

				want_commit := strings.concatenate({"前", ec.committed, "後"})
				defer delete(want_commit)
				want_raw := strings.concatenate({"前", ec.raw_kana, "後"})
				defer delete(want_raw)

				testing.expect(t, send_ascii_string(ctrl, ec.romaji))
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
				testing.expect_value(t, fake_client_text(&fc), want_commit)

				testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
				testing.expect(t, fc.has_marked)
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
				testing.expect_value(t, fake_client_text(&fc), want_raw)
				testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
				testing.expect_value(t, fake_client_text(&fc), want_raw)
				testing.expect(t, !fc.has_marked)
			}
		}
	}

	// 8. Multi-segment candidate anchor after undo in IMK mode, plus offset clearing on focus change & new client.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		// "きょうはてんき" -> "今日は天気" (5 UTF-16 units), at {5, 5}.
		testing.expect(t, send_ascii_string(ctrl, "kyouhatennki"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "abcde今日は天気")

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(5))

		// Open candidate list on segment 0 ("今日は", 3 units) -> anchor at {5, 5}, then move to segment 1 ("天気", 2 units) -> anchor at {8, 2}.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{5, 5})
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Right}))
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{8, 2})
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape})) // close list, stay in composition with offset active
		testing.expect(t, entry.has_marked_offset)

		// Focus change commits cleanly and clears offset.
		controller_deactivate(ctrl)
		testing.expect_value(t, fake_client_text(&fc), "abcde今日は天気")
		testing.expect(t, !fc.has_marked)
		testing.expect(t, !entry.has_marked_offset)

		// New client clears any active offset immediately.
		controller_activate(ctrl)
		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.has_marked_offset)

		fc2: Fake_Client
		testing.expect(t, fake_client_init(&fc2, "other", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc2)
		c2 := fake_client_table(&fc2)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c2))
		_ = send_key(ctrl, engine.Key{kind = .Enter})
		testing.expect(t, !entry.has_marked_offset)
	}

	// 9. Indeterminate undo reconciliation in IMK mode: transient length failure stays indeterminate
	//    (never clearing text), then next key reconciles with offset +2 and commits cleanly.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "abcde機会")

		// Fail length only AFTER pre-read by throwing on length during undo -> indeterminate.
		fc.config.throw_on_length = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.undo_indeterminate)
		testing.expect_value(t, fake_client_text(&fc), "abcdeきかい") // never wiped!

		// Restore length and supply len_before (7) as captured on a client where only post-read failed.
		fc.config.throw_on_length = false
		entry.undo_len_before = 7
		entry.undo_has_len_before = true

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !entry.undo_indeterminate)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "abcde機会")
		testing.expect_value(t, entry.undo_commit_range, UTF16_Range{5, 2})
	}
}

@(test)
test_u5_undo_remarks_offset_clear_and_selection_composition :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)

	eng, err := engine.init(mock.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	_, reg_ok := register_controller_class()
	testing.expect(t, reg_ok)

	// 1. U4 low 1: committing after undo with Insert_Status.Unknown clears marked_loc_offset
	//    so the next composition on the same client starts without a stale offset (even at location 0).
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "abcde機会")

		// Undo establishes marked_loc_offset = +2.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(2))

		// Commit throws after mutation while post-call markedRange also throws -> Insert_Status.Unknown.
		fc.config.throw_after_insert_count = 1
		fc.config.throw_on_marked_range = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, entry.sess.comp.mode == .Empty)
		testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(0))
		testing.expect_value(t, fake_client_text(&fc), "abcde機会")

		// Re-enable reads and move cursor to offset 0 (< prior stale offset +2) without a focus change.
		// Starting a new composition must see offset 0, anchor at {0, 2}, and commit at {0, 2}.
		fc.config.throw_on_marked_range = false
		fake_client_set_cursor_u16(&fc, 0)
		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(0))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{0, 2})
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, fake_client_text(&fc), "機会abcde機会")
		testing.expect_value(t, entry.undo_commit_range, UTF16_Range{0, 2})
	}

	// 2. U4 low 1: commit-first rollover after undo whose insert resolves as .Unknown also clears
	//    the stale offset before the rolled-over composition sets its new mark.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(2))

		// Open candidate list, then type 'a' so rollover commits "機会" as .Unknown and starts "あ".
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		fc.config.throw_after_insert_count = 1
		fc.config.throw_on_marked_range = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(0))

		fc.config.throw_on_marked_range = false
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, fake_client_text(&fc), "abcde機会あ")
		testing.expect_value(t, entry.undo_commit_range, UTF16_Range{7, 1})
	}

	// 3. U4 low 1: any path leaving the composition empty (with pending_insert == 0) clears the offset,
	//    e.g. Backspace erasing all restored kana after undo or an empty session key step.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.has_marked_offset)

		// Erase all 3 restored kana ("きかい") via Backspace -> empty composition, offset cleared.
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
		testing.expect(t, entry.sess.comp.mode == .Empty)
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, entry.marked_loc_offset, i64(0))
		testing.expect_value(t, fake_client_text(&fc), "abcde")

		// Next composition starts cleanly with zero offset.
		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "abcde機会")
		testing.expect_value(t, entry.undo_commit_range, UTF16_Range{5, 2})
	}

	// 4. U4 low 2: starting a normal composition over a non-empty selection in imk_range_mode
	//    must keep offset 0, anchor the candidate list at the replaced selection start, and commit cleanly.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abXYZef", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 200, y = 400, w = 2, h = 18}
		fake_client_set_selection_u16(&fc, 2, 3) // select "XYZ"
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(runtime_table(), id, &c))
		controller_activate(ctrl)
		entry, _ := session_table_lookup(runtime_table(), id)

		testing.expect(t, send_ascii_string(ctrl, "kikai"))
		testing.expect_value(t, fc.imk_marked_offset, i64(0))
		testing.expect(t, !entry.has_marked_offset)
		testing.expect_value(t, fake_client_text(&fc), "abきかいef")
		fire_calm_pause_for_test(runtime_table())
		testing.expect_value(t, fake_client_text(&fc), "ab機会ef")
		raw_mr, mr_ok := c.marked_range(c.data)
		testing.expect(t, mr_ok)
		testing.expect_value(t, raw_mr, UTF16_Range{2, 2})

		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{2, 2})
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "ab機会ef")
		testing.expect_value(t, entry.undo_commit_range, UTF16_Range{2, 2})
	}
}

@(test)
test_live_english_both_input_modes :: proc(t: ^testing.T) {
	mock := build_test_mock_dict()
	defer test_mock_dict_destroy(&mock)
	eng, eerr := engine.init(mock.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	fc: Fake_Client
	if !testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"})) do return
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ctrl := create_controller_for_test()
	if !testing.expect(t, ctrl != nil) do return
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	if !testing.expect(t, session_set_client_override(runtime_table(), id, &client)) do return
	controller_activate(ctrl)

	hello := proc(c: rawptr) -> bool {
		word := "Hello"
		codes := [?]u16{4, 14, 37, 37, 31}
		for kc, i in codes {
			if !controller_send_key_event(c, make_raw_char_event(word[i:i+1], kc)) do return false
		}
		return true
	}
	for mode in ([?]string{INPUT_MODE_KANA, INPUT_MODE_JAPANESE}) {
		controller_set_mode(ctrl, mode)
		testing.expect(t, hello(ctrl))
		fire_calm_pause_for_test(runtime_table())
		testing.expect(t, fc.has_marked && strings.has_suffix(fake_client_text(&fc), "Hello"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc.has_marked && strings.has_suffix(fake_client_text(&fc), "Hello "))
	}
	testing.expect_value(t, fake_client_text(&fc), "Hello Hello ")
	controller_set_mode(ctrl, INPUT_MODE_KANA)
	testing.expect(t, hello(ctrl))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect_value(t, fake_client_text(&fc), "Hello Hello くいりりら")
	testing.expect(t, fc.has_marked)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)
	controller_set_mode(ctrl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctrl, "test"))
	fire_calm_pause_for_test(runtime_table())
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "test"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "Hello Hello くいりりらtest ")
	testing.expect(t, send_ascii_string(ctrl, "hellox"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Backspace}))
	fire_calm_pause_for_test(runtime_table())
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "hello"))
	fc.config.throw_on_insert_count = 1
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "Hello Hello くいりりらtest hello ")
	testing.expect(t, !fc.has_marked)

	testing.expect(t, send_ascii_string(ctrl, "keyboard"))
	fire_calm_pause_for_test(runtime_table())
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "keyboard"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, fc.has_marked && !strings.has_suffix(fake_client_text(&fc), "keyboard"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	entry, found := session_table_lookup(runtime_table(), id)
	if !testing.expect(t, found) do return
	testing.expect(t, entry.sess.english == engine.English_Word{})
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	fire_calm_pause_for_test(runtime_table())
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "今日"))
}

@(test)
test_likely_english :: proc(t: ^testing.T) {
	for w in ([?]string{"Hello", "OpenAI", "GitHub", "KEYBOARD", "test", "programming", "elephant", "computers"}) {
		testing.expect(t, likely_english(w), w)
	}
	for w in ([?]string{"", "a", "ka", "kyou", "kikai", "nihongo", "sake", "kana", "sushi", "arigatou", "kanji", "hoge", "dddfgh", "こんにちは"}) {
		testing.expect(t, !likely_english(w), w)
	}
}

@(test)
test_kana_shift_quote_and_review_fixes :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	// 1. Point 8: Shift + 0x27 in Kana mode gives '"' when event char is '"' (US keyboard),
	//    keeps 'ヶ' when event char is '*' (JIS keyboard), and does not disturb JIS Shift+2,
	//    unshifted 0x27 ('け'), Romaji mode, choose_digits, or fix_showing.
	us_quote, us_ok := translate_nsevent(make_raw_char_event("\"", 0x27, NSEVENT_MOD_SHIFT), true)
	testing.expect(t, us_ok && us_quote.r == '"' && !us_quote.jis_kana && us_quote.latin == '"')

	jis_ke, jis_ok := translate_nsevent(make_raw_char_event("*", 0x27, NSEVENT_MOD_SHIFT), true)
	testing.expect(t, jis_ok && jis_ke.r == 'ヶ' && jis_ke.jis_kana && jis_ke.latin == '*')

	jis_shift2, s2_ok := translate_nsevent(make_raw_char_event("\"", 0x13, NSEVENT_MOD_SHIFT), true)
	testing.expect(t, s2_ok && jis_shift2.r == 'ふ' && jis_shift2.jis_kana)

	// A US keyboard presented as JIS by Karabiner sends Option+Shift+quote for '"' in Kana mode only.
	opt_shift := NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT
	testing.expect(t, us_quote.kind == .Char && us_quote.mods == {.Shift})
	for ch in ([?]string{"Æ", "\""}) {
		remapped, rm_ok := translate_nsevent(make_raw_char_event(ch, KEYCODE_QUOTE, opt_shift), true)
		testing.expect(t, rm_ok && remapped == us_quote)

		// Caps Lock is ignored for Kana translation; Option+Shift+quote still produces '"' without .Option.
		caps_remapped, caps_ok := translate_nsevent(make_raw_char_event(ch, KEYCODE_QUOTE, opt_shift | NSEVENT_MOD_CAPS_LOCK), true)
		testing.expect(t, caps_ok && caps_remapped == us_quote)

		// choose_digits and fix_showing must not hijack Option+Shift+quote.
		dig_remapped, dig_ok := translate_nsevent(make_raw_char_event(ch, KEYCODE_QUOTE, opt_shift), true, choose_digits = true)
		testing.expect(t, dig_ok && dig_remapped == us_quote)
		fix_remapped, fix_ok := translate_nsevent(make_raw_char_event(ch, KEYCODE_QUOTE, opt_shift), true, fix_showing = true)
		testing.expect(t, fix_ok && fix_remapped == us_quote)
	}

	// Non-matching single characters on Option+Shift+quote keep raw rune and .Option; multi-scalar fails cleanly.
	for tc in ([?]struct {
		s: string,
		r: rune,
	}{{"™", '™'}, {"@", '@'}, {"2", '2'}}) {
		other, other_ok := translate_nsevent(make_raw_char_event(tc.s, KEYCODE_QUOTE, opt_shift), true)
		testing.expect(t, other_ok && other.kind == .Char && other.r == tc.r && other.mods == {.Option, .Shift} && !other.jis_kana && other.latin == 0)
	}
	_, multi_euro_ok := translate_nsevent(make_raw_char_event("Æa", KEYCODE_QUOTE, opt_shift), true)
	testing.expect(t, !multi_euro_ok)

	// Modifier mixes: Control / Command return .Pass_Mod; Option-only 0x27 keeps raw rune and .Option.
	ctrl_opt_shift, cos_ok := translate_nsevent(make_raw_char_event("Æ", KEYCODE_QUOTE, opt_shift | NSEVENT_MOD_CONTROL), true)
	testing.expect(t, cos_ok && ctrl_opt_shift.kind == .Pass_Mod && ctrl_opt_shift.mods == {.Control, .Option, .Shift})
	cmd_opt_shift, cmos_ok := translate_nsevent(make_raw_char_event("Æ", KEYCODE_QUOTE, opt_shift | NSEVENT_MOD_COMMAND), true)
	testing.expect(t, cmos_ok && cmd_opt_shift.kind == .Pass_Mod && cmd_opt_shift.mods == {.Command, .Option, .Shift})
	for tc in ([?]struct {
		s: string,
		r: rune,
	}{{"™", '™'}, {"Æ", 'Æ'}, {"\"", '"'}}) {
		opt_only, opt_only_ok := translate_nsevent(make_raw_char_event(tc.s, KEYCODE_QUOTE, NSEVENT_MOD_OPTION), true)
		testing.expect(t, opt_only_ok && opt_only.kind == .Char && opt_only.r == tc.r && opt_only.mods == {.Option} && !opt_only.jis_kana && opt_only.latin == 0)
	}

	// Romaji mode keeps 'Æ' (and '"') with {.Option, .Shift} and !jis_kana.
	euro, euro_ok := translate_nsevent(make_raw_char_event("Æ", KEYCODE_QUOTE, opt_shift), false)
	testing.expect(t, euro_ok && euro.kind == .Char && euro.r == 'Æ' && euro.mods == {.Option, .Shift} && !euro.jis_kana && euro.latin == 0)
	rom_opt_q, roq_ok := translate_nsevent(make_raw_char_event("\"", KEYCODE_QUOTE, opt_shift), false)
	testing.expect(t, roq_ok && rom_opt_q.kind == .Char && rom_opt_q.r == '"' && rom_opt_q.mods == {.Option, .Shift} && !rom_opt_q.jis_kana && rom_opt_q.latin == 0)

	unshifted_quote, uq_ok := translate_nsevent(make_raw_char_event("'", 0x27), true)
	testing.expect(t, uq_ok && unshifted_quote.r == 'け' && unshifted_quote.jis_kana)

	romaji_quote, rq_ok := translate_nsevent(make_raw_char_event("\"", 0x27, NSEVENT_MOD_SHIFT), false)
	testing.expect(t, rq_ok && romaji_quote.r == '"' && !romaji_quote.jis_kana)

	// Candidate digit 2 (unshifted) and fix_showing 'a' (unshifted) still work undisturbed.
	dig2, dig2_ok := translate_nsevent(make_raw_char_event("2", 0x13), true, choose_digits = true)
	testing.expect(t, dig2_ok && dig2.r == '2' && !dig2.jis_kana)
	fix_a, fix_a_ok := translate_nsevent(make_raw_char_event("a", 0x00), true, fix_showing = true)
	testing.expect(t, fix_a_ok && fix_a.r == 'a' && !fix_a.jis_kana)

	// 2. Full controller test for '"' at start, inside, end, twice in a row, beside English letters,
	//    and 'ヶ' reachable via conversion of け/か.
	extra := [?]Test_Dict_Entry{
		{"ちり", "地理", 3, 3, 1800},
		{"くいりりら", "くいりりら", 3, 3, 2000},
		{"か", "か", 5, 5, 900},
		{"か", "ヶ", 3, 3, 2500},
		{"け", "け", 3, 3, 1800},
		{"け", "ヶ", 3, 3, 2400},
	}
	mock := build_test_mock_dict(extra[:])
	defer test_mock_dict_destroy(&mock)
	eng, eerr := engine.init(mock.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	fc: Fake_Client
	if !testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"})) do return
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	if !testing.expect(t, ctrl != nil) do return
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	if !testing.expect(t, session_set_client_override(st, id, &client)) do return
	controller_activate(ctrl)
	controller_set_mode(ctrl, INPUT_MODE_KANA)

	send_us_quote := proc(c: rawptr) -> bool {
		return controller_send_key_event(c, make_raw_char_event("\"", 0x27, NSEVENT_MOD_SHIFT))
	}

	// Start, inside, end, twice in a row.
	testing.expect(t, send_us_quote(ctrl))
	testing.expect(t, send_us_quote(ctrl))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "\"\"")

	// Beside English letters: " + alt (choose al from seg 1) + " -> "alか"
	testing.expect(t, send_us_quote(ctrl))
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("a", 0x00))) // ち
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("l", 0x25))) // り
	testing.expect(t, send_us_quote(ctrl))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Right})) // focus ちり segment
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("2", 0x13))) // choose "al"
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "\"\"\"al\"")

	// ヶ remains reachable by converting け (unshifted 0x27).
	testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("'", 0x27))) // け
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	ke_cands, _ := engine.session_seg_candidates(&entry.sess)
	found_small_ke := false
	for c in ke_cands {
		if c.surface == "ヶ" do found_small_ke = true
	}
	testing.expect(t, found_small_ke)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))

	// 2b. End-to-end controller dispatch of Karabiner Option+Shift+0x27 ('Æ' and '"'):
	//     start/inside/end of composition, next to typed letters, candidate list,
	//     word columns (Option+Space and Option+Left), range panel (.Checking/.Showing/notice),
	//     and Romaji mode.
	{
		fc_k: Fake_Client
		if !testing.expect(t, fake_client_init(&fc_k, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"})) do return
		defer fake_client_destroy(&fc_k)
		c_k := fake_client_table(&fc_k)
		if !testing.expect(t, session_set_client_override(st, id, &c_k)) do return
		defer session_set_client_override(st, id, &client)
		controller_set_mode(ctrl, INPUT_MODE_KANA)

		send_karabiner_quote := proc(c: rawptr, ch := "Æ") -> bool {
			return controller_send_key_event(c, make_raw_char_event(ch, KEYCODE_QUOTE, NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT))
		}

		// Start, inside (between kana), and end of a composition (using both "Æ" and "\"").
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, send_karabiner_quote(ctrl, "\""))
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"")

		// Next to typed letters: " + al + " keeps segment "al" in Space and keeps English auto-switch off.
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("a", 0x00))) // ち
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("l", 0x25))) // り
		testing.expect(t, send_karabiner_quote(ctrl, "\""))
		testing.expect(t, entry.sess.english == engine.English_Word{})
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Right})) // focus ちり segment
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("2", u16(0x13)))) // choose "al"
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"")

		// Typing an English word ("hello") then Option+Shift+0x27 clears whole-composition English
		// auto-switch (model_off = true) while offering whole-composition `hello"` at slot 2 and
		// segment 0's `hello` at slot 3.
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("h", 0x04))) // く
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("e", 0x0E))) // い
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("l", 0x25))) // り
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("l", 0x25))) // り
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("o", 0x1F))) // ら
		testing.expect(t, entry.sess.english.matched)
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, entry.sess.english == engine.English_Word{})
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		hello_cands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(hello_cands) >= 3 && hello_cands[1].surface == "hello\"" && hello_cands[2].surface == "hello")
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("3", u16(0x14))))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"hello\"")

		// While candidate list is open: commits focused candidate (箸, index 2), does NOT pick digit 2 ("fd"),
		// closes panel, and starts a new '"' composition.
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, entry.sess.comp.mode == .Choose && panel.is_open(&st.cand_panel))
		hashi_cands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(hashi_cands) >= 3 && hashi_cands[1].surface == "fd" && hashi_cands[2].surface == "箸")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down})) // focus "fd" (index 1, digit 2)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down})) // focus 箸 (index 2, digit 3)
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect(t, entry.sess.comp.mode == .Edit && fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "\"")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"hello\"箸\"")

		// While word columns are open via Option+Space: commits word-column composition, closes panel, starts '"'.
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space, mods = {.Option}}))
		testing.expect(t, entry.sess.comp.mode == .Choose && entry.sess.words.count == 2 && entry.sess.words.by_word && panel.is_open(&st.cand_panel))
		// Column 0 in Kana mode has: 0=橋, 1="fdfd" (whole_comp), 2="fd", 3=箸.
		word_cands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(word_cands) >= 4 && word_cands[3].surface == "箸")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down})) // "fdfd"
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down})) // "fd"
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Down})) // preview 箸 in column 0
		testing.expect(t, send_karabiner_quote(ctrl, "\""))
		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect(t, entry.sess.words.count == 0 && entry.sess.comp.mode == .Edit && fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "\"")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"hello\"箸\"箸橋\"")

		// While word columns are open via Option+Left from Choose: same commit + panel close + '"'.
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Left, mods = {.Option}}))
		testing.expect(t, entry.sess.comp.mode == .Choose && entry.sess.words.count == 2 && entry.sess.words.by_word && panel.is_open(&st.cand_panel))
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect(t, entry.sess.words.count == 0 && entry.sess.comp.mode == .Edit && fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "\"")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"hello\"箸\"箸橋\"橋橋\"")

		// While range panel is open: .Checking, .Showing (matching selection), and notice_open all close and start '"'.
		entry.fix_state.sm.phase = .Checking
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, entry.fix_state.sm.phase == .Idle && fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "\"")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))

		end_u16, _ := utf16_len_of_utf8(fake_client_text(&fc_k))
		fc_k.sel_start_u16 = end_u16
		fc_k.sel_len_u16 = 0
		entry.fix_state.sm.phase = .Showing
		entry.fix_state.sm.count = 1
		entry.fix_state.expected_sel = UTF16_Range{location = u64(end_u16), length = 0}
		testing.expect(t, send_karabiner_quote(ctrl, "\""))
		testing.expect(t, entry.fix_state.sm.phase == .Idle && fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "\"")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))

		entry.fix_state.sm.phase = .Idle
		entry.fix_state.notice_open = true
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, !entry.fix_state.notice_open && fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "\"")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"hello\"箸\"箸橋\"橋橋\"\"\"\"")

		// Romaji mode keeps 'Æ' for Option+Shift+0x27 and commits 'Æ'.
		controller_set_mode(ctrl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_karabiner_quote(ctrl, "Æ"))
		testing.expect(t, fc_k.has_marked)
		testing.expect_value(t, host_marked_text(&fc_k), "Æ")
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !fc_k.has_marked)
		testing.expect_value(t, fake_client_text(&fc_k), "\"橋\"橋\"\"al\"hello\"箸\"箸橋\"橋橋\"\"\"\"Æ")
	}

	// 3. REVIEW.md #1: flush_pending_commit clears last_marked_text in the .Unknown branch.
	{
		fc_unk: Fake_Client
		testing.expect(t, fake_client_init(&fc_unk, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_unk)
		c_unk := fake_client_table(&fc_unk)
		testing.expect(t, session_set_client_override(st, id, &c_unk))
		controller_set_mode(ctrl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		fire_calm_pause_for_test(st)
		testing.expect(t, entry.has_last_marked)

		// Force .Unknown on insertText (throw + post-check unreadable).
		fc_unk.config.throw_on_insert_count = 1
		fc_unk.config.selected_range_not_found = true
		fc_unk.config.throw_on_length = true
		fc_unk.config.throw_on_marked_range = true
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect(t, !entry.has_last_marked)
		testing.expect_value(t, strings.to_string(entry.last_marked_text), "")
	}

	// 4. REVIEW.md #2: handle_session_undo uses raw reading in calm when client refuses converted mark.
	{
		fc_undo: Fake_Client
		testing.expect(t, fake_client_init(&fc_undo, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_undo)
		c_undo := fake_client_table(&fc_undo)
		testing.expect(t, session_set_client_override(st, id, &c_undo))

		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		fire_calm_pause_for_test(st)
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		// Own-choice learning is on by default; subtest 2 chose 箸 for はし in this session.
		testing.expect_value(t, fake_client_text(&fc_undo), "箸")

		// First setMarkedText during Undo restores raw reading "はし"; refuse the second
		// setMarkedText (converting "はし" -> "橋") via mutate_before_call.
		fc_undo.config.mutate_on_op = .Set_Marked_Text
		fc_undo.config.mutate_at_call = fc_undo.set_marked_calls + 2
		fc_undo.config.mutate_before_call = proc(f: ^Fake_Client) {
			f.config.throw_on_set_marked = true
		}
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Undo}))
		calm_buf: [128]u8
		calm_txt, cok := calm_render_current(entry, calm_buf[:])
		testing.expect(t, cok)
		testing.expect_value(t, calm_txt, "はし")
		fc_undo.config.throw_on_set_marked = false
		fc_undo.config.mutate_before_call = nil
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	}
}

@(private = "file")
g_part_a_source_id: string
@(private = "file")
g_part_a_source_calls: int
@(private = "file")
g_part_a_sync_ctrl: rawptr
@(private = "file")
g_part_a_sync_commit: bool

@(private = "file")
part_a_mock_input_source :: proc(buf: []u8) -> (id: string, ok: bool) {
	g_part_a_source_calls += 1
	if len(g_part_a_source_id) == 0 || len(g_part_a_source_id) > len(buf) {
		return "", false
	}
	copy(buf[:len(g_part_a_source_id)], transmute([]u8)g_part_a_source_id)
	return string(buf[:len(g_part_a_source_id)]), true
}

@(private = "file")
part_a_sync_select_cb :: proc(fc: ^Fake_Client, mode_id: string) {
	_ = fc
	if g_part_a_sync_ctrl == nil {
		return
	}
	if g_part_a_sync_commit {
		controller_commit(g_part_a_sync_ctrl)
	}
	controller_set_mode(g_part_a_sync_ctrl, mode_id)
}

@(test)
test_part_a_mode_sync_menu_restart_and_two_documents :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.is_secure_input = test_secure_hook
	g_test_secure = false
	g_part_a_source_id = ""
	g_part_a_source_calls = 0
	g_part_a_sync_ctrl = nil
	g_part_a_sync_commit = false
	defer {
		g_test_secure = false
		g_part_a_source_id = ""
		g_part_a_source_calls = 0
		g_part_a_sync_ctrl = nil
		g_part_a_sync_commit = false
	}

	// Default test runtime must NOT wire the real system input source.
	testing.expect(t, st.current_input_source == nil)

	check_menu_marks :: proc(t: ^testing.T, ctrl: rawptr, want: Input_Mode) {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		menu := controller_menu(ctrl)
		if !testing.expect(t, menu != nil) do return
		jp_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu), "itemWithTag:", NS.Integer(Menu_Tag.Mode_Japanese))
		ka_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu), "itemWithTag:", NS.Integer(Menu_Tag.Mode_Kana))
		rm_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu), "itemWithTag:", NS.Integer(Menu_Tag.Mode_Roman))
		if !testing.expect(t, jp_item != nil && ka_item != nil && rm_item != nil) do return
		testing.expect_value(t, intrinsics.objc_send(NS.Integer, (^NS.Object)(jp_item), "state"), NS.Integer(1 if want == .Romaji else 0))
		testing.expect_value(t, intrinsics.objc_send(NS.Integer, (^NS.Object)(ka_item), "state"), NS.Integer(1 if want == .Kana else 0))
		testing.expect_value(t, intrinsics.objc_send(NS.Integer, (^NS.Object)(rm_item), "state"), NS.Integer(1 if want == .Roman else 0))
	}

	click_mode_menu :: proc(t: ^testing.T, ctrl: rawptr, tag: Menu_Tag, via_dict := false) {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		menu := controller_menu(ctrl)
		if !testing.expect(t, menu != nil) do return
		item := intrinsics.objc_send(rawptr, (^NS.Object)(menu), "itemWithTag:", NS.Integer(tag))
		if !testing.expect(t, item != nil) do return
		if via_dict {
			cmd_key := command_menu_item_key()
			dict_cls := ObjC.objc_lookUpClass("NSDictionary")
			cmd_dict := intrinsics.objc_send(
				rawptr,
				(^NS.Object)(dict_cls),
				"dictionaryWithObject:forKey:",
				(^NS.Object)(item),
				(^NS.Object)(cmd_key),
			)
			controller_menu_action(ctrl, cmd_dict)
		} else {
			controller_menu_action(ctrl, item)
		}
	}

	// 1. Each menu item calls client selectInputMode:, works when client calls setValue: back
	//    synchronously (no loop) and when client never calls setValue: back, and updates checkmarks.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id            = "com.apple.TextEdit",
			on_select_input_mode = part_a_sync_select_cb,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		if !testing.expect(t, ctrl != nil) do return
		defer {
			controller_will_close(ctrl)
			release_controller(ctrl)
		}
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, ok := session_table_lookup(st, id)
		if !testing.expect(t, ok) do return

		// Synchronous setValue: callback inside selectInputMode: -> no loop, exact 1 call per click.
		g_part_a_sync_ctrl = ctrl
		g_part_a_sync_commit = false
		click_mode_menu(t, ctrl, .Mode_Kana, via_dict = true)
		testing.expect_value(t, fc.select_input_mode_calls, 1)
		testing.expect_value(t, fake_client_last_selected_mode(&fc), INPUT_MODE_KANA)
		testing.expect_value(t, entry.input_mode, Input_Mode.Kana)
		testing.expect(t, entry.sess.kana_mode)
		check_menu_marks(t, ctrl, .Kana)

		click_mode_menu(t, ctrl, .Mode_Roman)
		testing.expect_value(t, fc.select_input_mode_calls, 2)
		testing.expect_value(t, fake_client_last_selected_mode(&fc), INPUT_MODE_ROMAN)
		testing.expect_value(t, entry.input_mode, Input_Mode.Roman)
		testing.expect(t, !entry.sess.kana_mode)
		check_menu_marks(t, ctrl, .Roman)

		click_mode_menu(t, ctrl, .Mode_Japanese, via_dict = true)
		testing.expect_value(t, fc.select_input_mode_calls, 3)
		testing.expect_value(t, fake_client_last_selected_mode(&fc), INPUT_MODE_JAPANESE)
		testing.expect_value(t, entry.input_mode, Input_Mode.Romaji)
		check_menu_marks(t, ctrl, .Romaji)

		// Client accepts selectInputMode: but never calls setValue: back -> session still follows!
		g_part_a_sync_ctrl = nil
		click_mode_menu(t, ctrl, .Mode_Kana)
		testing.expect_value(t, fc.select_input_mode_calls, 4)
		testing.expect_value(t, fake_client_last_selected_mode(&fc), INPUT_MODE_KANA)
		testing.expect_value(t, entry.input_mode, Input_Mode.Kana)
		testing.expect(t, entry.sess.kana_mode)
		check_menu_marks(t, ctrl, .Kana)
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11))) // か
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "か")
	}

	// 2. Client that refuses selectInputMode: -> session follows anyway and keeps mode across re-activate.
	{
		st.current_input_source = part_a_mock_input_source
		g_part_a_source_id = INPUT_MODE_JAPANESE
		g_part_a_source_calls = 0

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                  = "com.apple.TextEdit",
			throw_on_select_input_mode = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		if !testing.expect(t, ctrl != nil) do return
		defer {
			controller_will_close(ctrl)
			release_controller(ctrl)
		}
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, ok := session_table_lookup(st, id)
		if !testing.expect(t, ok) do return

		click_mode_menu(t, ctrl, .Mode_Kana)
		testing.expect_value(t, fc.select_input_mode_calls, 1)
		testing.expect_value(t, entry.input_mode, Input_Mode.Kana)
		testing.expect(t, entry.sess.kana_mode)
		check_menu_marks(t, ctrl, .Kana)

		// Even though mock system source still reports Japanese, re-activation keeps explicit Kana.
		calls_before := g_part_a_source_calls
		controller_deactivate(ctrl)
		controller_activate(ctrl)
		testing.expect_value(t, g_part_a_source_calls, calls_before)
		testing.expect_value(t, entry.input_mode, Input_Mode.Kana)
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("t", 0x11))) // か
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "か")
	}

	// 3. Switching during a composition (committed ONCE, even when client synchronously fires
	//    commitComposition: and setValue:forTag:client: inside selectInputMode:).
	{
		st.current_input_source = nil
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id            = "com.apple.TextEdit",
			on_select_input_mode = part_a_sync_select_cb,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		if !testing.expect(t, ctrl != nil) do return
		defer {
			controller_will_close(ctrl)
			release_controller(ctrl)
		}
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, ok := session_table_lookup(st, id)
		if !testing.expect(t, ok) do return

		g_part_a_sync_ctrl = ctrl
		g_part_a_sync_commit = true
		testing.expect(t, send_ascii_string(ctrl, "kyou"))
		testing.expect(t, fc.has_marked)
		inserts_before := fc.insert_text_calls
		click_mode_menu(t, ctrl, .Mode_Kana)
		testing.expect_value(t, fc.insert_text_calls, inserts_before + 1)
		testing.expect_value(t, fc.select_input_mode_calls, 1)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日")
		testing.expect_value(t, entry.input_mode, Input_Mode.Kana)

		// Also with a refusing client while composing in Kana -> committed once, switches to Roman.
		g_part_a_sync_ctrl = nil
		fc.config.throw_on_select_input_mode = true
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("f", 0x03))) // は
		testing.expect(t, controller_send_key_event(ctrl, make_raw_char_event("d", 0x02))) // し
		testing.expect(t, fc.has_marked)
		inserts_before = fc.insert_text_calls
		click_mode_menu(t, ctrl, .Mode_Roman)
		testing.expect_value(t, fc.insert_text_calls, inserts_before + 1)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日橋")
		testing.expect_value(t, entry.input_mode, Input_Mode.Roman)
	}

	// 4. Activation after process restart in each mode (Japanese, Kana, Roman, and non-Konbu),
	//    later setValue: always wins, cost skipped after setValue:, and secure input skips lookup.
	{
		st.current_input_source = part_a_mock_input_source

		Restart_Case :: struct {
			source_id: string,
			want_mode: Input_Mode,
		}
		cases := [4]Restart_Case{
			{INPUT_MODE_JAPANESE, .Romaji},
			{INPUT_MODE_KANA, .Kana},
			{INPUT_MODE_ROMAN, .Roman},
			{"com.apple.keylayout.US", .Romaji},
		}
		for tc in cases {
			g_part_a_source_id = tc.source_id
			ctrl := create_controller_for_test()
			if !testing.expect(t, ctrl != nil) do return
			id := controller_session_id(ctrl)
			entry, ok := session_table_lookup(st, id)
			if testing.expect(t, ok) {
				// Already synced at creation, before activateServer:.
				testing.expect_value(t, entry.input_mode, tc.want_mode)
				testing.expect_value(t, entry.sess.kana_mode, tc.want_mode == .Kana)
				check_menu_marks(t, ctrl, tc.want_mode)
				controller_activate(ctrl)
				testing.expect_value(t, entry.input_mode, tc.want_mode)
				testing.expect_value(t, entry.sess.kana_mode, tc.want_mode == .Kana)
				check_menu_marks(t, ctrl, tc.want_mode)
			}
			controller_will_close(ctrl)
			release_controller(ctrl)
		}

		// Created while non-Konbu, then activated without setValue: when Konbu Kana is selected -> adopts Kana.
		// Then a later setValue: (Japanese) ALWAYS wins, and subsequent activations do not re-query TIS.
		g_part_a_source_id = "com.apple.keylayout.US"
		ctrl := create_controller_for_test()
		if !testing.expect(t, ctrl != nil) do return
		defer {
			controller_will_close(ctrl)
			release_controller(ctrl)
		}
		id := controller_session_id(ctrl)
		entry, ok := session_table_lookup(st, id)
		if !testing.expect(t, ok) do return
		testing.expect_value(t, entry.input_mode, Input_Mode.Romaji)

		g_part_a_source_id = INPUT_MODE_KANA
		controller_activate(ctrl)
		testing.expect_value(t, entry.input_mode, Input_Mode.Kana)
		testing.expect(t, entry.sess.kana_mode)
		check_menu_marks(t, ctrl, .Kana)

		controller_set_mode(ctrl, INPUT_MODE_JAPANESE)
		testing.expect_value(t, entry.input_mode, Input_Mode.Romaji)
		testing.expect(t, !entry.sess.kana_mode)
		check_menu_marks(t, ctrl, .Romaji)

		calls_after_set := g_part_a_source_calls
		controller_deactivate(ctrl)
		controller_activate(ctrl)
		testing.expect_value(t, g_part_a_source_calls, calls_after_set)
		testing.expect_value(t, entry.input_mode, Input_Mode.Romaji)

		// Under secure input: creation and activation do not query input source, and menu mode
		// switch makes zero selectInputMode: client calls.
		g_test_secure = true
		g_part_a_source_id = INPUT_MODE_KANA
		calls_sec := g_part_a_source_calls
		fc_sec: Fake_Client
		testing.expect(t, fake_client_init(&fc_sec, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_sec)
		c_sec := fake_client_table(&fc_sec)

		ctrl_sec := create_controller_for_test()
		if !testing.expect(t, ctrl_sec != nil) do return
		defer {
			controller_will_close(ctrl_sec)
			release_controller(ctrl_sec)
		}
		id_sec := controller_session_id(ctrl_sec)
		testing.expect(t, session_set_client_override(st, id_sec, &c_sec))
		controller_activate(ctrl_sec)
		testing.expect_value(t, g_part_a_source_calls, calls_sec)
		entry_sec, ok_sec := session_table_lookup(st, id_sec)
		if !testing.expect(t, ok_sec) do return
		testing.expect_value(t, entry_sec.input_mode, Input_Mode.Romaji)
		click_mode_menu(t, ctrl_sec, .Mode_Kana)
		testing.expect_value(t, fc_sec.select_input_mode_calls, 0)
		testing.expect_value(t, entry_sec.input_mode, Input_Mode.Kana)
		g_test_secure = false
	}

	// 5. Two documents with different modes: independent modes, typing, and per-session menu checkmarks.
	{
		st.current_input_source = part_a_mock_input_source
		g_part_a_source_id = INPUT_MODE_KANA

		fc1, fc2: Fake_Client
		testing.expect(t, fake_client_init(&fc1, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc1)
		testing.expect(t, fake_client_init(&fc2, "", Fake_Client_Config{bundle_id = "com.apple.Notes"}))
		defer fake_client_destroy(&fc2)
		c1 := fake_client_table(&fc1)
		c2 := fake_client_table(&fc2)

		ctrl1 := create_controller_for_test()
		ctrl2 := create_controller_for_test()
		if !testing.expect(t, ctrl1 != nil && ctrl2 != nil) do return
		defer {
			controller_will_close(ctrl1)
			release_controller(ctrl1)
			controller_will_close(ctrl2)
			release_controller(ctrl2)
		}
		id1 := controller_session_id(ctrl1)
		id2 := controller_session_id(ctrl2)
		testing.expect(t, session_set_client_override(st, id1, &c1))
		testing.expect(t, session_set_client_override(st, id2, &c2))

		controller_activate(ctrl1)
		controller_set_mode(ctrl1, INPUT_MODE_JAPANESE)
		controller_deactivate(ctrl1)

		controller_activate(ctrl2)
		controller_set_mode(ctrl2, INPUT_MODE_KANA)

		check_menu_marks(t, ctrl1, .Romaji)
		check_menu_marks(t, ctrl2, .Kana)

		// Type in doc 2 (Kana): 't' -> か.
		testing.expect(t, controller_send_key_event(ctrl2, make_raw_char_event("t", 0x11)))
		testing.expect(t, send_key(ctrl2, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc2), "か")

		// Switch focus back to doc 1 (Romaji): stays Romaji even though global source is Kana.
		controller_deactivate(ctrl2)
		controller_activate(ctrl1)
		check_menu_marks(t, ctrl1, .Romaji)
		check_menu_marks(t, ctrl2, .Kana)
		testing.expect(t, send_ascii_string(ctrl1, "ka"))
		testing.expect(t, send_key(ctrl1, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc1), "か")

		// Switch doc 2 via menu to Roman: doc 1 remains Romaji with its own checkmark.
		controller_deactivate(ctrl1)
		controller_activate(ctrl2)
		click_mode_menu(t, ctrl2, .Mode_Roman)
		check_menu_marks(t, ctrl2, .Roman)
		check_menu_marks(t, ctrl1, .Romaji)
		testing.expect_value(t, fake_client_last_selected_mode(&fc2), INPUT_MODE_ROMAN)
	}

	// Sub-case 5: Development (`.dev`) bundle identity accepts `.dev` mode IDs and emits `.dev` IDs on menu selection.
	{
		session_table_set_bundle_id(st, DEV_BUNDLE_ID)
		defer session_table_set_bundle_id(st, RELEASE_BUNDLE_ID)

		fc_dev: Fake_Client
		testing.expect(t, fake_client_init(&fc_dev, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_dev)
		c_dev := fake_client_table(&fc_dev)

		ctrl_dev := create_controller_for_test()
		if !testing.expect(t, ctrl_dev != nil) do return
		defer {
			controller_will_close(ctrl_dev)
			release_controller(ctrl_dev)
		}
		id_dev := controller_session_id(ctrl_dev)
		testing.expect(t, session_set_client_override(st, id_dev, &c_dev))

		controller_activate(ctrl_dev)
		controller_set_mode(ctrl_dev, INPUT_MODE_DEV_KANA)
		check_menu_marks(t, ctrl_dev, .Kana)

		click_mode_menu(t, ctrl_dev, .Mode_Roman)
		check_menu_marks(t, ctrl_dev, .Roman)
		testing.expect_value(t, fake_client_last_selected_mode(&fc_dev), INPUT_MODE_DEV_ROMAN)

		click_mode_menu(t, ctrl_dev, .Mode_Japanese)
		check_menu_marks(t, ctrl_dev, .Romaji)
		testing.expect_value(t, fake_client_last_selected_mode(&fc_dev), INPUT_MODE_DEV_JAPANESE)
	}
}

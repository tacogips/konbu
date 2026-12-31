#+test
#+build darwin
package imk

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import gtext "gekko:text"
import "konbu:core/dict"
import "konbu:core/fix"
import "konbu:core/request"
import "konbu:core/text"
import "konbu:correct"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:worker"

// ---------------------------------------------------------------------------
// Synthetic dictionary with full reverse index (value -> tokens) for S10 tests
// ---------------------------------------------------------------------------

@(private = "file")
Fix_Dict_Entry :: struct {
	key:   string,
	value: string,
	lid:   u16,
	rid:   u16,
	cost:  u16,
}

@(private = "file")
build_fix_test_dict :: proc() -> Test_Mock_Dict {
	entries := [?]Fix_Dict_Entry{
		// Multiple homophones per reading, including length-changing alternatives ("橋" vs "橋梁").
		{"あつい", "暑い", 3, 3, 2000},
		{"あつい", "厚い", 3, 3, 2100},
		{"あつい", "熱い", 3, 3, 2200},
		{"あつい", "あつい", 3, 3, 2300},
		{"ぼうし", "帽子", 3, 3, 2000},
		{"ぼうし", "防止", 3, 3, 2100},
		{"ぼうし", "紡糸", 3, 3, 2300},
		{"こうえん", "公園", 3, 3, 2000},
		{"こうえん", "講演", 3, 3, 2100},
		{"こうえん", "公演", 3, 3, 2200},
		{"こうえん", "後援", 3, 3, 2300},
		{"きかい", "機会", 3, 3, 2000},
		{"きかい", "機械", 3, 3, 2100},
		{"きかい", "奇怪", 3, 3, 2400},
		{"はし", "橋", 3, 3, 2000},
		{"はし", "箸", 3, 3, 2050},
		{"はし", "橋梁", 3, 3, 2150},
		{"はし", "端", 3, 3, 2200},
		// Context/connective words
		{"の", "の", 5, 5, 1000},
		{"が", "が", 5, 5, 1000},
		{"を", "を", 5, 5, 1000},
		{"に", "に", 5, 5, 1000},
		{"で", "で", 5, 5, 1000},
		{"と", "と", 5, 5, 1000},
		{"は", "は", 5, 5, 1000},
		{"。", "。", 6, 6, 500},
		{"なつ", "夏", 3, 3, 2000},
		{"しろい", "白い", 3, 3, 2000},
		{"あるく", "歩く", 3, 3, 2000},
		{"あるいた", "歩いた", 3, 3, 2000},
		{"しばふ", "芝生", 3, 3, 2000},
		{"きちょう", "貴重", 3, 3, 2000},
		{"のがした", "逃した", 3, 3, 2000},
		{"あ", "あ", 3, 3, 1500},
	}

	romaji := [?]struct { inp, out, carry: string }{
		{"a", "あ", ""},
		{"i", "い", ""},
		{"u", "う", ""},
		{"e", "え", ""},
		{"o", "お", ""},
		{"ka", "か", ""},
		{"ki", "き", ""},
		{"sa", "さ", ""},
		{"ha", "は", ""},
		{"shi", "し", ""},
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

	// Build complete reverse index: value_idx -> token indices (required by correct reading recovery).
	val_counts := make([]u32, int(val_count))
	defer delete(val_counts)
	for packed in m.tokens {
		tok := dict.unpack_token(packed)
		val_counts[tok.value_idx] += 1
	}
	m.value_tok_offsets = make([]u32, int(val_count) + 1)
	for vi in u32(0) ..< val_count {
		m.value_tok_offsets[vi + 1] = m.value_tok_offsets[vi] + val_counts[vi]
	}
	m.value_tok_indices = make([]u32, len(m.tokens))
	cursors := make([]u32, int(val_count))
	defer delete(cursors)
	copy(cursors, m.value_tok_offsets[:val_count])
	for packed, ti in m.tokens {
		tok := dict.unpack_token(packed)
		pos := cursors[tok.value_idx]
		m.value_tok_indices[pos] = u32(ti)
		cursors[tok.value_idx] = pos + 1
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

// ---------------------------------------------------------------------------
// Controlled mock model adapter for S10 range-correction tests
// ---------------------------------------------------------------------------

@(private = "file")
Fix_Mock_Ctrl :: struct {
	mu:                 sync.Mutex,
	cond:               sync.Cond,
	fits_calls:         int,
	fits_reject:        bool,
	score_calls:        int,
	in_flight:          int,
	max_in_flight:      int,
	fail_call:          int,     // 1-based call index returning .Failed (-1 = all fail)
	deadline_call:      int,     // 1-based call index returning .Deadline
	block_call:         int,     // 1-based call index that waits until block_released or cancel
	block_entered:      bool,
	block_released:     bool,
	advance_clock_call: int,     // 1-based call index that advances g_fix_test_clock_ns
	advance_clock_ns:   i64,
}

@(private = "file")
g_fix_mock_mu: sync.Mutex
@(private = "file")
g_fix_mock_slots: [8]^Fix_Mock_Ctrl
@(private = "file")
g_fix_test_clock_ns: i64 = 1_000_000_000
@(private = "file")
g_fix_test_secure: bool = false

@(private = "file")
fix_test_clock :: proc() -> i64 {
	return g_fix_test_clock_ns
}

@(private = "file")
fix_test_secure :: proc() -> bool {
	return g_fix_test_secure
}

@(private = "file")
fix_mock_register :: proc(ctrl: ^Fix_Mock_Ctrl) -> (key: string, slot: int) {
	keys := [8]string{"fm:0", "fm:1", "fm:2", "fm:3", "fm:4", "fm:5", "fm:6", "fm:7"}
	sync.mutex_lock(&g_fix_mock_mu)
	for i in 0 ..< len(g_fix_mock_slots) {
		if g_fix_mock_slots[i] == nil {
			g_fix_mock_slots[i] = ctrl
			sync.mutex_unlock(&g_fix_mock_mu)
			return keys[i], i
		}
	}
	sync.mutex_unlock(&g_fix_mock_mu)
	panic("fix mock registry full")
}

@(private = "file")
fix_mock_unregister :: proc(slot: int) {
	sync.mutex_lock(&g_fix_mock_mu)
	g_fix_mock_slots[slot] = nil
	sync.mutex_unlock(&g_fix_mock_mu)
}

@(private = "file")
fix_mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = allocator
	keys := [8]string{"fm:0", "fm:1", "fm:2", "fm:3", "fm:4", "fm:5", "fm:6", "fm:7"}
	sync.mutex_lock(&g_fix_mock_mu)
	defer sync.mutex_unlock(&g_fix_mock_mu)
	for k, i in keys {
		if dir == k && g_fix_mock_slots[i] != nil {
			return model.Handle(rawptr(g_fix_mock_slots[i])), .None
		}
	}
	return nil, .Not_Found
}

@(private = "file")
fix_mock_close :: proc(h: model.Handle) {
	_ = h
}

@(private = "file")
fix_mock_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "fix-mock", max_tokens = 256, backend = "mock", rank_deadline_ms = 200}
}

@(private = "file")
fix_mock_fits :: proc(h: model.Handle, r: model.Request) -> bool {
	_ = r
	ctrl := (^Fix_Mock_Ctrl)(h)
	if ctrl == nil {
		return true
	}
	sync.mutex_lock(&ctrl.mu)
	ctrl.fits_calls += 1
	reject := ctrl.fits_reject
	sync.mutex_unlock(&ctrl.mu)
	return !reject
}

// Scores candidate 0 (original) vs replacements with distinct gains so tests get:
// - 厚い -> 暑い (+4.5 nats: suggest only, NOT auto-eligible) and 熱い (+3.5 nats: 2nd alternative)
// - 防止 -> 帽子 (+7.0 nats: auto-eligible)
// - 講演 -> 公園 (+7.5 nats: auto-eligible) and 公演 (+4.0 nats: 2nd alternative)
// - 機械 -> 機会 (+7.0 nats: auto-eligible)
// - 橋 -> 橋梁 (+7.0 nats: auto-eligible, UTF-16 length +1) and 箸 (+4.0 nats: 2nd alternative)
@(private = "file")
fix_mock_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	ctrl := (^Fix_Mock_Ctrl)(h)
	if ctrl == nil {
		return .Failed
	}

	sync.mutex_lock(&ctrl.mu)
	ctrl.score_calls += 1
	call_idx := ctrl.score_calls
	ctrl.in_flight += 1
	if ctrl.in_flight > ctrl.max_in_flight {
		ctrl.max_in_flight = ctrl.in_flight
	}
	fail_call := ctrl.fail_call
	deadline_call := ctrl.deadline_call
	block_call := ctrl.block_call
	adv_call := ctrl.advance_clock_call
	adv_ns := ctrl.advance_clock_ns
	sync.mutex_unlock(&ctrl.mu)

	defer {
		sync.mutex_lock(&ctrl.mu)
		ctrl.in_flight -= 1
		sync.mutex_unlock(&ctrl.mu)
	}

	if block_call == call_idx {
		sync.mutex_lock(&ctrl.mu)
		ctrl.block_entered = true
		sync.cond_broadcast(&ctrl.cond)
		for !ctrl.block_released {
			if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
				sync.mutex_unlock(&ctrl.mu)
				return .Cancelled
			}
			sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, 5 * time.Millisecond)
		}
		sync.mutex_unlock(&ctrl.mu)
	}

	if adv_call == call_idx && adv_ns > 0 {
		g_fix_test_clock_ns += adv_ns
	}
	if fail_call == -1 || fail_call == call_idx {
		return .Failed
	}
	if deadline_call == call_idx {
		return .Deadline
	}

	if len(r.candidates) == 0 {
		return .Failed
	}
	orig := r.candidates[0]
	out[0] = model.Score{log_prob = -10.0, diverge_at = -1}
	for i in 1 ..< len(r.candidates) {
		cand := r.candidates[i]
		lp: f32 = -10.5
		if strings.contains(orig, "厚い") && strings.contains(cand, "暑い") {
			lp = -5.5 // +4.5 nats: suggest (>= 3.0), NOT auto (< 6.0)
		} else if strings.contains(orig, "厚い") && strings.contains(cand, "熱い") {
			lp = -6.5 // +3.5 nats: 2nd alternative
		} else if strings.contains(orig, "防止") && strings.contains(cand, "帽子") {
			lp = -3.0 // +7.0 nats: auto-eligible
		} else if strings.contains(orig, "講演") && strings.contains(cand, "公園") {
			lp = -2.5 // +7.5 nats: auto-eligible
		} else if strings.contains(orig, "講演") && strings.contains(cand, "公演") {
			lp = -6.0 // +4.0 nats: 2nd alternative
		} else if strings.contains(orig, "機械") && strings.contains(cand, "機会") {
			lp = -3.0 // +7.0 nats: auto-eligible
		} else if strings.contains(orig, "橋") && strings.contains(cand, "橋梁") {
			lp = -3.0 // +7.0 nats: auto-eligible, length changes 1 -> 2 UTF-16 units
		} else if strings.contains(orig, "橋") && strings.contains(cand, "箸") {
			lp = -6.0 // +4.0 nats: 2nd alternative
		}
		out[i] = model.Score{log_prob = lp, diverge_at = -1}
	}
	return .Done
}

@(private = "file")
make_fix_mock_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = "fix-mock",
		rank_deadline_ms = 200,
		open             = fix_mock_open,
		close            = fix_mock_close,
		info             = fix_mock_info,
		score            = fix_mock_score,
		fits             = fix_mock_fits,
	}
}

@(private = "file")
pump_until_fix_not_checking :: proc(entry: ^Session_Entry, timeout := 3 * time.Second) -> bool {
	dl := time.tick_add(time.tick_now(), timeout)
	for entry.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.002)
	}
	return entry.fix_state.sm.phase != .Checking
}

@(private = "file")
trigger_fix_menu_tag :: proc(ctrl: rawptr, tag: Menu_Tag) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	menu_obj := controller_menu(ctrl)
	if menu_obj == nil {
		return false
	}
	item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(tag))
	if item == nil || !intrinsics.objc_send(bool, (^NS.Object)(item), "isEnabled") {
		return false
	}
	controller_menu_action(ctrl, item)
	return true
}

@(private = "file")
send_ctrl_key :: proc(ctrl: rawptr, key: engine.Key) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ev := make_key_event(key)
	if ev == nil {
		return false
	}
	return controller_send_key_event(ctrl, ev, nil)
}

// ---------------------------------------------------------------------------
// 1. Menu command & shortcut, apply one, choose candidate, apply all, revert
// ---------------------------------------------------------------------------

@(test)
test_s10_menu_and_shortcut_apply_choose_all_and_revert :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		initial_model_name = "fix-mock",
		use_context        = true,
	}))

	orig_doc := "夏は厚い。白い防止と講演の芝生を歩いた。"
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, orig_doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 10, h = 20}
	fc.window_level = 100
	fake_client_set_selection_bytes(&fc, 0, u32(len(orig_doc)))
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctrl)
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)

	snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok && snap.model_state == request.Model.Ready)

	// A. Open via menu command "Check Selection".
	testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
	testing.expect(t, pump_until_fix_not_checking(entry))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
	testing.expect_value(t, int(entry.fix_state.sm.count), 3) // 厚い(suggest), 防止(auto), 講演(auto)
	testing.expect_value(t, st.panel_mode, Panel_Mode.Fix)
	testing.expect_value(t, panel.row_count(runtime_panel()), 3)

	// Row 0 shows "厚い → 暑い" with surrounding context, Japanese gain level, and key hint line.
	row0, has0 := panel.focused_row(runtime_panel())
	testing.expect(t, has0)
	testing.expect(t, strings.contains(row0.text, "厚い → 暑い"))
	testing.expect(t, strings.contains(row0.text, "夏は"))
	testing.expect(t, strings.contains(row0.annotation, TEXT_FIX_GAIN_MEDIUM) || strings.contains(row0.annotation, TEXT_FIX_GAIN_LOW))
	testing.expect_value(t, panel.current_hint(runtime_panel()), TEXT_FIX_KEY_HINT)

	// Offer (c): Press Right to choose 2nd alternative ("熱い") for finding 0, then Return to apply it!
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Right}))
	row0_alt, _ := panel.focused_row(runtime_panel())
	testing.expect(t, strings.contains(row0_alt.text, "厚い → 熱い"))
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "夏は熱い。白い防止と講演の芝生を歩いた。")

	// Offer (b): Press 'a' to apply all remaining eligible findings (防止->帽子, 講演->公園).
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	testing.expect_value(t, fake_client_text(&fc), "夏は熱い。白い帽子と公園の芝生を歩いた。")

	// Revert all with 'z' -> exact original document restored!
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'z'}))
	testing.expect_value(t, fake_client_text(&fc), orig_doc)

	// Now test offer (a): Down to finding 1 ("防止"), apply single suggestion with Return -> only 防止 changes.
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Down}))
	testing.expect_value(t, int(entry.fix_state.sm.cursor), 1)
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "夏は厚い。白い帽子と講演の芝生を歩いた。")

	// Revert and close with Escape.
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'z'}))
	testing.expect_value(t, fake_client_text(&fc), orig_doc)
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
	testing.expect(t, !panel.is_open(runtime_panel()))

	// B. Open via shortcut (Control + Shift + R) and apply all eligible (only 防止 & 講演; 厚い is not eligible!).
	fake_client_set_selection_bytes(&fc, 0, u32(len(orig_doc)))
	testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
	testing.expect(t, pump_until_fix_not_checking(entry))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
	testing.expect_value(t, int(entry.fix_state.sm.count), 3)

	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	// 厚い is NOT eligible so it must remain unchanged while 防止->帽子 and 講演->公園 are applied!
	testing.expect_value(t, fake_client_text(&fc), "夏は厚い。白い帽子と公園の芝生を歩いた。")

	// Clicking row 0 via panel click applies finding 0 ("厚い" -> "暑い").
	lay := panel.current_layout(runtime_panel())
	cx := f64(lay.row_rects[0].left) + f64(lay.row_rects[0].width) * 0.5
	cy := f64(lay.row_rects[0].top) + f64(lay.row_rects[0].height) * 0.5
	testing.expect(t, controller_click_panel(ctrl, cx, cy))
	testing.expect_value(t, fake_client_text(&fc), "夏は暑い。白い帽子と公園の芝生を歩いた。")

	// Revert all restores original document cleanly.
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'z'}))
	testing.expect_value(t, fake_client_text(&fc), orig_doc)
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	controller_will_close(ctrl)
}

// ---------------------------------------------------------------------------
// 2. 2,000-char multi-batch check, progress, one-at-a-time, and p99 <= 16 ms
// ---------------------------------------------------------------------------

@(test)
test_s10_2000_chars_batches_progress_and_p99_under_16ms :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	// Warm up one-time Metal shader compilation for the process (design 11.1: ~30 ms once per process).
	_ = ensure_session_panel(st)
	_ = panel.set_rows(&st.cand_panel, nil, -1, "warmup")
	_, _ = panel.show_cocoa(&st.cand_panel, panel.Rect{200, 400, 10, 20}, 101)
	panel.hide(&st.cand_panel)

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)

	// Queue results synchronously via a custom handoff so we can time every main-thread callback step directly!
	Queued_Res :: struct {
		res: ^worker.Result,
		cb:  worker.Result_Proc,
		ctx: rawptr,
	}
	Queue :: struct {
		mu:    sync.Mutex,
		items: [dynamic]Queued_Res,
	}
	@(static) g_q: ^Queue
	q := Queue{}
	defer {
		for item in q.items {
			worker.free_result(item.res)
		}
		delete(q.items)
	}
	g_q = &q
	defer { g_q = nil }

	q_handoff :: proc(res: ^worker.Result, cb: worker.Result_Proc, ctx: rawptr) {
		sync.mutex_lock(&g_q.mu)
		_, _ = append(&g_q.items, Queued_Res{res = res, cb = cb, ctx = ctx})
		sync.mutex_unlock(&g_q.mu)
	}

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		initial_model_name = "fix-mock",
		handoff            = q_handoff,
		use_context        = true,
	}))

	// Build a 2,000-character document of 100 sentences (20 chars each = 2,000 runes).
	unit := "夏は厚い。白い防止と講演の芝生を歩いた。" // 20 runes, 2 sentences
	doc_b: strings.Builder
	strings.builder_init(&doc_b)
	defer strings.builder_destroy(&doc_b)
	for _ in 0 ..< 100 {
		strings.write_string(&doc_b, unit)
	}
	doc2k := strings.to_string(doc_b)
	testing.expect_value(t, len(doc2k) > 2000, true)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, doc2k, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 10, h = 20}
	fc.window_level = 100
	fake_client_set_selection_bytes(&fc, 0, u32(len(doc2k)))
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctrl)
	entry, _ := session_table_lookup(st, id)

	snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok && snap.model_state == request.Model.Ready)

	step_ms := make([dynamic]f64, 0, 256)
	defer delete(step_ms)

	// Step 0: start check on 2,000 characters.
	t0 := time.tick_now()
	testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
	append(&step_ms, time.duration_milliseconds(time.tick_diff(t0, time.tick_now())))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Checking)

	saw_progress_text := strings.contains(panel.current_status(runtime_panel()), TEXT_FIX_CHECKING_PREFIX) &&
		strings.contains(panel.current_status(runtime_panel()), TEXT_FIX_CHECKING_SUFFIX)
	saw_mid_progress := false

	// Drain every batch callback one at a time on the main thread and measure each step.
	dl := time.tick_add(time.tick_now(), 15 * time.Second)
	for entry.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl) > 0 {
		item: Queued_Res
		has_item := false
		sync.mutex_lock(&q.mu)
		if len(q.items) > 0 {
			item = q.items[0]
			ordered_remove(&q.items, 0)
			has_item = true
		}
		sync.mutex_unlock(&q.mu)
		if !has_item {
			time.sleep(200 * time.Microsecond)
			continue
		}
		ts := time.tick_now()
		item.cb(item.res, item.ctx)
		append(&step_ms, time.duration_milliseconds(time.tick_diff(ts, time.tick_now())))

		if entry.fix_state.sm.phase == .Checking {
			st_str := panel.current_status(runtime_panel())
			if strings.contains(st_str, TEXT_FIX_CHECKING_PREFIX) && !strings.has_prefix(st_str, "確認中 0/") {
				saw_mid_progress = true
			}
		}
	}

	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
	testing.expect(t, saw_progress_text)
	testing.expect(t, saw_mid_progress)
	testing.expect(t, st.check_batches_published >= 100)
	testing.expect_value(t, mock.max_in_flight, 1) // strictly one batch at a time!
	testing.expect_value(t, int(entry.fix_state.sm.count), correct.MAX_FINDINGS) // capped at 32

	// Verify p99 of main-thread steps <= 16 ms (S10 acceptance #4).
	slice.sort(step_ms[:])
	p99_idx := (len(step_ms) * 99) / 100
	if p99_idx >= len(step_ms) {
		p99_idx = len(step_ms) - 1
	}
	testing.expect(t, step_ms[p99_idx] <= 16.0)

	// Apply all eligible and revert all cleanly on the 2,000-character document.
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	testing.expect(t, fake_client_text(&fc) != doc2k)
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'z'}))
	testing.expect_value(t, fake_client_text(&fc), doc2k)
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	controller_will_close(ctrl)
}

// ---------------------------------------------------------------------------
// 3. Failed batch, late batch, time budget, model change, typed key during check
// ---------------------------------------------------------------------------

@(test)
test_s10_failed_late_budget_model_change_and_typed_key :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	doc := "夏は厚い。白い防止と講演の芝生を歩いた。貴重な機械を逃した。" // 3 sentences

	// 3a. Single failed batch (batch 1 fails, batches 2 & 3 succeed) -> incomplete status, later findings kept.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		mock := Fix_Mock_Ctrl{fail_call = 1}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		testing.expect_value(t, entry.fix_state.sm.missed, u16(1))
		testing.expect(t, entry.fix_state.sm.count >= 2) // findings from sentences 2 & 3 preserved
		status := panel.current_status(runtime_panel())
		testing.expect(t, strings.contains(status, "未完了"))
		testing.expect(t, strings.contains(status, "2/3区間を確認"))
		controller_will_close(ctrl)
	}

	// 3b. Late batch (batch 1 returns .Deadline, batches 2 & 3 succeed) -> incomplete, later findings kept.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		mock := Fix_Mock_Ctrl{deadline_call = 1}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		testing.expect_value(t, entry.fix_state.sm.missed, u16(1))
		testing.expect(t, entry.fix_state.sm.count >= 2)
		status := panel.current_status(runtime_panel())
		testing.expect(t, strings.contains(status, "未完了"))
		testing.expect(t, strings.contains(status, "2/3区間を確認"))
		controller_will_close(ctrl)
	}

	// 3c. End of 15 s time budget after part 0 -> stops early, panel shows "1/3区間を確認".
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()
		g_fix_test_clock_ns = 1_000_000_000
		st.now_mono_ns = fix_test_clock

		mock := Fix_Mock_Ctrl{
			advance_clock_call = 1,
			advance_clock_ns   = 16_000_000_000, // jump 16 s > 15 s total budget
		}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		testing.expect_value(t, st.check_batches_published, u64(1)) // stopped after part 0!
		testing.expect_value(t, int(entry.fix_state.sm.count), 1)   // finding from part 0 kept
		status := panel.current_status(runtime_panel())
		testing.expect(t, strings.contains(status, "中断"))
		testing.expect(t, strings.contains(status, "1/3区間を確認"))
		controller_will_close(ctrl)
	}

	// 3d. Model change during check -> stops early and reports "1/3区間を確認".
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		mock := Fix_Mock_Ctrl{block_call = 2}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		// Wait until batch 1 finishes and batch 2 is blocked inside worker.score.
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.002)
			sync.mutex_lock(&mock.mu)
			entered := mock.block_entered
			sync.mutex_unlock(&mock.mu)
			if entered {
				break
			}
		}
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Checking)

		// Reload model while batch 2 is running -> check stops early immediately.
		testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key}, "reloaded"), worker.Error.None)
		sync.mutex_lock(&mock.mu)
		mock.block_released = true
		sync.cond_broadcast(&mock.cond)
		sync.mutex_unlock(&mock.mu)
		pump_main_runloop(0.02)

		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		status := panel.current_status(runtime_panel())
		testing.expect(t, strings.contains(status, "中断"))
		testing.expect(t, strings.contains(status, "1/3区間を確認"))
		controller_will_close(ctrl)
	}

	// 3e. Key typed during check -> ends check cleanly and types normally into a new composition.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		mock := Fix_Mock_Ctrl{block_call = 1}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			sync.mutex_lock(&mock.mu)
			entered := mock.block_entered
			sync.mutex_unlock(&mock.mu)
			if entered {
				break
			}
			time.sleep(1 * time.Millisecond)
		}
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Checking)

		// User types 'a' during the check -> check ends immediately, panel closes, 'あ' is composed!
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect(t, fc.has_marked)

		sync.mutex_lock(&mock.mu)
		mock.block_released = true
		sync.cond_broadcast(&mock.cond)
		sync.mutex_unlock(&mock.mu)
		pump_main_runloop(0.02)

		// Commit 'あ' and confirm check stayed closed.
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		controller_will_close(ctrl)
	}
}

// ---------------------------------------------------------------------------
// 4. Focus change, new selection, no model, and secure input
// ---------------------------------------------------------------------------

@(test)
test_s10_focus_change_new_selection_no_model_and_secure_input :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	doc := "白い防止と講演の芝生を歩いた。"

	// 4a. Without a model, panel says no check is possible and offers nothing.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect(t, entry.fix_state.notice_open)
		testing.expect_value(t, panel.row_count(runtime_panel()), 0)
		testing.expect(t, strings.contains(panel.current_status(runtime_panel()), TEXT_FIX_NO_MODEL))
		testing.expect_value(t, fc.insert_text_calls, 0)

		// Escape closes the notice cleanly.
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
		testing.expect(t, !entry.fix_state.notice_open)
		testing.expect(t, !panel.is_open(runtime_panel()))
		controller_will_close(ctrl)
	}

	// 4a2. U4: On a notice-only check panel (no model, no findings, too long, no doc access),
	//      unmodified a, z, Return, and Escape close the notice and are consumed so selected
	//      text is not replaced (in both Romaji and Kana modes); modified/other keys close
	//      and pass on as before; the hint line stays TEXT_FIX_KEY_HINT_NOTICE.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)

		// Unmodified a, z, Return, Escape close and are consumed in Romaji mode.
		consumed_keys := [?]engine.Key{
			{kind = .Char, r = 'a'},
			{kind = .Char, r = 'z'},
			{kind = .Enter},
			{kind = .Escape},
		}
		for k in consumed_keys {
			testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
			testing.expect(t, entry.fix_state.notice_open)
			testing.expect_value(t, panel.current_hint(runtime_panel()), TEXT_FIX_KEY_HINT_NOTICE)
			testing.expect(t, send_ctrl_key(ctrl, k))
			testing.expect(t, !entry.fix_state.notice_open)
			testing.expect(t, !panel.is_open(runtime_panel()))
			testing.expect_value(t, fake_client_text(&fc), doc)
			testing.expect(t, !fc.has_marked)
		}

		// Kana mode: physical unshifted a (0x00), z (0x06), and Return close and are consumed
		// instead of typing ち / つ / newline over the selection.
		controller_set_mode(ctrl, INPUT_MODE_KANA)
		kana_consumed := [?]struct{ chars: string, kc: u16 }{
			{"a", KEYCODE_A},
			{"z", KEYCODE_Z},
			{"\r", KEYCODE_RETURN},
		}
		for ev_spec in kana_consumed {
			testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
			testing.expect(t, entry.fix_state.notice_open)
			testing.expect_value(t, panel.current_hint(runtime_panel()), TEXT_FIX_KEY_HINT_NOTICE)
			ev := make_raw_char_event(ev_spec.chars, ev_spec.kc, 0)
			testing.expect(t, controller_send_key_event(ctrl, ev))
			testing.expect(t, !entry.fix_state.notice_open)
			testing.expect(t, !panel.is_open(runtime_panel()))
			testing.expect_value(t, fake_client_text(&fc), doc)
			testing.expect(t, !fc.has_marked)
		}
		controller_set_mode(ctrl, INPUT_MODE_JAPANESE)

		// Modified a/z/Return (Command+a, Control+z, Shift+Return) close the notice and pass on.
		passed_mod_keys := [?]engine.Key{
			{kind = .Pass_Mod, r = 'a', mods = {.Command}},
			{kind = .Pass_Mod, r = 'z', mods = {.Control}},
			{kind = .Enter, mods = {.Shift}},
		}
		for mk in passed_mod_keys {
			testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
			testing.expect(t, entry.fix_state.notice_open)
			testing.expect(t, !send_ctrl_key(ctrl, mk))
			testing.expect(t, !entry.fix_state.notice_open)
			testing.expect_value(t, fake_client_text(&fc), doc)
		}

		// Another letter key (e.g. 'k') closes the notice and begins normal typing (not swallowed).
		testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
		testing.expect(t, entry.fix_state.notice_open)
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'k'}))
		testing.expect(t, !entry.fix_state.notice_open)
		testing.expect(t, fc.has_marked)
		controller_will_close(ctrl)
	}

	// 4b. Focus change and external selection change both end the flow with 0 replacements.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()
		g_fix_test_secure = false
		st.is_secure_input = fix_test_secure

		mock := Fix_Mock_Ctrl{}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, _ := session_table_lookup(st, id)
		_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok)

		// Open findings, then focus loss (deactivateServer:) ends the flow and hides panel.
		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		controller_deactivate(ctrl)
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect_value(t, fc.insert_text_calls, 0)

		// Reactivate, open findings, then change selection externally -> Return ends flow with 0 writes.
		controller_activate(ctrl)
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)

		fake_client_set_selection_u16(&fc, 0, 2) // new selection!
		_ = send_ctrl_key(ctrl, engine.Key{kind = .Enter})
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect(t, !panel.is_open(runtime_panel()))
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), doc)

		// Secure input blocks check start with 0 reads/writes.
		g_fix_test_secure = true
		reads_before := fc.string_from_calls
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		testing.expect(t, !send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect_value(t, fc.string_from_calls, reads_before)
		testing.expect_value(t, fc.insert_text_calls, 0)
		g_fix_test_secure = false
		controller_will_close(ctrl)
	}
}

// ---------------------------------------------------------------------------
// 5. Untrusted clients (ignore range, no access, Office, shorter/unwritten,
//    external mutation between calls) & emoji / non-BMP characters
// ---------------------------------------------------------------------------

@(test)
test_s10_untrusted_clients_and_non_bmp_emoji :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
	}))

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	controller_activate(ctrl)
	entry, _ := session_table_lookup(st, id)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// 5a. No document access & Office exclusion: never calls selectedRange on Word/Excel/PowerPoint, 0 writes.
	{
		doc := "白い防止と講演の芝生を歩いた。"
		for bid in ([?]string{"com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint"}) {
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = bid}))
			defer fake_client_destroy(&fc)
			fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
			c := fake_client_table(&fc)
			_ = session_set_client_override(st, id, &c)

			testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
			testing.expect_value(t, fc.selected_range_calls, 0)
			testing.expect_value(t, fc.insert_text_calls, 0)
			testing.expect_value(t, fake_client_text(&fc), doc)
			testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
		}

		fc_no: Fake_Client
		testing.expect(t, fake_client_init(&fc_no, doc, Fake_Client_Config{bundle_id = "com.example.NoAccess", no_document_access = true}))
		defer fake_client_destroy(&fc_no)
		c_no := fake_client_table(&fc_no)
		_ = session_set_client_override(st, id, &c_no)
		testing.expect(t, trigger_fix_menu_tag(ctrl, .Check_Selection))
		testing.expect_value(t, fc_no.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc_no), doc)
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	// 5b. Client returning shorter range or unwritten actualRange: refuses before any write.
	{
		doc := "白い防止と講演の芝生を歩いた。"
		for cfg in ([?]Fake_Client_Config{
			{bundle_id = "com.example.Short", shorter_range_limit = 4},
			{bundle_id = "com.example.Unwritten", unwritten_actual_range = true},
		}) {
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, doc, cfg))
			defer fake_client_destroy(&fc)
			fc.first_rect = Rect{200, 400, 10, 20}
			fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
			c := fake_client_table(&fc)
			_ = session_set_client_override(st, id, &c)

			testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
			testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
			testing.expect_value(t, fc.insert_text_calls, 0)
			testing.expect_value(t, fake_client_text(&fc), doc)
			testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
		}
	}

	// 5c. Client ignoring replacementRange: post-check stops run on finding 1 (no 2nd write attempted),
	//     and panel status reports which finding failed.
	{
		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{
			bundle_id                = "com.example.IgnoresRange",
			ignore_replacement_range = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, int(entry.fix_state.sm.count), 2)

		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		// Stopped after finding 1 failed post-verification: finding 2 was NEVER written!
		testing.expect_value(t, fc.insert_text_calls, 1)
		testing.expect(t, fix_has_bit(entry.fix_state.sm.skipped, 0))
		testing.expect(t, !fix_has_bit(entry.fix_state.sm.applied, 1))
		testing.expect(t, strings.contains(panel.current_status(runtime_panel()), "候補1の置換に失敗"))
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	// 5d. Client mutating text externally between finding 1 and finding 2 during apply_all_eligible,
	//     and before revert: finding 1 is applied, finding 2 fails read-back and is skipped with
	//     external edit intact; revert refuses to overwrite an externally modified finding!
	{
		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		saved_sel_start := fc.sel_start_u16
		saved_sel_len := fc.sel_len_u16
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, int(entry.fix_state.sm.count), 2)

		// Mutate "講演" -> "広場" in-place keeping selection span [0, 15) intact so apply_all_eligible runs.
		pos := strings.index(fake_client_text(&fc), "講演")
		testing.expect(t, pos >= 0)
		if pos >= 0 {
			_ = fake_client_replace_external_bytes(&fc, u32(pos), u32(len("講演")), "広場")
			fake_client_set_selection_u16(&fc, saved_sel_start, saved_sel_len)
		}
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		// Finding 0 ("防止" -> "帽子") succeeded; finding 1 ("講演") failed pre-read so "広場" is preserved!
		testing.expect_value(t, fake_client_text(&fc), "白い帽子と広場の芝生を歩いた。")
		testing.expect(t, fix_has_bit(entry.fix_state.sm.applied, 0))
		testing.expect(t, fix_has_bit(entry.fix_state.sm.skipped, 1))
		testing.expect(t, strings.contains(panel.current_status(runtime_panel()), "候補2の置換に失敗"))

		// Now mutate finding 0 ("帽子" -> "頭巾") keeping cursor intact, then press 'z' (revert):
		// pre-read catches the mismatch and refuses to overwrite "頭巾"!
		cur_sel_s := fc.sel_start_u16
		cur_sel_l := fc.sel_len_u16
		pos0 := strings.index(fake_client_text(&fc), "帽子")
		testing.expect(t, pos0 >= 0)
		if pos0 >= 0 {
			_ = fake_client_replace_external_bytes(&fc, u32(pos0), u32(len("帽子")), "頭巾")
			fake_client_set_selection_u16(&fc, cur_sel_s, cur_sel_l)
		}
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'z'}))
		testing.expect_value(t, fake_client_text(&fc), "白い頭巾と広場の芝生を歩いた。")
		testing.expect(t, strings.contains(panel.current_status(runtime_panel()), "候補1の復元に失敗"))
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	// 5e. Emoji & non-BMP CJK Ext B characters with length-changing replacement ("橋" -> "橋梁") + revert.
	{
		doc := "😀🎉橋と講演と貴重な機械を逃した𠀋。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		testing.expect_value(t, int(entry.fix_state.sm.count), 3) // 橋->橋梁 (+1 u16), 講演->公園, 機械->機会

		// Apply all eligible: verifies core/text.shift_range shifts post-emoji ranges past +1 UTF-16 delta!
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, fake_client_text(&fc), "😀🎉橋梁と公園と貴重な機会を逃した𠀋。")

		// Revert all: shifts back -1 UTF-16 delta and restores exact non-BMP document!
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'z'}))
		testing.expect_value(t, fake_client_text(&fc), doc)
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	controller_will_close(ctrl)
}

// ---------------------------------------------------------------------------
// 6. Regression tests for review findings H1, M1, M2, M3, L1, L2
// ---------------------------------------------------------------------------

@(private = "file")
Fix_Reentrant_Hook :: struct {
	base:                Client,
	fc:                  ^Fake_Client,
	ctrl:                rawptr,
	armed:               bool,
	triggered:           bool,
	calls_after_trigger: int,
	string_calls:        int,
	insert_calls:        int,
	trigger_string_at:   int, // 1-based string_from_range call while armed
	trigger_insert_at:   int, // 1-based insert_text call while armed
	on_trigger:          proc(h: ^Fix_Reentrant_Hook),
}

@(private = "file")
fix_hook_note_call :: proc(h: ^Fix_Reentrant_Hook) {
	if h.triggered {
		h.calls_after_trigger += 1
	}
}

@(private = "file")
fix_hook_fire :: proc(h: ^Fix_Reentrant_Hook) {
	if h.triggered || h.on_trigger == nil {
		return
	}
	h.triggered = true
	h.on_trigger(h)
}

@(private = "file")
fix_hook_supports_property :: proc(data: rawptr, prop: u32) -> (bool, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.supports_property(h.base.data, prop)
}

@(private = "file")
fix_hook_bundle_identifier :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.bundle_identifier(h.base.data, allocator)
}

@(private = "file")
fix_hook_selected_range :: proc(data: rawptr) -> (UTF16_Range, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.selected_range(h.base.data)
}

@(private = "file")
fix_hook_marked_range :: proc(data: rawptr) -> (UTF16_Range, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.marked_range(h.base.data)
}

@(private = "file")
fix_hook_string_from_range :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	res, ok := h.base.string_from_range(h.base.data, req, allocator)
	if h.armed && !h.triggered {
		h.string_calls += 1
		if h.trigger_string_at > 0 && h.string_calls == h.trigger_string_at {
			fix_hook_fire(h)
		}
	}
	return res, ok
}

@(private = "file")
fix_hook_insert_text :: proc(data: rawptr, txt: string, rep: UTF16_Range) -> bool {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	ok := h.base.insert_text(h.base.data, txt, rep)
	if h.armed && !h.triggered {
		h.insert_calls += 1
		if h.trigger_insert_at > 0 && h.insert_calls == h.trigger_insert_at {
			fix_hook_fire(h)
		}
	}
	return ok
}

@(private = "file")
fix_hook_set_marked_text :: proc(data: rawptr, txt: string, sel: UTF16_Range, rep: UTF16_Range) -> bool {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.set_marked_text(h.base.data, txt, sel, rep)
}

@(private = "file")
fix_hook_window_level :: proc(data: rawptr) -> (i32, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.window_level(h.base.data)
}

@(private = "file")
fix_hook_first_rect :: proc(data: rawptr, req: UTF16_Range) -> (Rect, UTF16_Range, bool) {
	h := (^Fix_Reentrant_Hook)(data)
	fix_hook_note_call(h)
	return h.base.first_rect(h.base.data, req)
}

@(private = "file")
fix_hook_client :: proc(h: ^Fix_Reentrant_Hook) -> Client {
	return Client{
		data              = h,
		supports_property = fix_hook_supports_property,
		bundle_identifier = fix_hook_bundle_identifier,
		selected_range    = fix_hook_selected_range,
		marked_range      = fix_hook_marked_range,
		string_from_range = fix_hook_string_from_range,
		insert_text       = fix_hook_insert_text,
		set_marked_text   = fix_hook_set_marked_text,
		window_level      = fix_hook_window_level,
		first_rect        = fix_hook_first_rect,
	}
}

@(private = "file")
send_raw_keydown :: proc(ctrl: rawptr, kc: u16, chars_str: string, flags: NS.UInteger = 0) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	cls := (^NS.Object)(ObjC.objc_lookUpClass("NSEvent"))
	if cls == nil {
		return false
	}
	ns_chars := (^NS.Object)(nsstring_autoreleased(chars_str))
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
	if ev == nil {
		return false
	}
	return controller_send_key_event(ctrl, rawptr(ev), nil)
}

// H1 regression: reentrant inputControllerWillClose inside string_from_range (left/right guard
// pre-read) and insert_text during replace_exact must not UAF or make post-close client calls.
@(test)
test_s10_h1_close_during_replace_exact_asan :: proc(t: ^testing.T) {
	h1_alloc := context.allocator
	when .Address in ODIN_SANITIZER_FLAGS {
		h1_alloc = runtime.heap_allocator()
	}

	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view, allocator = h1_alloc)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)
	defer runtime_destroy()

	// Case A: controller_will_close fires inside string_from_range during replace_exact's
	// guard pre-read (call 3 after armed: call 1 = run_fix_apply_steps verify_exact,
	// call 2 = replace_exact pre verify_exact, call 3 = replace_exact left_guard read).
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = h1_alloc, panel_unattended = true))
		st := runtime_table()

		mock := Fix_Mock_Ctrl{}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)

		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
			initial_model_name = "fix-mock",
			use_context        = true,
		}))

		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		hook := Fix_Reentrant_Hook{
			base              = fake_client_table(&fc),
			fc                = &fc,
			ctrl              = ctrl,
			trigger_string_at = 3,
			on_trigger        = proc(h: ^Fix_Reentrant_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		c := fix_hook_client(&hook)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, found := session_table_lookup(st, id)
		testing.expect(t, found)
		snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok && snap.model_state == request.Model.Ready)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)

		hook.armed = true
		_ = send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'})
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), doc)
		testing.expect_value(t, len(st.entries), 0)
		testing.expect(t, !panel.is_open(runtime_panel()))
	}

	// Case B: controller_will_close fires inside insert_text during replace_exact.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, allocator = h1_alloc, panel_unattended = true))
		st := runtime_table()

		mock := Fix_Mock_Ctrl{}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)

		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
			initial_model_name = "fix-mock",
			use_context        = true,
		}))

		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))

		ctrl := create_controller_for_test()
		id := controller_session_id(ctrl)
		hook := Fix_Reentrant_Hook{
			base              = fake_client_table(&fc),
			fc                = &fc,
			ctrl              = ctrl,
			trigger_insert_at = 1,
			on_trigger        = proc(h: ^Fix_Reentrant_Hook) {
				controller_will_close(h.ctrl)
				release_controller(h.ctrl)
				h.ctrl = nil
			},
		}
		c := fix_hook_client(&hook)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, found := session_table_lookup(st, id)
		testing.expect(t, found)
		snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok && snap.model_state == request.Model.Ready)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)

		hook.armed = true
		_ = send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'})
		testing.expect(t, hook.triggered)
		testing.expect_value(t, hook.calls_after_trigger, 0)
		testing.expect_value(t, fc.insert_text_calls, 1)
		testing.expect_value(t, len(st.entries), 0)
		testing.expect(t, !panel.is_open(runtime_panel()))
	}
}

// M1 regression: reentrant focus loss (deactivateServer:) during finding 1 of apply_all_eligible
// stops before finding 2 (insert_text_calls == 1, fx.sm.phase == .Idle), and reentrant focus loss
// during start_check_inside_callback client reads aborts starting the check.
@(test)
test_s10_m1_reentrant_deactivate_stops_apply_and_start :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		initial_model_name = "fix-mock",
		use_context        = true,
	}))

	// Case A: controller_deactivate fires during finding 1's insert_text in apply_all_eligible.
	{
		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		hook := Fix_Reentrant_Hook{
			base              = fake_client_table(&fc),
			fc                = &fc,
			ctrl              = ctrl,
			trigger_insert_at = 1,
			on_trigger        = proc(h: ^Fix_Reentrant_Hook) {
				controller_deactivate(h.ctrl)
			},
		}
		c := fix_hook_client(&hook)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, found := session_table_lookup(st, id)
		testing.expect(t, found)
		snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok && snap.model_state == request.Model.Ready)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, int(entry.fix_state.sm.count), 2)

		hook.armed = true
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, hook.triggered)
		testing.expect_value(t, fc.insert_text_calls, 1)
		// Finding 1 ("防止" -> "帽子") was written before deactivate; finding 2 ("講演") MUST NOT be replaced!
		testing.expect_value(t, fake_client_text(&fc), "白い帽子と講演の芝生を歩いた。")
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect(t, !entry.active)
		testing.expect(t, !panel.is_open(runtime_panel()))
		controller_will_close(ctrl)
	}

	// Case B: controller_deactivate fires during read_range_exact in start_check_inside_callback.
	{
		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		hook := Fix_Reentrant_Hook{
			base              = fake_client_table(&fc),
			fc                = &fc,
			ctrl              = ctrl,
			armed             = true,
			trigger_string_at = 1,
			on_trigger        = proc(h: ^Fix_Reentrant_Hook) {
				controller_deactivate(h.ctrl)
			},
		}
		c := fix_hook_client(&hook)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		entry, found := session_table_lookup(st, id)
		testing.expect(t, found)

		pub_before := st.check_batches_published
		_ = send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY)
		testing.expect(t, hook.triggered)
		testing.expect_value(t, st.check_batches_published, pub_before)
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
		testing.expect(t, !entry.active)
		testing.expect(t, !panel.is_open(runtime_panel()))
		controller_will_close(ctrl)
	}
}

// M2 regression: imk defers token-budget gating to worker's exact adapter.fits instead of
// pre-dropping >130-rune sentences via a main-thread rune heuristic, and 3 .Too_Long sentences
// are counted as unchecked while keeping the model Ready.
@(test)
test_s10_m2_worker_adapter_fits_and_too_long :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		initial_model_name = "fix-mock",
		use_context        = true,
	}))

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	controller_activate(ctrl)
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)

	snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok && snap.model_state == request.Model.Ready)

	// Part A: >150-rune single sentence (reading_runes + surface_runes + 7 > 300 > max_tokens=256)
	// accepted by adapter.fits must be checked by the worker and produce findings (NOT pre-dropped!).
	{
		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		strings.write_string(&sb, "白い防止と講演の芝生を歩いた")
		for _ in 0 ..< 145 {
			strings.write_string(&sb, "の")
		}
		strings.write_string(&sb, "。")
		long_sent := strings.to_string(sb)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, long_sent, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(long_sent)))
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		testing.expect_value(t, int(entry.fix_state.stats.parts_checked), 1)
		testing.expect_value(t, int(entry.fix_state.stats.parts_skipped_tokens), 0)
		testing.expect(t, int(entry.fix_state.sm.count) >= 2)
		testing.expect(t, mock.fits_calls >= 1)
		testing.expect(t, mock.score_calls >= 1)
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	// Part B: 3 sentences rejected by adapter.fits (.Too_Long) are counted as skipped_tokens == 3
	// and MUST leave the worker/menu model state Ready (never counting toward 3-failure Off!).
	{
		sync.mutex_lock(&mock.mu)
		mock.fits_calls = 0
		mock.score_calls = 0
		mock.fits_reject = true
		sync.mutex_unlock(&mock.mu)

		doc := "白い防止。講演の芝生。貴重な機械。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, int(entry.fix_state.stats.parts_total), 3)
		testing.expect_value(t, int(entry.fix_state.stats.parts_checked), 0)
		testing.expect_value(t, int(entry.fix_state.stats.parts_skipped_tokens), 3)
		testing.expect_value(t, mock.fits_calls, 3)
		testing.expect_value(t, mock.score_calls, 0)
		testing.expect(t, strings.contains(panel.current_status(runtime_panel()), "0/3区間を確認"))

		sync_model_status_from_worker(st)
		snap_after := worker.snapshot(session_table_worker(st))
		testing.expect_value(t, snap_after.model_state, request.Model.Ready)
		testing.expect_value(t, st.model_state, Model_Menu_State.Ready)
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	controller_will_close(ctrl)
}

// M3 regression: unhandled keyDown events (Tab, ForwardDelete) end active .Checking and .Showing
// flows, close the panel, and pass through (return false).
@(test)
test_s10_m3_unhandled_keydown_ends_checking_and_showing :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		initial_model_name = "fix-mock",
		use_context        = true,
	}))

	doc := "白い防止と講演の芝生を歩いた。"
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{200, 400, 10, 20}
	fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	_ = session_set_client_override(st, id, &c)
	controller_activate(ctrl)
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)

	snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok && snap.model_state == request.Model.Ready)

	// A. Tab during .Checking ends check immediately, closes panel, passes through (false), and
	//    late worker results do not reopen the panel.
	sync.mutex_lock(&mock.mu)
	mock.score_calls = 0
	mock.block_call = 1
	mock.block_entered = false
	mock.block_released = false
	sync.mutex_unlock(&mock.mu)

	testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
	dl := time.tick_add(time.tick_now(), 2 * time.Second)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		sync.mutex_lock(&mock.mu)
		entered := mock.block_entered
		sync.mutex_unlock(&mock.mu)
		if entered {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Checking)

	testing.expect(t, !send_raw_keydown(ctrl, KEYCODE_TAB, "\t"))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
	testing.expect(t, !panel.is_open(runtime_panel()))

	sync.mutex_lock(&mock.mu)
	mock.block_released = true
	sync.cond_broadcast(&mock.cond)
	sync.mutex_unlock(&mock.mu)
	pump_main_runloop(0.05)
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
	testing.expect(t, !panel.is_open(runtime_panel()))

	// B. ForwardDelete (0xF728) during .Showing ends flow immediately, closes panel, and passes through.
	sync.mutex_lock(&mock.mu)
	mock.score_calls = 0
	mock.block_call = 0
	sync.mutex_unlock(&mock.mu)

	fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
	testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
	testing.expect(t, pump_until_fix_not_checking(entry))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
	testing.expect(t, panel.is_open(runtime_panel()))

	testing.expect(t, !send_raw_keydown(ctrl, 0x75, "\uF728"))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
	testing.expect(t, !panel.is_open(runtime_panel()))

	// C. Tab during .Showing also ends flow immediately and passes through.
	fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
	testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
	testing.expect(t, pump_until_fix_not_checking(entry))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)

	testing.expect(t, !send_raw_keydown(ctrl, KEYCODE_TAB, "\t"))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Idle)
	testing.expect(t, !panel.is_open(runtime_panel()))

	controller_will_close(ctrl)
}

// L1 & L2 regression:
// - L1: selection-relative UTF-16 range shifting works even when sel_origin_u16 > 2 * MAX_TEXT_BYTES.
// - L2: cycling alternatives on an eligible finding and pressing 'a' displays the actually applied
//   surface (alt 0) next to "Applied" in the panel.
@(test)
test_s10_l1_high_origin_shift_and_l2_applied_surface_display :: proc(t: ^testing.T) {
	// L1 unit check: sel_origin_u16 > 2 * text.MAX_TEXT_BYTES (3,000,000 > 2,097,152).
	{
		origin := 2 * u64(text.MAX_TEXT_BYTES) + 1_000_000
		fx := Fix_State{
			sel_origin_u16 = origin,
		}
		f_arr: [2]correct.Finding
		fx.findings = f_arr[:]
		fx.items[0].cur_range = UTF16_Range{location = origin + 2, length = 1}  // "橋" (1 u16 -> "橋梁" 2 u16)
		fx.items[1].cur_range = UTF16_Range{location = origin + 10, length = 2} // later finding

		out: [correct.MAX_FINDINGS]UTF16_Range
		ok := compute_shifted_fix_ranges(&fx, 0, "橋梁", &out)
		testing.expect(t, ok)
		testing.expect_value(t, out[0], UTF16_Range{location = origin + 2, length = 2})
		testing.expect_value(t, out[1], UTF16_Range{location = origin + 11, length = 2})
	}

	// L2 integration check: cycle Right on eligible finding 講演 (-> 公演), press 'a' (-> applies 公園),
	// verify panel row displays "講演 → 公園" and "Applied".
	{
		md := build_fix_test_dict()
		defer test_mock_dict_destroy(&md)

		eng, eerr := engine.init(md.view)
		testing.expect_value(t, eerr, runtime.Allocator_Error.None)
		defer engine.destroy(&eng)

		testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()

		mock := Fix_Mock_Ctrl{}
		key, slot := fix_mock_register(&mock)
		defer fix_mock_unregister(slot)

		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
			initial_model_name = "fix-mock",
			use_context        = true,
		}))

		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{200, 400, 10, 20}
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		defer release_controller(ctrl)
		id := controller_session_id(ctrl)
		_ = session_set_client_override(st, id, &c)
		controller_activate(ctrl)
		entry, found := session_table_lookup(st, id)
		testing.expect(t, found)

		snap, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, wok && snap.model_state == request.Model.Ready)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, int(entry.fix_state.sm.count), 2) // 防止, 講演

		// Move cursor to finding 1 ("講演") and cycle Right to 2nd alt ("公演").
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Down}))
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Right}))
		row1_pre, ok_pre := panel.focused_row(runtime_panel())
		testing.expect(t, ok_pre)
		testing.expect(t, strings.contains(row1_pre.text, "講演 → 公演"))

		// Press 'a' (apply_all_eligible applies top eligible alt "公園").
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, fake_client_text(&fc), "白い帽子と公園の芝生を歩いた。")

		// Focused row 1 must display the actually applied surface ("講演 → 公園") + "適用済み".
		row1_post, ok_post := panel.focused_row(runtime_panel())
		testing.expect(t, ok_post)
		testing.expect(t, strings.contains(row1_post.text, "講演 → 公園"))
		testing.expect(t, strings.contains(row1_post.annotation, TEXT_FIX_APPLIED))

		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
		controller_will_close(ctrl)
	}
}

// U1: Verify correction panel key hint line and 'a' notice when no finding is eligible.
@(test)
test_u1_fix_panel_key_hints_and_no_eligible_notice :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		initial_model = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
	}))

	// Only "厚い" has a non-eligible suggestion (+4.5 nats < 6.0 nats auto threshold).
	doc := "夏は厚い。"
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{200, 400, 10, 20}
	fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	_ = session_set_client_override(st, id, &c)
	controller_activate(ctrl)
	entry, _ := session_table_lookup(st, id)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
	testing.expect(t, pump_until_fix_not_checking(entry))
	testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
	testing.expect_value(t, int(entry.fix_state.sm.count), 1)
	testing.expect_value(t, entry.fix_state.sm.eligible, u32(0))

	// Status matches owner's example format and key hint names Return, a, z, Esc.
	testing.expect_value(t, panel.current_status(runtime_panel()), "1件の候補（1/1区間を確認）")
	hint := panel.current_hint(runtime_panel())
	testing.expect_value(t, hint, TEXT_FIX_KEY_HINT)
	testing.expect(t, strings.contains(hint, "Return") && strings.contains(hint, "a:") && strings.contains(hint, "z:") && strings.contains(hint, "Esc"))

	// Pressing 'a' when no finding is sure enough must keep the document unchanged and inform the user.
	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = 'a'}))
	testing.expect_value(t, fake_client_text(&fc), doc)
	testing.expect_value(t, fc.insert_text_calls, 0)
	testing.expect_value(t, panel.current_status(runtime_panel()), TEXT_FIX_NO_ELIGIBLE)
	testing.expect_value(t, panel.current_hint(runtime_panel()), TEXT_FIX_KEY_HINT)

	testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	controller_will_close(ctrl)
}

// U3 (U1 low 2): Verify CoreText glyph presence (zero .notdef) directly across EVERY constant
// and formatter output in `imk/texts.odin` and `correct/texts.odin` via konbu's `gekko:text` font path.
@(test)
test_u3_all_imk_and_correct_ui_texts_glyphs_present :: proc(t: ^testing.T) {
	check_glyphs :: proc(t: ^testing.T, sample: string, size_pt: f64) {
		if len(sample) == 0 {
			return
		}
		line: gtext.Line
		err := gtext.line_init(&line, sample, "", size_pt)
		testing.expectf(t, err == .None, "gtext.line_init failed for %q: %v", sample, err)
		if err != .None {
			return
		}
		defer gtext.line_destroy(&line)
		if line.ct_line == nil {
			return
		}
		runs := CT.LineGetGlyphRuns(line.ct_line)
		n_runs := CF.ArrayGetCount(runs)
		testing.expectf(t, n_runs > 0, "no CT runs produced for %q", sample)
		glyph_buf: [512]CG.Glyph
		for ri in 0 ..< n_runs {
			run := cast(CT.RunRef)CF.ArrayGetValueAtIndex(runs, ri)
			gc := int(CT.RunGetGlyphCount(run))
			testing.expectf(t, gc > 0 && gc <= len(glyph_buf), "unexpected glyph count %d for %q", gc, sample)
			if gc <= 0 || gc > len(glyph_buf) {
				continue
			}
			CT.RunGetGlyphs(run, CF.Range{0, CF.Index(gc)}, &glyph_buf[0])
			for gi in 0 ..< gc {
				testing.expectf(t, glyph_buf[gi] != 0, "missing glyph (.notdef) at run %d glyph %d for %q", ri, gi, sample)
			}
		}
	}

	imk_constants := [?]string{
		TEXT_MENU_TITLE,
		TEXT_MENU_DICT_UNAVAILABLE,
		TEXT_MENU_SETTINGS_BROKEN,
		TEXT_MENU_SETTINGS_BAD_CTX_RNG,
		TEXT_MENU_MODE_ROMAJI,
		TEXT_MENU_MODE_KANA,
		TEXT_MENU_MODE_ROMAN,
		TEXT_MENU_LIVE_CONVERSION,
		TEXT_MENU_COMMIT_COMPOSITION,
		TEXT_MENU_CHECK_SELECTION,
		TEXT_MENU_OPEN_CHECK,
		TEXT_MENU_OPEN_SETTINGS,
		TEXT_MODEL_OFF,
		TEXT_MODEL_MISSING_UNNAMED,
		TEXT_MODEL_ERROR_UNNAMED,
		TEXT_MODEL_LOADING_UNNAMED,
		TEXT_MODEL_READY_UNNAMED,
		TEXT_MODEL_PREFIX,
		TEXT_MODEL_MISSING_SUFFIX,
		TEXT_MODEL_ERROR_SUFFIX,
		TEXT_MODEL_LOADING_SUFFIX,
		TEXT_MODEL_READY_SUFFIX,
		TEXT_FIX_KEY_HINT,
		TEXT_FIX_KEY_HINT_CHECKING,
		TEXT_FIX_KEY_HINT_NOTICE,
		TEXT_FIX_GAIN_HIGH,
		TEXT_FIX_GAIN_MEDIUM,
		TEXT_FIX_GAIN_LOW,
		TEXT_FIX_APPLIED,
		TEXT_FIX_SKIPPED,
		TEXT_FIX_CHECKING_PREFIX,
		TEXT_FIX_CHECKING_SUFFIX,
		TEXT_FIX_NO_DICT,
		TEXT_FIX_NO_DOC_ACCESS,
		TEXT_FIX_READ_FAILED,
		TEXT_FIX_NO_MODEL,
		TEXT_FIX_TOO_LONG,
		TEXT_FIX_START_FAILED,
		TEXT_FIX_NO_FINDINGS_FALLBACK,
		TEXT_FIX_NO_ELIGIBLE,
		TEXT_FIX_ALL_ELIGIBLE_DONE,
		TEXT_FIX_FAIL_REPLACE_PREFIX,
		TEXT_FIX_FAIL_REPLACE_MID,
		TEXT_FIX_FAIL_REVERT_MID,
		TEXT_FIX_FAIL_SUFFIX,
		TEXT_FIX_REASON_INVALID_INDEX,
		TEXT_FIX_REASON_READBACK,
		TEXT_FIX_REASON_OOM,
		TEXT_FIX_REASON_RANGE_SHIFT,
	}
	for s in imk_constants {
		check_glyphs(t, s, panel.TEXT_FONT_PT)
		check_glyphs(t, s, panel.FOOTER_FONT_PT)
	}
	for k in engine.Seg_Candidate_Kind {
		check_glyphs(t, seg_cand_annotation(k), panel.ANNO_FONT_PT)
	}
	for gl in correct.Gain_Level {
		check_glyphs(t, gain_level_label(gl), panel.ANNO_FONT_PT)
	}
	for rs in Replace_Status {
		check_glyphs(t, replace_status_reason(rs), panel.FOOTER_FONT_PT)
	}
	for ms in Model_Menu_State {
		st_tmp := Session_Table{model_state = ms, model_name = "genmai-90M"}
		buf: [256]u8
		check_glyphs(t, format_model_status_label(&st_tmp, buf[:]), panel.TEXT_FONT_PT)
	}

	correct_constants := [?]string{
		correct.TEXT_UI_NO_MODEL,
		correct.TEXT_UI_CUT_NO_FINDINGS,
		correct.TEXT_UI_CUT_WITH_FINDINGS,
		correct.TEXT_UI_INCOMPLETE_PREFIX,
		correct.TEXT_UI_INCOMPLETE_NONE,
		correct.TEXT_UI_NO_FINDINGS_HEAD,
		correct.TEXT_UI_NO_FINDINGS_TAIL,
		correct.TEXT_UI_FINDINGS_SUFFIX,
		correct.TEXT_UI_PARTS_CHECKED,
		correct.TEXT_UI_DETAIL_PARTIAL,
		correct.TEXT_UI_DETAIL_FAILED,
		correct.TEXT_UI_DETAIL_OVER_LIMIT,
	}
	for s in correct_constants {
		check_glyphs(t, s, panel.FOOTER_FONT_PT)
	}
	stats_cases := [?]struct { stats: correct.Check_Stats, count: int }{
		{correct.Check_Stats{no_model = true}, 0},
		{correct.Check_Stats{cut = true, parts_checked = 1, parts_total = 3}, 0},
		{correct.Check_Stats{cut = true, parts_checked = 1, parts_total = 3, parts_partial = 1}, 2},
		{correct.Check_Stats{parts_checked = 1, parts_total = 3, batches_failed = 1, parts_skipped_tokens = 1}, 0},
		{correct.Check_Stats{parts_checked = 2, parts_total = 3, parts_partial = 1, batches_failed = 1, parts_skipped_tokens = 1}, 4},
		{correct.Check_Stats{parts_checked = 2, parts_total = 2, skipped_chars = 12}, 0},
		{correct.Check_Stats{parts_checked = 2, parts_total = 2}, 1},
	}
	for sc in stats_cases {
		msg, err := correct.ui_status_message(sc.stats, sc.count)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		if err == .None {
			check_glyphs(t, msg, panel.FOOTER_FONT_PT)
			delete(msg)
		}
	}
}

// Part B integration test:
// 1. Two-line selection (with trailing newline) queries first & last non-newline char rects
//    and places the range-check panel below line 2 without overlapping either line.
// 2. Implausible/empty last char rect falls back to first-rect placement cleanly.
// 3. Moving focus between findings keeps the panel in place unless it would cover the new finding.
// 4. Candidate list while composing keeps its single-caret placement unchanged.
@(test)
test_part_b_selection_placement_multiline_focus_and_composing_unchanged :: proc(t: ^testing.T) {
	md := build_fix_test_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	mock := Fix_Mock_Ctrl{}
	key, slot := fix_mock_register(&mock)
	defer fix_mock_unregister(slot)
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = make_fix_mock_adapter(), dir = key},
		initial_model_name = "fix-mock",
		use_context        = true,
	}))

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	controller_activate(ctrl)
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// Deterministic synthetic primary screen (1440x900, visible y=25..830 in top-left coords).
	Test_Place_Log :: struct {
		calls:         int,
		last_sel:      panel.Selection_Placement,
		screen:        panel.Screen,
		primary_h:     f64,
		cands_calls:   int,
		last_cands_r:  panel.Rect,
	}
	@(static) g_log: Test_Place_Log
	g_log = Test_Place_Log{
		primary_h = 900.0,
		screen    = panel.Screen{
			frame   = {0, 0, 1440, 900},
			visible = {0, 25, 1440, 805},
			scale   = 2.0,
		},
	}

	st.panel_show_selection_override = proc(p: ^panel.Panel, cocoa_sel: panel.Selection_Placement, level: i32) -> panel.Error {
		g_log.calls += 1
		g_log.last_sel = cocoa_sel
		sel := cocoa_sel
		sel.first = {cocoa_sel.first.x, g_log.primary_h - (cocoa_sel.first.y + cocoa_sel.first.h), cocoa_sel.first.w, cocoa_sel.first.h}
		if cocoa_sel.has_last {
			sel.last = {cocoa_sel.last.x, g_log.primary_h - (cocoa_sel.last.y + cocoa_sel.last.h), cocoa_sel.last.w, cocoa_sel.last.h}
		}
		if cocoa_sel.has_focus {
			sel.focus = {cocoa_sel.focus.x, g_log.primary_h - (cocoa_sel.focus.y + cocoa_sel.focus.h), cocoa_sel.focus.w, cocoa_sel.focus.h}
		}
		scrs := [1]panel.Screen{g_log.screen}
		_, err := panel.show_selection_among_screens(p, sel, scrs[:], level)
		return err
	}
	defer { st.panel_show_selection_override = nil }

	// 1. Two-line selection ending in `\n`: line 1 at Cocoa y=680 (top-left y=200),
	//    line 2 at Cocoa y=640 (top-left y=240..260).
	{
		doc := "白い防止と\n講演の芝生を歩いた。\n"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{
			bundle_id = "com.apple.TextEdit",
			on_first_rect = proc(fc: ^Fake_Client, req: UTF16_Range) -> (Rect, UTF16_Range, bool) {
				// Line 1: UTF-16 offsets 0..5 ("白い防止と\n"), Line 2: 6..15 ("講演の芝生を歩いた。")
				if req.location < 6 {
					return Rect{x = 240 + f64(req.location) * 16, y = 680, w = 16, h = 20}, req, true
				}
				return Rect{x = 120 + f64(req.location - 6) * 16, y = 640, w = 16, h = 20}, req, true
			},
		}))
		defer fake_client_destroy(&fc)
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, entry.fix_state.sm.phase, fix.Phase.Showing)
		testing.expect(t, g_log.last_sel.has_last)
		// Last queried rect must be on line 2 (Cocoa y=640), NOT the trailing newline!
		testing.expect_value(t, g_log.last_sel.first.y, 680.0)
		testing.expect_value(t, g_log.last_sel.last.y, 640.0)

		frame := panel.last_frame(runtime_panel())
		// Line 2 bottom in top-left coords is 900 - 640 = 260; panel must sit strictly below line 2!
		testing.expectf(t, frame.y >= 260.0 + panel.PLACEMENT_GAP - 1e-6, "panel y=%.1f covered line 2 (bottom 260)", frame.y)
		testing.expectf(t, abs(frame.x - 240.0) <= 1.0, "panel x=%.1f != selection start 240", frame.x)
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	// 2. Full-screen selection: focus 0 near top -> panel at bottom edge.
	//    Moving Down to focus 1 (near bottom, covered by panel) MUST move the panel off focus 1!
	//    Moving Up back to focus 0 (not covered by the moved panel) MUST keep the panel steady!
	{
		doc := "白い防止と講演の芝生を歩いた。"
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{
			bundle_id = "com.apple.TextEdit",
			on_first_rect = proc(fc: ^Fake_Client, req: UTF16_Range) -> (Rect, UTF16_Range, bool) {
				// Selection spans full screen: start (40, top-left y=60 -> Cocoa y=820), end (1380, top-left y=760 -> Cocoa y=120).
				// Finding 0 ("防止", loc 2..4): near top (100, top-left y=160 -> Cocoa y=720).
				// Finding 1 ("講演", loc 5..7): near bottom (100, top-left y=740 -> Cocoa y=140).
				if req.location == 0 {
					return Rect{x = 40, y = 820, w = 16, h = 20}, req, true
				}
				if req.location >= 14 {
					return Rect{x = 1380, y = 120, w = 16, h = 20}, req, true
				}
				if req.location < 5 {
					return Rect{x = 100, y = 720, w = 32, h = 20}, req, true
				}
				return Rect{x = 100, y = 140, w = 32, h = 20}, req, true
			},
		}))
		defer fake_client_destroy(&fc)
		fake_client_set_selection_bytes(&fc, 0, u32(len(doc)))
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)

		testing.expect(t, send_ctrl_key(ctrl, CHECK_SHORTCUT_KEY))
		testing.expect(t, pump_until_fix_not_checking(entry))
		testing.expect_value(t, int(entry.fix_state.sm.count), 2)

		frame0 := panel.last_frame(runtime_panel())
		focus1_tl := panel.Rect{x = 100, y = 740, w = 32, h = 20}
		// Initially panel sits near bottom edge (covering where finding 1 lives).
		testing.expect(t, panel.rect_overlaps_target(frame0, focus1_tl))

		// Press Down to focus finding 1: panel MUST move so finding 1 is NOT covered!
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Down}))
		frame1 := panel.last_frame(runtime_panel())
		testing.expect(t, frame1 != frame0)
		testing.expect(t, !panel.rect_overlaps_target(frame1, focus1_tl))

		// Press Up to focus finding 0 (top-left y=160): if frame1 doesn't cover finding 0, panel MUST stay put!
		focus0_tl := panel.Rect{x = 100, y = 160, w = 32, h = 20}
		if !panel.rect_overlaps_target(frame1, focus0_tl) {
			testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Up}))
			frame2 := panel.last_frame(runtime_panel())
			testing.expect_value(t, frame2, frame1)
		}
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
	}

	// 3. Candidate list while composing (`Choose`) still uses `panel_show_override` (NOT `panel_show_selection_override`).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 300, y = 500, w = 2, h = 18}
		c := fake_client_table(&fc)
		_ = session_set_client_override(st, id, &c)
		defer _ = session_set_client_override(st, id, nil)

		st.panel_show_override = proc(p: ^panel.Panel, cocoa_anchor: panel.Rect, level: i32) -> panel.Error {
			g_log.cands_calls += 1
			g_log.last_cands_r = cocoa_anchor
			scrs := [1]panel.Screen{g_log.screen}
			_, err := panel.show_among_screens(p, {cocoa_anchor.x, g_log.primary_h - (cocoa_anchor.y + cocoa_anchor.h), cocoa_anchor.w, cocoa_anchor.h}, scrs[:], level)
			return err
		}
		defer { st.panel_show_override = nil }

		sel_calls_before := g_log.calls
		for ch in string("hashi") {
			testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		}
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Space}))
		testing.expect(t, g_log.cands_calls > 0)
		testing.expect_value(t, g_log.calls, sel_calls_before)
		testing.expect_value(t, g_log.last_cands_r, panel.Rect{300, 500, 2, 18})
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
		testing.expect(t, send_ctrl_key(ctrl, engine.Key{kind = .Escape}))
		pump_main_runloop(0.05)
	}

	controller_will_close(ctrl)
	pump_main_runloop(0.05)
}

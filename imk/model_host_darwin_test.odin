#+test
#+build darwin
package imk

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:core/request"
import "konbu:core/text"
import "konbu:engine"
import "konbu:model"
import "konbu:settings"
import "konbu:worker"

// ---------------------------------------------------------------------------
// Controlled test adapter for IMK <-> Worker <-> Controller integration tests
// ---------------------------------------------------------------------------

@(private = "file")
Host_Adapter_Event_Kind :: enum u8 {
	Open,
	Close,
	Score,
}

@(private = "file")
Host_Adapter_Event :: struct {
	kind: Host_Adapter_Event_Kind,
	id:   u32,
}

@(private = "file")
Host_Adapter_Mode :: enum u8 {
	Normal,
	Context_Hashi,       // picks "橋" if left/right contains "川" or "渡", "箸" if "食" or "持"
	Round2_Succeeds,     // round 1 diverges to "箸", round 2 scores "箸" highest
	Round2_Fails,        // round 1 prefers "端" and diverges to "箸", round 2 returns .Failed
	Round2_Late,         // round 1 prefers "端" and diverges to "箸", round 2 returns .Deadline
	Always_Fail,         // returns .Failed
	Always_Deadline,     // returns .Deadline
	Block_Until_Release, // blocks in score until score_released (ignores cancel)
	English_Context,     // sets kkc_log_prob + Self-LM with realistic JP bias (b=-2.0) favoring EN in EN/ビルド
	English_Late,        // Round 1 succeeds, 2-cand ENGLISH_ROUND request returns .Deadline
	English_Base_Late,   // Round 1 and ENGLISH_ROUND succeed, empty-context ENGLISH_BASE_ROUND returns .Deadline
	Prefer_Hashi_All,    // prefers "箸" and "箸箸" over dictionary "橋"/"橋橋"
}

@(private = "package")
Host_Mock_Ctrl :: struct {
	id:                u32,
	mu:                sync.Mutex,
	cond:              sync.Cond,
	mode:              Host_Adapter_Mode,
	rank_deadline_ms:  u16,
	open_gate:         bool,
	open_entered:      bool,
	open_released:     bool,
	open_fail:         model.Error,
	score_gate:        bool,
	score_entered:     bool,
	score_released:    bool,
	score_exited:      bool,
	open_calls:        int,
	close_calls:       int,
	score_calls:       int,
	open_tid:          int,
	score_tid:         int,
	last_left_buf:         [256]u8,
	last_left_len:         int,
	last_right_buf:        [256]u8,
	last_right_len:        int,
	last_done_reading_buf: [64]u8,
	last_done_reading_len: int,
	english_score_calls:      int,
	english_base_score_calls: int,
	saw_english_skip_true:    bool,
	gate_english_only:        bool,
	gate_english_base_only:   bool,
	events:                [dynamic]Host_Adapter_Event,
	events_mu:         ^sync.Mutex,
	shared_events:     ^[dynamic]Host_Adapter_Event,
}

@(private = "file")
Host_Mock_Handle :: struct {
	allocator: runtime.Allocator,
	ctrl:      ^Host_Mock_Ctrl,
}

@(private = "file")
g_host_mock_mu: sync.Mutex
@(private = "file")
g_host_mock_slots: [16]^Host_Mock_Ctrl

@(private = "package")
host_mock_register :: proc(ctrl: ^Host_Mock_Ctrl) -> (key: string, slot: int) {
	keys := [16]string{
		"hm:00", "hm:01", "hm:02", "hm:03",
		"hm:04", "hm:05", "hm:06", "hm:07",
		"hm:08", "hm:09", "hm:10", "hm:11",
		"hm:12", "hm:13", "hm:14", "hm:15",
	}
	sync.mutex_lock(&g_host_mock_mu)
	for i in 0 ..< len(g_host_mock_slots) {
		if g_host_mock_slots[i] == nil {
			g_host_mock_slots[i] = ctrl
			sync.mutex_unlock(&g_host_mock_mu)
			return keys[i], i
		}
	}
	sync.mutex_unlock(&g_host_mock_mu)
	panic("host mock registry full")
}

@(private = "package")
host_mock_unregister :: proc(slot: int) {
	sync.mutex_lock(&g_host_mock_mu)
	g_host_mock_slots[slot] = nil
	sync.mutex_unlock(&g_host_mock_mu)
}

@(private = "file")
host_mock_lookup :: proc(dir: string) -> ^Host_Mock_Ctrl {
	if len(dir) < 5 || dir[:3] != "hm:" {
		return nil
	}
	idx := int(dir[3] - '0') * 10 + int(dir[4] - '0')
	if idx < 0 || idx >= len(g_host_mock_slots) {
		return nil
	}
	sync.mutex_lock(&g_host_mock_mu)
	ctrl := g_host_mock_slots[idx]
	sync.mutex_unlock(&g_host_mock_mu)
	return ctrl
}

@(private = "file")
host_mock_push_event :: proc(ctrl: ^Host_Mock_Ctrl, kind: Host_Adapter_Event_Kind) {
	if ctrl.events_mu != nil && ctrl.shared_events != nil {
		sync.mutex_lock(ctrl.events_mu)
		append(ctrl.shared_events, Host_Adapter_Event{kind = kind, id = ctrl.id})
		sync.mutex_unlock(ctrl.events_mu)
	}
}

@(private = "file")
host_mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	ctrl := host_mock_lookup(dir)
	if ctrl == nil {
		return nil, .Not_Found
	}
	tid := sync.current_thread_id()
	host_mock_push_event(ctrl, .Open)
	sync.mutex_lock(&ctrl.mu)
	ctrl.open_calls += 1
	ctrl.open_tid = tid
	ctrl.open_entered = true
	sync.cond_broadcast(&ctrl.cond)
	for ctrl.open_gate && !ctrl.open_released {
		sync.cond_wait(&ctrl.cond, &ctrl.mu)
	}
	ferr := ctrl.open_fail
	sync.mutex_unlock(&ctrl.mu)

	if ferr != .None {
		return nil, ferr
	}
	h, aerr := new(Host_Mock_Handle, allocator)
	if aerr != .None {
		return nil, .Memory
	}
	h.allocator = allocator
	h.ctrl = ctrl
	return model.Handle(h), .None
}

@(private = "file")
host_mock_close :: proc(handle: model.Handle) {
	if handle == nil {
		return
	}
	h := (^Host_Mock_Handle)(handle)
	ctrl := h.ctrl
	host_mock_push_event(ctrl, .Close)
	sync.mutex_lock(&ctrl.mu)
	ctrl.close_calls += 1
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
	alloc := h.allocator
	free(h, alloc)
}

@(private = "file")
host_mock_info :: proc(handle: model.Handle) -> model.Info {
	if handle == nil {
		return model.Info{}
	}
	h := (^Host_Mock_Handle)(handle)
	dl := h.ctrl.rank_deadline_ms if h.ctrl.rank_deadline_ms != 0 else u16(200)
	return model.Info{
		name             = "host-mock",
		max_tokens       = 256,
		weights_bytes    = 0,
		backend          = "mock",
		rank_deadline_ms = dl,
	}
}

@(private = "file")
host_mock_score :: proc(handle: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = cancel
	if handle == nil {
		return .Failed
	}
	h := (^Host_Mock_Handle)(handle)
	ctrl := h.ctrl
	tid := sync.current_thread_id()
	host_mock_push_event(ctrl, .Score)

	sync.mutex_lock(&ctrl.mu)
	ctrl.score_calls += 1
	ctrl.score_tid = tid
	ctrl.score_entered = true
	n_l := min(len(r.left), len(ctrl.last_left_buf))
	ctrl.last_left_len = n_l
	if n_l > 0 {
		copy(ctrl.last_left_buf[:n_l], transmute([]u8)r.left[:n_l])
	}
	n_r := min(len(r.right), len(ctrl.last_right_buf))
	ctrl.last_right_len = n_r
	if n_r > 0 {
		copy(ctrl.last_right_buf[:n_r], transmute([]u8)r.right[:n_r])
	}
	mode := ctrl.mode
	is_en_req := (mode == .English_Context || mode == .English_Late || mode == .English_Base_Late) && len(r.candidates) == 2 &&
		len(r.candidates[1]) >= 2 && r.candidates[1][0] < 0x80
	is_kana_en_req := is_en_req && (r.candidates[1] == "Hello" || r.candidates[1] == "konbu" || r.candidates[1] == "alt" ||
		(r.candidates[1] == "you" && r.reading == "んらな") ||
		(r.candidates[1] == "ok" && r.reading == "らの") ||
		(r.candidates[1] == "fd" && r.reading == "はし"))
	is_en_base_req := is_en_req && !is_kana_en_req && len(r.left) == 0 && len(r.right) == 0
	if is_en_req {
		if is_en_base_req {
			ctrl.english_base_score_calls += 1
		} else {
			ctrl.english_score_calls += 1
		}
		if r.allow_self_lm_skip {
			ctrl.saw_english_skip_true = true
		}
	}
	sync.cond_broadcast(&ctrl.cond)
	should_gate := ctrl.score_gate && (
		(!ctrl.gate_english_only && !ctrl.gate_english_base_only) ||
		(ctrl.gate_english_only && is_en_req && !is_en_base_req) ||
		(ctrl.gate_english_base_only && is_en_base_req))
	if mode == .Block_Until_Release || should_gate {
		for !ctrl.score_released {
			sync.cond_wait(&ctrl.cond, &ctrl.mu)
		}
		if mode == .Block_Until_Release {
			ctrl.score_exited = true
			sync.cond_broadcast(&ctrl.cond)
			sync.mutex_unlock(&ctrl.mu)
			return .Cancelled
		}
	}
	sync.mutex_unlock(&ctrl.mu)

	status: model.Status = .Failed
	switch mode {
	case .Normal:
		for _, i in r.candidates {
			out[i] = model.Score{log_prob = -1.0 - f32(i) * 0.2, diverge_at = -1}
		}
		status = .Done

	case .Prefer_Hashi_All:
		for cand, i in r.candidates {
			lp: f32 = -0.1 if (cand == "箸" || cand == "箸箸") else (-1.0 if strings.has_prefix(cand, "箸") else -8.0)
			out[i] = model.Score{log_prob = lp, diverge_at = -1}
		}
		status = .Done

	case .Context_Hashi:
		want := "橋"
		if strings.contains(r.left, "食") || strings.contains(r.right, "食") ||
		   strings.contains(r.left, "持") || strings.contains(r.right, "持") {
			want = "箸"
		} else if strings.contains(r.left, "端") || strings.contains(r.right, "端") {
			want = "端"
		}
		for cand, i in r.candidates {
			lp: f32 = -0.1 if cand == want else -8.0
			out[i] = model.Score{log_prob = lp, diverge_at = -1}
		}
		status = .Done

	case .Round2_Succeeds, .Round2_Fails, .Round2_Late:
		is_round2 := false
		for cand in r.candidates {
			if strings.has_prefix(cand, "箸置") {
				is_round2 = true
				break
			}
		}
		if !is_round2 {
			// Round 1: pick r.candidates[1] (distinct from dictionary best r.candidates[0]),
			// and diverge at byte 0 wanting "箸置" (outside Round 1's top-16 for "はしはし").
			for _, i in r.candidates {
				if i == 1 {
					w := "箸置"
					sc := model.Score{log_prob = -3.0, diverge_at = 0, wanted_len = u8(len(w))}
					copy(sc.wanted[:len(w)], transmute([]u8)w)
					out[i] = sc
				} else {
					out[i] = model.Score{log_prob = -12.0, diverge_at = -1}
				}
			}
			status = .Done
		} else if mode == .Round2_Fails {
			status = .Failed
		} else if mode == .Round2_Late {
			status = .Deadline
		} else {
			for cand, i in r.candidates {
				lp: f32 = -0.05 if strings.has_prefix(cand, "箸置") else -9.0
				out[i] = model.Score{log_prob = lp, diverge_at = -1}
			}
			status = .Done
		}

	case .Always_Fail:
		status = .Failed

	case .Always_Deadline:
		status = .Deadline

	case .Block_Until_Release:
		status = .Cancelled

	case .English_Context, .English_Late, .English_Base_Late:
		if is_en_req {
			if (mode == .English_Late && !is_en_base_req) || (mode == .English_Base_Late && is_en_base_req) {
				status = .Deadline
			} else {
				// Japanese always gets a much higher kkc_log_prob to prove kkc_log_prob is ignored.
				// Empty context models a Japanese-trained LM prior bias against English (b = -2.0).
				jp_kkc := f32(-0.2)
				en_kkc := f32(-12.0)
				jp_lm := f32(-1.0)
				en_lm := f32(-3.0) // empty-context baseline b = -2.0
				if is_en_base_req {
					jp_lm = -1.0
					en_lm = -3.0 // b = -2.0
				} else if r.candidates[1] == "Hello" || r.candidates[1] == "konbu" || r.candidates[1] == "alt" ||
				          (r.candidates[1] == "you" && r.reading == "んらな") {
					// Kana-mode strange kana vs English word: raw d > 0.5 even without context.
					jp_lm = -4.0
					en_lm = -1.5 // d = +2.5 > 0.5
				} else if r.candidates[1] == "ok" && r.reading == "らの" {
					if strings.contains(r.left, "ターミナルで") {
						jp_lm = -2.5
						en_lm = -1.6 // d = +0.9 > 0.5
					} else {
						jp_lm = -1.4
						en_lm = -2.5 // d = -1.1 <= 0.5
					}
				} else if r.candidates[1] == "fd" && r.reading == "はし" {
					jp_lm = -1.0
					en_lm = -3.5 // d = -2.5 <= 0.5 (stays Japanese)
				} else if strings.contains(r.left, "ビルド") || strings.contains(r.left, "I want") || strings.contains(r.left, "EN") {
					if len(r.right) > 0 {
						jp_lm = -3.0
						en_lm = -1.0 // d = +2.0 > 0.0 (both sides)
					} else {
						// Left-only: raw d = -0.5 < 0 (still below JP raw!), but d - b = +1.5 > 0.5!
						jp_lm = -1.0
						en_lm = -1.5
					}
				} else if strings.contains(r.left, "SMALL") {
					if len(r.right) > 0 {
						jp_lm = -3.0
						en_lm = -2.7 // d = +0.3 > 0.0 (both sides)
					} else {
						jp_lm = -1.0
						en_lm = -2.7 // d = -1.7 -> d - b = +0.3 <= 0.5 (left-only stays JP)
					}
				} else {
					// Japanese context ("試合は", etc.): d = -2.4 -> d - b = -0.4 <= 0.5 (stays JP).
					jp_lm = -0.8
					en_lm = -3.2
				}
				out[0] = model.Score{
					log_prob         = jp_kkc + jp_lm,
					kkc_log_prob     = jp_kkc,
					has_kkc_log_prob = true,
					diverge_at       = -1,
				}
				out[1] = model.Score{
					log_prob         = en_kkc + en_lm,
					kkc_log_prob     = en_kkc,
					has_kkc_log_prob = true,
					diverge_at       = -1,
				}
				status = .Done
			}
		} else {
			for cand, i in r.candidates {
				kkc := -0.3 - f32(i) * 0.5
				if r.reading == "ちり" && cand == "チリ" {
					kkc = 0.5
				} else if r.reading == "ちり" && cand == "散り" {
					kkc = 0.2
				}
				out[i] = model.Score{
					log_prob         = kkc - 1.0,
					kkc_log_prob     = kkc,
					has_kkc_log_prob = true,
					diverge_at       = -1,
				}
			}
			status = .Done
		}
	}

	sync.mutex_lock(&ctrl.mu)
	n_rd := min(len(r.reading), len(ctrl.last_done_reading_buf))
	ctrl.last_done_reading_len = n_rd
	if n_rd > 0 {
		copy(ctrl.last_done_reading_buf[:n_rd], transmute([]u8)r.reading[:n_rd])
	}
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
	return status
}

@(private = "package")
host_mock_adapter :: proc(deadline_ms: u16 = 200) -> model.Adapter {
	return model.Adapter{
		name             = "host-mock",
		rank_deadline_ms = deadline_ms,
		open             = host_mock_open,
		close            = host_mock_close,
		info             = host_mock_info,
		score            = host_mock_score,
	}
}

@(private = "file")
host_wait_open_entered :: proc(ctrl: ^Host_Mock_Ctrl, timeout: time.Duration) -> bool {
	dl := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&ctrl.mu)
	defer sync.mutex_unlock(&ctrl.mu)
	for !ctrl.open_entered {
		rem := time.tick_diff(time.tick_now(), dl)
		if rem <= 0 do return false
		_ = sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, rem)
	}
	return true
}

@(private = "file")
host_release_open :: proc(ctrl: ^Host_Mock_Ctrl) {
	sync.mutex_lock(&ctrl.mu)
	ctrl.open_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
}

@(private = "package")
host_wait_score_entered :: proc(ctrl: ^Host_Mock_Ctrl, timeout: time.Duration) -> bool {
	dl := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&ctrl.mu)
	defer sync.mutex_unlock(&ctrl.mu)
	for !ctrl.score_entered {
		rem := time.tick_diff(time.tick_now(), dl)
		if rem <= 0 do return false
		_ = sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, rem)
	}
	return true
}

@(private = "file")
host_release_score :: proc(ctrl: ^Host_Mock_Ctrl) {
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
}

@(private = "file")
host_wait_score_done_reading :: proc(ctrl: ^Host_Mock_Ctrl, want_reading: string, timeout: time.Duration) -> bool {
	dl := time.tick_add(time.tick_now(), timeout)
	sync.mutex_lock(&ctrl.mu)
	defer sync.mutex_unlock(&ctrl.mu)
	for string(ctrl.last_done_reading_buf[:ctrl.last_done_reading_len]) != want_reading {
		rem := time.tick_diff(time.tick_now(), dl)
		if rem <= 0 do return false
		_ = sync.cond_wait_with_timeout(&ctrl.cond, &ctrl.mu, rem)
	}
	return true
}

@(private = "file")
pump_until_results :: proc(st: ^Session_Table, want: u64, timeout: time.Duration) -> bool {
	dl := time.tick_add(time.tick_now(), timeout)
	for st.model_results_received < want {
		if time.tick_diff(time.tick_now(), dl) <= 0 {
			return false
		}
		pump_main_runloop(0.005)
	}
	return true
}

@(private = "package")
host_marked_text :: proc(fc: ^Fake_Client) -> string {
	if fc == nil || !fc.has_marked || fc.marked_len_u16 == 0 {
		return ""
	}
	txt := fake_client_text(fc)
	bytes := transmute([]u8)txt
	b0 := text.byte_of_utf16(bytes, fc.marked_start_u16)
	b1 := text.byte_of_utf16(bytes, fc.marked_start_u16 + fc.marked_len_u16)
	if b0 > b1 || int(b1) > len(txt) {
		return ""
	}
	return txt[b0:b1]
}

@(private = "package")
build_hashi_test_engine :: proc() -> (md: Test_Mock_Dict, eng: engine.Engine, ok: bool) {
	md = build_test_mock_dict()
	e, err := engine.init(md.view)
	if err != .None {
		test_mock_dict_destroy(&md)
		return {}, {}, false
	}
	return md, e, true
}

@(private = "file")
read_menu_item_title :: proc(ctrl: rawptr, tag: Menu_Tag, buf: []u8) -> (string, bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	menu_obj := controller_menu(ctrl)
	if menu_obj == nil {
		return "", false
	}
	item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(tag))
	if item == nil {
		return "", false
	}
	title_obj := intrinsics.objc_send(rawptr, (^NS.Object)(item), "title")
	return copy_nsstring_utf8(title_obj, buf)
}

// ---------------------------------------------------------------------------
// Test 1: Lazy worker start at first activateServer:, slow open, non-blocking
//         typing during load, and reload closing old adapter before new open
//         (S08 acceptance #6)
// ---------------------------------------------------------------------------

@(test)
test_s08_lazy_start_slow_open_and_reload :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ev_mu: sync.Mutex
	shared_ev := make([dynamic]Host_Adapter_Event, 0, 16)
	defer delete(shared_ev)

	ctrl1 := Host_Mock_Ctrl{
		id               = 1,
		mode             = .Context_Hashi,
		rank_deadline_ms = 200,
		open_gate        = true,
		events_mu        = &ev_mu,
		shared_events    = &shared_ev,
	}
	ctrl2 := Host_Mock_Ctrl{
		id               = 2,
		mode             = .Context_Hashi,
		rank_deadline_ms = 200,
		events_mu        = &ev_mu,
		shared_events    = &shared_ev,
	}
	key1, slot1 := host_mock_register(&ctrl1)
	defer host_mock_unregister(slot1)
	key2, slot2 := host_mock_register(&ctrl2)
	defer host_mock_unregister(slot2)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key1},
		initial_model_name = "slow-model-1",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))

	// Worker must NOT be started before the first activateServer: (design 9.2, S08 #6).
	testing.expect(t, session_table_worker(st) == nil)
	testing.expect_value(t, ctrl1.open_calls, 0)

	main_tid := sync.current_thread_id()
	// First activateServer: starts worker and returns immediately while slow open runs on worker thread.
	t_act := time.tick_now()
	controller_activate(ctl)
	act_ms := time.duration_milliseconds(time.tick_since(t_act))
	testing.expect(t, act_ms < 200.0)
	testing.expect(t, session_table_worker(st) != nil)
	testing.expect(t, host_wait_open_entered(&ctrl1, 2 * time.Second))

	sync.mutex_lock(&ctrl1.mu)
	testing.expect(t, ctrl1.open_tid != main_tid)
	testing.expect_value(t, ctrl1.score_calls, 0)
	sync.mutex_unlock(&ctrl1.mu)

	// Menu shows Loading while open is in progress.
	title_buf: [256]u8
	t_loading, tok_l := read_menu_item_title(ctl, .Model_Status, title_buf[:])
	testing.expect(t, tok_l)
	testing.expect(t, strings.contains(t_loading, "読み込み中"))

	// Keys typed while the model is still opening are answered immediately from the dictionary
	// (single unfinished segment stays kana until pause; Enter commits real dictionary conversion).
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "食べる橋")

	// Release slow open -> model becomes Ready with zero score work during open.
	host_release_open(&ctrl1)
	snap1, rok1 := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok1)
	testing.expect_value(t, snap1.model_state, request.Model.Ready)
	sync.mutex_lock(&ctrl1.mu)
	testing.expect_value(t, ctrl1.score_calls, 0)
	sync.mutex_unlock(&ctrl1.mu)

	t_ready, tok_r := read_menu_item_title(ctl, .Model_Status, title_buf[:])
	testing.expect(t, tok_r)
	testing.expect(t, strings.contains(t_ready, "準備完了"))

	// Now gate a running score on ctrl1 and trigger reload to ctrl2 while scoring runs:
	// reload must return immediately, close ctrl1 BEFORE opening ctrl2, and become Ready at have=2.
	sync.mutex_lock(&ctrl1.mu)
	ctrl1.score_gate = true
	ctrl1.score_entered = false
	ctrl1.score_released = false
	sync.mutex_unlock(&ctrl1.mu)

	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, host_wait_score_entered(&ctrl1, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	marks_before_reload := fc.set_marked_calls
	res_before_reload := st.model_results_received
	ignored_before_reload := st.model_results_ignored

	t_rel := time.tick_now()
	testing.expect_value(
		t,
		session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(200), dir = key2}, "model-2"),
		worker.Error.None,
	)
	testing.expect(t, time.duration_milliseconds(time.tick_since(t_rel)) < 100.0)

	host_release_score(&ctrl1)
	snap2, rok2 := worker.wait_for_have(session_table_worker(st), 2, 2 * time.Second)
	testing.expect(t, rok2)
	testing.expect_value(t, snap2.model_state, request.Model.Ready)
	testing.expect(t, pump_until_results(st, res_before_reload + 1, 2 * time.Second))
	// Reload-cancelled round-1 result must leave display unchanged (still "はし", and pause resolves to dict "橋", not "箸").
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect_value(t, fc.set_marked_calls, marks_before_reload)
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, st.model_results_ignored >= ignored_before_reload + 1)

	// Verify Close(ctrl1) strictly preceded Open(ctrl2).
	idx_close1, idx_open2 := -1, -1
	sync.mutex_lock(&ev_mu)
	for ev, i in shared_ev {
		if ev.id == 1 && ev.kind == .Close && idx_close1 == -1 do idx_close1 = i
		if ev.id == 2 && ev.kind == .Open && idx_open2 == -1 do idx_open2 = i
	}
	sync.mutex_unlock(&ev_mu)
	testing.expect(t, idx_close1 >= 0 && idx_open2 > idx_close1)

	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Test 2: Context read once at start (including short right context < 40 chars),
//         model revises homophone from context, and turning context off sends none
//         (S08 acceptance #9 & settings reload at activateServer:)
// ---------------------------------------------------------------------------

@(test)
test_s08_context_start_only_short_right_and_settings_toggle :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 10,
		mode             = .Context_Hashi,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	// Prepare a temporary settings.json so we also test settings hot-reload on activateServer:.
	tmp_dir, tmp_err := os.make_directory_temp("", "imk-s08-settings-test-*", context.allocator)
	testing.expect_value(t, tmp_err, nil)
	defer delete(tmp_dir)
	set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer {
		_ = os.remove(set_path)
		_ = os.remove(tmp_dir)
		delete(set_path)
	}
	init_set := settings.defaults()
	init_set.use_context = true
	testing.expect_value(t, settings.save(set_path, init_set), settings.Error.None)

	Resolver_Ctx :: struct {
		key: string,
	}
	rctx := Resolver_Ctx{key = key}
	test_resolver :: proc(user: rawptr, choice: settings.Model_Choice, models_dir: string, dir_buf: []u8) -> (worker.Model_Config, string) {
		_ = models_dir
		rc := (^Resolver_Ctx)(user)
		if choice == .None {
			return worker.Model_Config{}, ""
		}
		dir := fmt.bprintf(dir_buf, "%s", rc.key)
		return worker.Model_Config{adapter = host_mock_adapter(200), dir = dir}, "host-mock"
	}

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		settings_path = set_path,
		models_dir    = tmp_dir,
		resolver      = test_resolver,
		resolver_user = &rctx,
		use_context   = true,
	}))

	// Document with left = "今" and SHORT right = "で食べる" (only 4 chars < 40 after cursor!).
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "今で食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fake_client_set_cursor_byte(&fc, u32(len("今")))
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// Type "hasi": context read ONCE at composition start; right context "で食べる" (< 40 chars)
	// reaches adapter and revises dictionary "橋" -> "箸"!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)
	testing.expect_value(t, entry.context_read_calls, 1)
	testing.expect_value(t, host_marked_text(&fc), "はし")

	testing.expect(t, pump_until_results(st, 1, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "箸")
	testing.expect_value(t, entry.context_read_calls, 1)

	sync.mutex_lock(&ctrl.mu)
	got_left := string(ctrl.last_left_buf[:ctrl.last_left_len])
	got_right := string(ctrl.last_right_buf[:ctrl.last_right_len])
	testing.expect_value(t, got_left, "今")
	testing.expect_value(t, got_right, "で食べる")
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "今箸で食べる")

	// Now turn `context: false` in settings.json, bump mtime, and re-activate controller:
	// no context is read or sent to the model, so "はし" stays dictionary/no-context "橋".
	time.sleep(20 * time.Millisecond)
	off_set := settings.defaults()
	off_set.use_context = false
	testing.expect_value(t, settings.save(set_path, off_set), settings.Error.None)

	controller_deactivate(ctl)
	controller_activate(ctl)
	testing.expect(t, !st.use_context)

	reads_before := entry.context_read_calls
	res_before := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, entry.context_read_calls, reads_before)
	testing.expect(t, pump_until_results(st, res_before + 1, 2 * time.Second))

	sync.mutex_lock(&ctrl.mu)
	testing.expect_value(t, ctrl.last_left_len, 0)
	testing.expect_value(t, ctrl.last_right_len, 0)
	sync.mutex_unlock(&ctrl.mu)
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")

	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	// L1: Post-commit undo with `use_context == false` must neither read nor cache context.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace, mods = {.Control}}))
	testing.expect_value(t, entry.context_read_calls, reads_before)
	testing.expect(t, !entry.has_context)
	testing.expect_value(t, len(entry.ctx_left), 0)
	testing.expect_value(t, len(entry.ctx_right), 0)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Test 3: Stale, cancelled, late, failed, round-2 fallback, revised-once,
//         closed session free, and 3-failure Off + menu status (S08 #4)
// ---------------------------------------------------------------------------

@(test)
test_s08_stale_late_failed_round2_closed_and_three_failures :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 20,
		mode             = .Round2_Fails,
		rank_deadline_ms = 1000,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(1000), dir = key},
		initial_model_name = "r2-test",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// (a) Round-2 FAILED in classic (!live) mode applies held Round-1 (r1_best) on Space,
	//     while live Edit mode skips Round 2 per the shared `engine.decide_round2` rule!
	// First verify live Edit skips Round 2 even when Round 1 diverges.
	{
		res_live := st.model_results_received
		r2_live := st.model_round2_published
		testing.expect(t, send_ascii_string(ctl, "hashihashi"))
		testing.expect(t, pump_until_results(st, res_live + 1, 2 * time.Second))
		testing.expect_value(t, st.model_round2_published, r2_live)
		testing.expect(t, !entry.sess.comp.held)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// Switch to classic mode (`live = false`) so Round 2 runs per `engine.decide_round2`.
	session_toggle_live(st, id, &c)
	testing.expect(t, !entry.sess.comp.live)

	// Gate scoring while typing "hashihashi" so only the final generation triggers round 1 & 2 cleanly.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	ctrl.score_calls = 0
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	cands_a := engine.session_candidates(&entry.sess)
	testing.expect(t, len(cands_a) >= 2)
	r1_best_a, _ := strings.clone(cands_a[1].surface)
	defer delete(r1_best_a)
	dict_best_a, _ := strings.clone(cands_a[0].surface)
	defer delete(dict_best_a)
	testing.expect(t, r1_best_a != dict_best_a)
	testing.expect_value(t, host_marked_text(&fc), "はしはし")

	// Reset score_calls to 0 for the final generation's round 1 -> round 2 sequence and release gate.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.score_calls = 0
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)

	// Wait until round 2 has been published and resolved (classic_quiet keeps raw kana until Space).
	dl_a := time.tick_add(time.tick_now(), 2 * time.Second)
	for (st.model_round2_published < 1 || entry.sess.comp.refined != entry.sess.comp.gen || entry.sess.comp.held) && time.tick_diff(time.tick_now(), dl_a) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect(t, st.model_round2_published >= 1)
	testing.expect(t, !entry.sess.comp.held)
	testing.expect_value(t, host_marked_text(&fc), "はしはし")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, host_marked_text(&fc), r1_best_a)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// (b) Round-2 LATE (Deadline) also resolves held Round-1 (r1_best_a)!
	sync.mutex_lock(&ctrl.mu)
	ctrl.mode = .Round2_Late
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	ctrl.score_calls = 0
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	r2_before_b := st.model_round2_published
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.score_calls = 0
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)

	dl_b := time.tick_add(time.tick_now(), 2 * time.Second)
	for (st.model_round2_published < r2_before_b + 1 || entry.sess.comp.refined != entry.sess.comp.gen || entry.sess.comp.held) && time.tick_diff(time.tick_now(), dl_b) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect(t, st.model_round2_published >= r2_before_b + 1)
	testing.expect(t, !entry.sess.comp.held)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, host_marked_text(&fc), r1_best_a)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// (c) Round-2 SUCCEEDS applies Round-2's better candidate ("箸置...")!
	sync.mutex_lock(&ctrl.mu)
	ctrl.mode = .Round2_Succeeds
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	ctrl.score_calls = 0
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	r2_before_c := st.model_round2_published
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.score_calls = 0
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)

	dl_c := time.tick_add(time.tick_now(), 2 * time.Second)
	for (st.model_round2_published < r2_before_c + 1 || entry.sess.comp.refined != entry.sess.comp.gen || entry.sess.comp.held) && time.tick_diff(time.tick_now(), dl_c) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect(t, st.model_round2_published >= r2_before_c + 1)
	testing.expect(t, !entry.sess.comp.held)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, strings.has_prefix(host_marked_text(&fc), "箸置"))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// Switch back to live mode for subtests (d)-(g).
	session_toggle_live(st, id, &c)
	testing.expect(t, entry.sess.comp.live)

	// (d) Round-1 LATE (Deadline) changes nothing on screen.
	sync.mutex_lock(&ctrl.mu)
	ctrl.mode = .Always_Deadline
	sync.mutex_unlock(&ctrl.mu)

	res_d := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	marks_d := fc.set_marked_calls
	testing.expect(t, pump_until_results(st, res_d + 1, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect_value(t, fc.set_marked_calls, marks_d)
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// (e) Stale result (superseded by another key before delivery) that WOULD revise
	//     "橋" -> "箸" leaves display and set_marked_calls unchanged and increments ignored.
	{
		ctl_e := create_controller_for_test()
		testing.expect(t, ctl_e != nil)
		defer {
			controller_will_close(ctl_e)
			release_controller(ctl_e)
		}
		id_e := controller_session_id(ctl_e)
		fc_e: Fake_Client
		testing.expect(t, fake_client_init(&fc_e, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_e)
		c_e := fake_client_table(&fc_e)
		testing.expect(t, session_set_client_override(st, id_e, &c_e))
		controller_activate(ctl_e)

		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .Context_Hashi
		ctrl.score_gate = true
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		testing.expect(t, send_ascii_string(ctl_e, "hashi"))
		testing.expect_value(t, host_marked_text(&fc_e), "はし")
		testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))

		// Supersede gen while first score (which will return "箸") is still in flight;
		// keep the exact same reading "はし" and make the newer generation time out so only
		// an erroneous application of the stale result could change "橋" -> "箸".
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .Always_Deadline
		ctrl.score_gate = false
		sync.mutex_unlock(&ctrl.mu)

		testing.expect(t, send_key(ctl_e, engine.Key{kind = .Backspace}))
		testing.expect(t, send_ascii_string(ctl_e, "shi"))
		testing.expect_value(t, host_marked_text(&fc_e), "はし")

		marks_e := fc_e.set_marked_calls
		res_e := st.model_results_received
		ignored_e := st.model_results_ignored
		host_release_score(&ctrl)
		testing.expect(t, pump_until_results(st, res_e + 2, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc_e), "はし")
		testing.expect_value(t, fc_e.set_marked_calls, marks_e)
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc_e), "橋")
		testing.expect(t, st.model_results_ignored >= ignored_e + 2)
		testing.expect(t, send_key(ctl_e, engine.Key{kind = .Enter}))
	}

	// (f) Result for a closed session is freed cleanly with zero client calls.
	{
		ctl2 := create_controller_for_test()
		testing.expect(t, ctl2 != nil)
		id2 := controller_session_id(ctl2)
		fc2: Fake_Client
		testing.expect(t, fake_client_init(&fc2, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc2)
		c2 := fake_client_table(&fc2)
		testing.expect(t, session_set_client_override(st, id2, &c2))
		controller_activate(ctl2)

		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		res_f := st.model_results_received
		testing.expect(t, send_ascii_string(ctl2, "hashi"))
		testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))
		marks_before_close := fc2.set_marked_calls

		// Close and release ctl2 BEFORE releasing score -> result arrives for closed session.
		controller_will_close(ctl2)
		release_controller(ctl2)
		host_release_score(&ctrl)

		testing.expect(t, pump_until_results(st, res_f + 1, 2 * time.Second))
		testing.expect_value(t, fc2.set_marked_calls, marks_before_close)
	}

	// (g) Three consecutive failures switch model Off and menu shows it!
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.mode = .Always_Fail
	sync.mutex_unlock(&ctrl.mu)

	for fail_i in 0 ..< 3 {
		_ = fail_i
		res_before := st.model_results_received
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_until_results(st, res_before + 1, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc), "橋")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	snap_off := worker.snapshot(session_table_worker(st))
	testing.expect_value(t, snap_off.model_state, request.Model.Off)
	testing.expect_value(t, snap_off.fails, u8(3))

	title_buf: [256]u8
	t_off, tok_off := read_menu_item_title(ctl, .Model_Status, title_buf[:])
	testing.expect(t, tok_off)
	testing.expect_value(t, t_off, TEXT_MODEL_OFF)
	testing.expect_value(t, st.model_state, Model_Menu_State.Off)

	// Reload recovers from 3-failure Off back to Ready.
	sync.mutex_lock(&ctrl.mu)
	ctrl.mode = .Normal
	sync.mutex_unlock(&ctrl.mu)
	testing.expect_value(
		t,
		session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(1000), dir = key}, "recovered"),
		worker.Error.None,
	)
	snap_rec, rok_rec := worker.wait_for_have(session_table_worker(st), 2, 2 * time.Second)
	testing.expect(t, rok_rec)
	testing.expect_value(t, snap_rec.model_state, request.Model.Ready)
	t_rec, tok_rec := read_menu_item_title(ctl, .Model_Status, title_buf[:])
	testing.expect(t, tok_rec)
	testing.expect(t, strings.contains(t_rec, "準備完了"))

	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Test 4: Classic mode (live = false) sends requests while kana is shown,
//         Space uses arrived model result, late result revises Convert once,
//         and open Choose list stays frozen (S08 acceptance #5 & design 7.3)
// ---------------------------------------------------------------------------

@(test)
test_s08_classic_mode_requests_and_space :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	// Start with live_default = false (classic mode).
	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = false, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	ctrl := Host_Mock_Ctrl{
		id               = 30,
		mode             = .Context_Hashi,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "classic-mock",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// (a) Model result arrives BEFORE Space: raw kana stays on screen (classic_quiet),
	//     then first Space converts in place directly to context-ranked "箸"!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, pump_until_results(st, 1, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "はし") // classic_quiet!

	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, host_marked_text(&fc), "箸")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "食べる箸")

	// (b) First Space pressed BEFORE model arrives: dictionary "橋" shown, then late model
	//     result revises Convert display ONCE to "箸"!
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	sync.mutex_unlock(&ctrl.mu)

	res_b := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, host_marked_text(&fc), "橋")

	host_release_score(&ctrl)
	testing.expect(t, pump_until_results(st, res_b + 1, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "箸")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// (c) Second Space opens Choose BEFORE model arrives -> model result leaves Choose frozen!
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	sync.mutex_unlock(&ctrl.mu)

	res_c := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) // Convert -> "橋"
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) // Choose -> frozen on "橋"
	testing.expect_value(t, host_marked_text(&fc), "橋")

	host_release_score(&ctrl)
	testing.expect(t, pump_until_results(st, res_c + 1, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, !fc.has_marked)

	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Test 5: Broken settings.json gives defaults, is never overwritten, and
//         surfaces a note in the controller menu (design 4.3)
// ---------------------------------------------------------------------------

@(test)
test_s08_broken_settings_menu_note :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	tmp_dir, tmp_err := os.make_directory_temp("", "imk-s08-broken-settings-*", context.allocator)
	testing.expect_value(t, tmp_err, nil)
	defer delete(tmp_dir)
	set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer {
		_ = os.remove(set_path)
		_ = os.remove(tmp_dir)
		delete(set_path)
	}
	broken_bytes := "{not valid json"
	testing.expect(t, os.write_entire_file(set_path, transmute([]u8)broken_bytes) == nil)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		settings_path = set_path,
		models_dir    = tmp_dir,
		use_context   = true,
	}))

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	controller_activate(ctl)

	testing.expect(t, st.settings_broken)
	title_buf: [256]u8
	note, nok := read_menu_item_title(ctl, .Settings_Broken, title_buf[:])
	testing.expect(t, nok)
	testing.expect_value(t, note, TEXT_MENU_SETTINGS_BROKEN)

	// File must NOT have been overwritten.
	after_bytes, rerr := os.read_entire_file(set_path, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(after_bytes)
	testing.expect_value(t, string(after_bytes), broken_bytes)

	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Test 6: Space -> Escape while round 1 is in flight overwrites st.eng's
//         cached lattice; round 2 must be skipped and round 1's full-reading
//         candidate applied cleanly (S08 review M1)
// ---------------------------------------------------------------------------

@(test)
test_s08_round2_skips_when_engine_lattice_overwritten_by_space_escape :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 40,
		mode             = .Round2_Succeeds,
		rank_deadline_ms = 1000,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(1000), dir = key},
		initial_model_name = "r2-lattice-guard",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// Gate scoring while typing "hashihashi" so only the final 4-kana generation enters round 1.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	ctrl.score_calls = 0
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))

	cands := engine.session_candidates(&entry.sess)
	testing.expect(t, len(cands) >= 2)
	dict_best, _ := strings.clone(cands[0].surface)
	defer delete(dict_best)
	r1_best, _ := strings.clone(cands[1].surface)
	defer delete(r1_best)
	testing.expect(t, r1_best != dict_best)
	testing.expect_value(t, host_marked_text(&fc), "はしはし")

	// Let the initial superseded keystroke exit so the final "はしはし" request enters score and gates there.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_calls = 0
	ctrl.score_entered = false
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
	testing.expect(t, host_wait_score_done_reading(&ctrl, "はしはし", 2 * time.Second))

	// Now "はしはし" round 1 has finished on the worker and is queued on the main runloop (not yet delivered).
	// Before delivery, press Space -> Escape: Space runs segment_candidates("はし") which overwrites st.eng
	// with a 2-kana unconstrained lattice, while Escape returns to .Edit with the same generation!
	r2_before := st.model_round2_published
	revs_before := entry.model_revisions
	res_before := st.model_results_received

	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, entry.sess.comp.mode == .Choose)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, entry.sess.comp.mode == .Edit)
	testing.expect(t, !engine.session_lattice_matches(&entry.sess, "はしはし"))

	// Pump the queued round-1 result: round 2 MUST be skipped (lattice mismatch) and round 1's
	// full-reading candidate `r1_best` applied cleanly without overwriting or dropping it.
	dl := time.tick_add(time.tick_now(), 2 * time.Second)
	for entry.last_applied_gen != entry.sess.comp.gen && time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect(t, st.model_results_received > res_before)
	testing.expect_value(t, st.model_round2_published, r2_before)
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), r1_best)
	_ = revs_before
	testing.expect(t, !entry.sess.comp.held)
	testing.expect_value(t, entry.path_ok_failures, u64(0))

	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), r1_best)
	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Test 7: Multi-session settings hot-reload propagates `live` to all idle
//         sessions, and `activateServer:` reload cancelling a waiting round-2
//         synchronously applies held round-1 (S08 review M3 & M4)
// ---------------------------------------------------------------------------

@(test)
test_s08_multisession_settings_reload_and_waiting_round2_cancel :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 50,
		mode             = .Round2_Succeeds,
		rank_deadline_ms = 1000,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	tmp_dir, tmp_err := os.make_directory_temp("", "imk-s08-multisession-settings-*", context.allocator)
	testing.expect_value(t, tmp_err, nil)
	defer delete(tmp_dir)
	set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer {
		_ = os.remove(set_path)
		_ = os.remove(tmp_dir)
		delete(set_path)
	}

	// Start with live = false in settings.json.
	init_set := settings.defaults()
	init_set.live = false
	init_set.use_context = true
	init_set.model = .Genmai_90M
	testing.expect_value(t, settings.save(set_path, init_set), settings.Error.None)

	Multi_Resolver_Ctx :: struct {
		key: string,
	}
	rctx := Multi_Resolver_Ctx{key = key}
	multi_resolver :: proc(user: rawptr, choice: settings.Model_Choice, models_dir: string, dir_buf: []u8) -> (worker.Model_Config, string) {
		_ = models_dir
		rc := (^Multi_Resolver_Ctx)(user)
		if choice == .None {
			return worker.Model_Config{}, ""
		}
		dir := fmt.bprintf(dir_buf, "%s", rc.key)
		return worker.Model_Config{adapter = host_mock_adapter(1000), dir = dir}, "multi-mock"
	}

	Handoff_Gate :: struct {
		mu:       sync.Mutex,
		cond:     sync.Cond,
		arm:      bool,
		paused:   bool,
		released: bool,
	}
	@(static)
	g_test7_handoff: ^Handoff_Gate
	test7_handoff :: proc(res: ^worker.Result, on_result: worker.Result_Proc, sink_ctx: rawptr) {
		is_target := res != nil && res.meta.round == 1 && res.job != nil && res.job.reading == "はしはし"
		worker.dispatch_to_main_queue(res, on_result, sink_ctx)
		g := g_test7_handoff
		if g != nil && is_target {
			sync.mutex_lock(&g.mu)
			if g.arm {
				g.paused = true
				sync.cond_broadcast(&g.cond)
				for !g.released {
					sync.cond_wait(&g.cond, &g.mu)
				}
			}
			sync.mutex_unlock(&g.mu)
		}
	}

	hgate := Handoff_Gate{}
	g_test7_handoff = &hgate
	defer {
		sync.mutex_lock(&hgate.mu)
		hgate.released = true
		sync.cond_broadcast(&hgate.cond)
		sync.mutex_unlock(&hgate.mu)
		g_test7_handoff = nil
	}

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		settings_path = set_path,
		models_dir    = tmp_dir,
		resolver      = multi_resolver,
		resolver_user = &rctx,
		handoff       = test7_handoff,
		use_context   = true,
	}))

	// Create TWO idle controllers before initial settings load.
	fc_a: Fake_Client
	testing.expect(t, fake_client_init(&fc_a, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_a)
	c_a := fake_client_table(&fc_a)

	fc_b: Fake_Client
	testing.expect(t, fake_client_init(&fc_b, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_b)
	c_b := fake_client_table(&fc_b)

	ctl_a := create_controller_for_test()
	ctl_b := create_controller_for_test()
	testing.expect(t, ctl_a != nil && ctl_b != nil)
	defer {
		controller_will_close(ctl_a)
		release_controller(ctl_a)
		controller_will_close(ctl_b)
		release_controller(ctl_b)
	}
	id_a := controller_session_id(ctl_a)
	id_b := controller_session_id(ctl_b)
	testing.expect(t, session_set_client_override(st, id_a, &c_a))
	testing.expect(t, session_set_client_override(st, id_b, &c_b))

	entry_a, fa := session_table_lookup(st, id_a)
	entry_b, fb := session_table_lookup(st, id_b)
	testing.expect(t, fa && fb)

	// (a) Initial activation of ctl_a loads live=false and propagates it to idle ctl_b too.
	controller_activate(ctl_a)
	testing.expect(t, !entry_a.sess.comp.live)
	testing.expect(t, !entry_b.sess.comp.live)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	controller_activate(ctl_b)
	testing.expect(t, send_ascii_string(ctl_b, "hashi"))
	testing.expect_value(t, host_marked_text(&fc_b), "はし") // classic mode
	testing.expect(t, send_key(ctl_b, engine.Key{kind = .Escape}))

	// (b) Reload settings.json with live=true on ctl_a: mtime advances, idle ctl_b is ALSO updated.
	time.sleep(20 * time.Millisecond)
	live_set := init_set
	live_set.live = true
	testing.expect_value(t, settings.save(set_path, live_set), settings.Error.None)

	controller_activate(ctl_a)
	testing.expect(t, entry_a.sess.comp.live)
	testing.expect(t, entry_b.sess.comp.live)

	// Activating ctl_b now sees unchanged mtime, yet must already use live=true.
	controller_activate(ctl_b)
	testing.expect(t, send_ascii_string(ctl_b, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc_b), "橋") // live mode
	testing.expect(t, send_key(ctl_b, engine.Key{kind = .Escape}))
	pump_main_runloop(0.02)

	// (c) Activate ctl_a in classic mode (where Round 2 runs), hold round-1 and place round-2
	//     into the worker's WAITING slot while the worker thread is busy on a gated dummy job,
	//     then trigger `settings.json` model reload via a second `activateServer:` on ctl_a.
	//     The synchronous `.Cancelled` callback must NOT be dropped by `entry.in_flight > 0`
	//     and must resolve held round-1 immediately.
	controller_activate(ctl_a)
	session_toggle_live(st, id_a, &c_a)
	testing.expect(t, !entry_a.sess.comp.live)
	sync.mutex_lock(&ctrl.mu)
	ctrl.mode = .Round2_Succeeds
	ctrl.score_gate = true
	ctrl.score_entered = false
	ctrl.score_released = false
	ctrl.score_calls = 0
	ctrl.last_done_reading_len = 0
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_ascii_string(ctl_a, "hashihashi"))
	testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))

	cands_a := engine.session_candidates(&entry_a.sess)
	testing.expect(t, len(cands_a) >= 2)
	dict_best_a, _ := strings.clone(cands_a[0].surface)
	defer delete(dict_best_a)
	r1_best_a, _ := strings.clone(cands_a[1].surface)
	defer delete(r1_best_a)
	testing.expect(t, r1_best_a != dict_best_a)
	testing.expect_value(t, host_marked_text(&fc_a), "はしはし")

	// Release gate so final "はしはし" round-1 runs (call_num == 1), dispatches to main loop,
	// and pauses the worker thread inside `test7_handoff` BEFORE returning to the worker loop.
	// That guarantees the round-2 job published by `model_host_on_result` stays in `w.waiting_job`!
	sync.mutex_lock(&hgate.mu)
	hgate.arm = true
	hgate.paused = false
	hgate.released = false
	sync.mutex_unlock(&hgate.mu)

	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.score_calls = 0
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)

	// Wait until worker thread is deterministically paused inside `test7_handoff` after dispatching round-1.
	{
		dl_h := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&hgate.mu)
		for !hgate.paused {
			rem := time.tick_diff(time.tick_now(), dl_h)
			if rem <= 0 do break
			_ = sync.cond_wait_with_timeout(&hgate.cond, &hgate.mu, rem)
		}
		testing.expect(t, hgate.paused)
		sync.mutex_unlock(&hgate.mu)
	}

	// Pump ctl_a's round-1 result: holds round-1 and publishes round-2 into w.waiting_job.
	r2_before := st.model_round2_published
	dl := time.tick_add(time.tick_now(), 2 * time.Second)
	for st.model_round2_published < r2_before + 1 && time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect_value(t, st.model_round2_published, r2_before + 1)
	testing.expect(t, entry_a.sess.comp.held)
	testing.expect_value(t, host_marked_text(&fc_a), "はしはし")

	// Change model in settings.json and re-activate ctl_a: `model_host_on_activate` runs after
	// `entry_a.in_flight` drops to 0, so `worker.reload`'s synchronous `.Cancelled` delivery
	// resolves held round-1 immediately (and Space shows r1_best_a)!
	time.sleep(20 * time.Millisecond)
	off_model_set := live_set
	off_model_set.model = .None
	testing.expect_value(t, settings.save(set_path, off_model_set), settings.Error.None)

	controller_activate(ctl_a)
	testing.expect(t, !entry_a.sess.comp.held)
	testing.expect(t, entry_a.sess.comp.has_result)
	testing.expect_value(t, entry_a.sess.comp.refined, entry_a.sess.comp.gen)
	testing.expect(t, send_key(ctl_a, engine.Key{kind = .Space}))
	testing.expect_value(t, host_marked_text(&fc_a), r1_best_a)

	// Unpause the worker thread so it completes reload to Off cleanly before teardown.
	sync.mutex_lock(&hgate.mu)
	hgate.released = true
	sync.cond_broadcast(&hgate.cond)
	sync.mutex_unlock(&hgate.mu)
	snap_off, rok_off := worker.wait_for_have(session_table_worker(st), 2, 2 * time.Second)
	testing.expect(t, rok_off)
	testing.expect_value(t, snap_off.model_state, request.Model.Off)
	pump_main_runloop(0.02)
}

// G3 acceptance #1 & #2:
//   - Missing genmai-90M falls back to dictionary conversion and names the missing model in menu.
//   - Reloading after an earlier failure (3 consecutive failures -> Off) switches models in one
//     process without blocking keys and closes the old adapter before opening the new one.
@(test)
test_g3_missing_model_and_reload_after_failure_releases_old_adapter :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	testing.expect(t, ok)
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	ev_mu: sync.Mutex
	events := make([dynamic]Host_Adapter_Event, 0, 16)
	defer delete(events)

	ctrl_missing := Host_Mock_Ctrl{
		id            = 1,
		open_fail     = .Not_Found,
		events_mu     = &ev_mu,
		shared_events = &events,
	}
	k_missing, s_missing := host_mock_register(&ctrl_missing)
	defer host_mock_unregister(s_missing)

	ctrl_fail := Host_Mock_Ctrl{
		id            = 2,
		mode          = .Always_Fail,
		events_mu     = &ev_mu,
		shared_events = &events,
	}
	k_fail, s_fail := host_mock_register(&ctrl_fail)
	defer host_mock_unregister(s_fail)

	ctrl_good := Host_Mock_Ctrl{
		id            = 3,
		mode          = .Context_Hashi,
		open_gate     = true,
		events_mu     = &ev_mu,
		shared_events = &events,
	}
	k_good, s_good := host_mock_register(&ctrl_good)
	defer {
		host_release_open(&ctrl_good)
		host_mock_unregister(s_good)
	}

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = k_missing},
		initial_model_name = "genmai-90M",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "ご飯を食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fake_client_set_cursor_byte(&fc, u32(len("ご飯を")))
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer {
		controller_will_close(ctrl)
		release_controller(ctrl)
	}
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctrl)

	w := session_table_worker(st)
	testing.expect(t, w != nil)
	snap1, rok1 := worker.wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, rok1)
	testing.expect_value(t, snap1.model_state, request.Model.Off)
	testing.expect_value(t, snap1.last_open_error, model.Error.Not_Found)

	// Menu must name the missing model explicitly while dictionary conversion keeps working.
	title_buf: [256]u8
	title, tok := read_menu_item_title(ctrl, .Model_Status, title_buf[:])
	testing.expect(t, tok)
	testing.expect_value(t, title, "モデル: genmai-90M 未導入（辞書のみ）")
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))
	testing.expect(t, strings.contains(fake_client_text(&fc), "今日"))

	// Load failing adapter and provoke 3 consecutive failures -> Off.
	testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(200), dir = k_fail}, "genmai-90M"), worker.Error.None)
	snap2, rok2 := worker.wait_for_have(w, 2, 2 * time.Second)
	testing.expect(t, rok2)
	testing.expect_value(t, snap2.model_state, request.Model.Ready)
	for _ in 0 ..< 3 {
		rb := st.model_results_received
		testing.expect(t, send_ascii_string(ctrl, "hashi"))
		testing.expect(t, pump_until_results(st, rb + 1, 2 * time.Second))
		testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))
	}
	testing.expect_value(t, worker.snapshot(w).model_state, request.Model.Off)
	testing.expect_value(t, worker.snapshot(w).fails, u8(3))

	// Reload to gated working model: returns immediately without blocking a key, and closes old
	// adapter (id=2) BEFORE opening new adapter (id=3).
	testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(200), dir = k_good}, "genmai-310M"), worker.Error.None)
	testing.expect(t, host_wait_open_entered(&ctrl_good, 2 * time.Second))

	// Keys must NOT block while the new model is opening.
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))

	host_release_open(&ctrl_good)
	snap3, rok3 := worker.wait_for_have(w, 3, 2 * time.Second)
	testing.expect(t, rok3)
	testing.expect_value(t, snap3.model_state, request.Model.Ready)
	testing.expect_value(t, snap3.fails, u8(0))

	// Verify Close(id=2) preceded Open(id=3) so two models were never in memory together.
	close_2_idx := -1
	open_3_idx := -1
	sync.mutex_lock(&ev_mu)
	for ev, i in events {
		if ev.kind == .Close && ev.id == 2 && close_2_idx < 0 {
			close_2_idx = i
		}
		if ev.kind == .Open && ev.id == 3 && open_3_idx < 0 {
			open_3_idx = i
		}
	}
	sync.mutex_unlock(&ev_mu)
	testing.expect(t, close_2_idx >= 0 && open_3_idx > close_2_idx, "old adapter closed before new model opened")

	// Reload to none closes adapter 3 and enters Off cleanly.
	testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{}, ""), worker.Error.None)
	snap4, rok4 := worker.wait_for_have(w, 4, 2 * time.Second)
	testing.expect(t, rok4)
	testing.expect_value(t, snap4.model_state, request.Model.Off)
	sync.mutex_lock(&ctrl_good.mu)
	closed3 := ctrl_good.close_calls
	sync.mutex_unlock(&ctrl_good.mu)
	testing.expect_value(t, closed3, 1)
}

// ---------------------------------------------------------------------------
// Final-Fixes High 1: Model weights appearing, half-written, repaired, or
// replaced on disk are picked up automatically on the next `activateServer:`
// without restarting or touching `settings.json`. Never checks files in key
// events, and never reloads an unchanged model.
// ---------------------------------------------------------------------------

@(test)
test_final_fixes_high1_model_arrives_half_written_and_replaced_on_activate :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	tmp_dir, derr := os.make_directory_temp("", "imk-high1-weights-*", context.allocator)
	if !testing.expect_value(t, derr, nil) do return
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	models_dir, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	defer delete(models_dir)
	g90_dir, _ := filepath.join({models_dir, "genmai-90M"}, context.allocator)
	defer delete(g90_dir)
	wpath, _ := filepath.join({g90_dir, "konbu.weights"}, context.allocator)
	defer delete(wpath)
	wtmp, _ := filepath.join({g90_dir, "konbu.weights.tmp"}, context.allocator)
	defer delete(wtmp)
	set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(set_path)

	// Disk-backed mock adapter: reads `konbu.weights` and accepts only valid tags:
	//   "VALID-HASHI" -> picks "箸"
	//   "VALID-END"   -> picks "端"
	//   "VALID-FAIL"  -> opens Ready, then fails every score (to trigger 3 failures -> Off)
	// Anything else (e.g. "HALF") returns `.Bad_Format`; missing returns `.Not_Found`.
	Disk_Mock_State :: struct {
		mu:         sync.Mutex,
		open_calls: int,
	}
	Disk_Handle :: struct {
		alloc: runtime.Allocator,
		tag:   string,
	}
	@(static) g_dm: ^Disk_Mock_State
	dm := Disk_Mock_State{}
	g_dm = &dm
	defer { g_dm = nil }

	dm_open :: proc(dir: string, alloc: runtime.Allocator) -> (model.Handle, model.Error) {
		sync.mutex_lock(&g_dm.mu)
		g_dm.open_calls += 1
		sync.mutex_unlock(&g_dm.mu)

		p, jerr := filepath.join({dir, "konbu.weights"}, alloc)
		if jerr != .None do return nil, .Memory
		defer delete(p, alloc)
		data, rerr := os.read_entire_file_from_path(p, alloc)
		if rerr != nil {
			return nil, .Not_Found
		}
		defer delete(data, alloc)
		s := string(data)
		if s != "VALID-HASHI" && s != "VALID-END" && s != "VALID-FAIL" {
			return nil, .Bad_Format
		}
		h, aerr := new(Disk_Handle, alloc)
		if aerr != .None do return nil, .Memory
		tag, terr := strings.clone(s, alloc)
		if terr != .None {
			free(h, alloc)
			return nil, .Memory
		}
		h.alloc = alloc
		h.tag = tag
		return model.Handle(h), .None
	}
	dm_close :: proc(h: model.Handle) {
		if h == nil do return
		dh := (^Disk_Handle)(h)
		al := dh.alloc
		delete(dh.tag, al)
		free(dh, al)
	}
	dm_info :: proc(h: model.Handle) -> model.Info {
		_ = h
		return model.Info{name = "genmai-90M", max_tokens = 256, backend = "mock", rank_deadline_ms = 200}
	}
	dm_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = cancel
		dh := (^Disk_Handle)(h)
		if dh.tag == "VALID-FAIL" {
			return .Failed
		}
		want := "箸" if dh.tag == "VALID-HASHI" else "端"
		for cand, i in r.candidates {
			lp: f32 = -0.1 if cand == want else -8.0
			out[i] = model.Score{log_prob = lp, kkc_log_prob = lp, has_kkc_log_prob = true, diverge_at = -1}
		}
		return .Done
	}
	dm_resolver :: proc(user: rawptr, choice: settings.Model_Choice, mdir: string, buf: []u8) -> (worker.Model_Config, string) {
		_ = user
		if choice == .None {
			return {}, ""
		}
		name := settings.model_name(choice)
		s := fmt.bprintf(buf, "%s/%s", mdir, name)
		return worker.Model_Config{
			adapter = model.Adapter{
				name             = "genmai-90M",
				rank_deadline_ms = 200,
				open             = dm_open,
				close            = dm_close,
				info             = dm_info,
				score            = dm_score,
			},
			dir = s,
		}, name
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	// Note: `settings.json` does NOT even exist yet; default model is `genmai-90M`.
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		settings_path = set_path,
		models_dir    = models_dir,
		resolver      = dm_resolver,
		use_context   = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))

	// 1. First activation with default genmai-90M missing -> .Missing, dictionary works.
	controller_activate(ctl)
	w := session_table_worker(st)
	testing.expect(t, w != nil)
	snap1, rok1 := worker.wait_for_have(w, 1, 2 * time.Second)
	testing.expect(t, rok1)
	testing.expect_value(t, snap1.model_state, request.Model.Off)
	testing.expect_value(t, snap1.last_open_error, model.Error.Not_Found)
	testing.expect_value(t, dm.open_calls, 1)

	// Re-activate while still missing -> NO reload!
	controller_activate(ctl)
	testing.expect_value(t, worker.snapshot(w).want, u32(1))
	testing.expect_value(t, dm.open_calls, 1)

	// 2. Half-written weights appear (no settings.json change) -> typing a key MUST NOT trigger file check or load!
	testing.expect(t, os.make_directory_all(g90_dir) == nil)
	testing.expect(t, os.write_entire_file(wpath, transmute([]u8)string("HALF")) == nil)

	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, worker.snapshot(w).want, u32(1))
	testing.expect_value(t, dm.open_calls, 1)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// 3. Next activation sees the half-written file -> tries open -> fails .Bad_Format (never opened for good).
	controller_activate(ctl)
	snap2, rok2 := worker.wait_for_have(w, 2, 2 * time.Second)
	testing.expect(t, rok2)
	testing.expect_value(t, snap2.model_state, request.Model.Off)
	testing.expect_value(t, snap2.last_open_error, model.Error.Bad_Format)
	testing.expect_value(t, dm.open_calls, 2)

	// Re-activate with unchanged half-written file -> no spurious retry.
	controller_activate(ctl)
	testing.expect_value(t, worker.snapshot(w).want, u32(2))
	testing.expect_value(t, dm.open_calls, 2)

	// 4. Complete valid weights put in place (still NO settings.json!) -> next activation loads & ranks!
	testing.expect(t, os.write_entire_file(wtmp, transmute([]u8)string("VALID-HASHI")) == nil)
	testing.expect(t, os.rename(wtmp, wpath) == nil)
	controller_activate(ctl)
	snap3, rok3 := worker.wait_for_have(w, 3, 2 * time.Second)
	testing.expect(t, rok3)
	testing.expect_value(t, snap3.model_state, request.Model.Ready)
	testing.expect_value(t, dm.open_calls, 3)

	// Verify model actively ranks "hashi" -> "箸" (dictionary best is "橋").
	res_b := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, pump_until_results(st, res_b + 1, 2 * time.Second))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "箸")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// 5. Re-activating without any file change does NOT reload the loaded model.
	controller_activate(ctl)
	testing.expect_value(t, worker.snapshot(w).want, u32(3))
	testing.expect_value(t, dm.open_calls, 3)

	// 6. Replacing weights with a new valid file (atomic rename, no settings.json change) reloads on activate.
	testing.expect(t, os.write_entire_file(wtmp, transmute([]u8)string("VALID-END")) == nil)
	testing.expect(t, os.rename(wtmp, wpath) == nil)
	controller_activate(ctl)
	snap4, rok4 := worker.wait_for_have(w, 4, 2 * time.Second)
	testing.expect(t, rok4)
	testing.expect_value(t, snap4.model_state, request.Model.Ready)
	testing.expect_value(t, dm.open_calls, 4)

	res_c := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, pump_until_results(st, res_c + 1, 2 * time.Second))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "端")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// 7. Recovery after 3 runtime failures: replace weights -> next activation reloads & recovers.
	testing.expect(t, os.write_entire_file(wtmp, transmute([]u8)string("VALID-FAIL")) == nil)
	testing.expect(t, os.rename(wtmp, wpath) == nil)
	controller_activate(ctl)
	snap5, rok5 := worker.wait_for_have(w, 5, 2 * time.Second)
	testing.expect(t, rok5 && snap5.model_state == .Ready)
	for _ in 0 ..< 3 {
		rb := st.model_results_received
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_until_results(st, rb + 1, 2 * time.Second))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}
	testing.expect_value(t, worker.snapshot(w).model_state, request.Model.Off)
	testing.expect_value(t, worker.snapshot(w).fails, u8(3))

	testing.expect(t, os.write_entire_file(wtmp, transmute([]u8)string("VALID-HASHI")) == nil)
	testing.expect(t, os.rename(wtmp, wpath) == nil)
	controller_activate(ctl)
	snap6, rok6 := worker.wait_for_have(w, 6, 2 * time.Second)
	testing.expect(t, rok6)
	testing.expect_value(t, snap6.model_state, request.Model.Ready)
	testing.expect_value(t, snap6.fails, u8(0))
}

// ---------------------------------------------------------------------------
// Final-Fixes Medium 2: Generation gate (`core/rank`), draft surface,
// `core/request.begin_generate`, `engine.verify_reading`, novel-surface
// scoring, and `core/compose.add_generated` run end-to-end through
// `KonbuInputController` + `worker` for live conversion and the candidate list.
// ---------------------------------------------------------------------------

@(test)
test_final_fixes_medium2_generation_live_list_cancel_and_frozen_choose :: proc(t: ^testing.T) {
	// Build a dictionary where "はし" has top lattice candidates "橋", "箸" PLUS a valid
	// dictionary surface "端" ("はし") that we keep OUT of Pass-1 candidates by setting high
	// cost on "端" and filling 16 other low-cost entries — OR even simpler: use "はしはし"
	// where "端箸" is a valid reading-verified combination ("端"+"箸") absent from top-16!
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	Gen_Host_Ctrl :: struct {
		mu:                 sync.Mutex,
		cond:               sync.Cond,
		gen_calls:          int,
		last_beams:         int,
		last_draft_buf:     [64]u8,
		last_draft_len:     int,
		exact_argmax:       bool, // when true, Pass 1 reports exact argmax (should skip live generation)
		emit_unverified:    bool, // when true, emit invalid-reading "山山" + valid "端箸"
		gen_gate:           bool,
		gen_entered:        bool,
		gen_released:       bool,
		gen_saw_cancel:     bool,
		gen_deadline:       bool,
	}
	@(static) g_ghc: ^Gen_Host_Ctrl
	ghc := Gen_Host_Ctrl{emit_unverified = true}
	g_ghc = &ghc
	defer { g_ghc = nil }

	gh_open :: proc(dir: string, alloc: runtime.Allocator) -> (model.Handle, model.Error) {
		_ = dir
		_ = alloc
		return model.Handle(rawptr(g_ghc)), .None
	}
	gh_close :: proc(h: model.Handle) { _ = h }
	gh_info :: proc(h: model.Handle) -> model.Info {
		_ = h
		return model.Info{name = "gen-host", max_tokens = 256, backend = "mock", rank_deadline_ms = 2000}
	}
	gh_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = cancel
		ctrl := (^Gen_Host_Ctrl)(h)
		sync.mutex_lock(&ctrl.mu)
		ex := ctrl.exact_argmax
		sync.mutex_unlock(&ctrl.mu)
		for cand, i in r.candidates {
			if cand == "端端端" {
				// Novel verified generated candidate (27th of 27 combos, absent from top-16) beats Pass 1!
				out[i] = model.Score{log_prob = -0.05, kkc_log_prob = -0.05, has_kkc_log_prob = true, diverge_at = 0}
			} else if cand == "山山山" {
				// Would win if unverified surfaces were ever scored!
				out[i] = model.Score{log_prob = -0.01, kkc_log_prob = -0.01, has_kkc_log_prob = true, diverge_at = 0}
			} else {
				// Pass 1: give candidates[1] highest kkc_log_prob so it is chosen as draft_surface,
				// while staying > 3 nats below the verified novel candidate (-0.05) so the novel
				// candidate overcomes `beam_dict_penalty = 1500` even with empty context (`dict_weight = 7`).
				lp: f32 = -4.0 if i == 1 else -6.0
				out[i] = model.Score{
					log_prob         = lp,
					kkc_log_prob     = lp,
					has_kkc_log_prob = true,
					diverge_at       = -1 if ex else 0,
				}
			}
		}
		return .Done
	}
	gh_gen :: proc(h: model.Handle, r: model.Generate_Request, cancel: ^u32, out: []model.Generated_Candidate, alloc: runtime.Allocator) -> (int, model.Status) {
		ctrl := (^Gen_Host_Ctrl)(h)
		sync.mutex_lock(&ctrl.mu)
		ctrl.gen_calls += 1
		ctrl.last_beams = r.num_beams
		n := min(len(r.draft_surface), len(ctrl.last_draft_buf))
		ctrl.last_draft_len = n
		if n > 0 {
			copy(ctrl.last_draft_buf[:n], transmute([]u8)r.draft_surface[:n])
		}
		gated := ctrl.gen_gate
		want_dl := ctrl.gen_deadline
		emit_unv := ctrl.emit_unverified
		if gated {
			ctrl.gen_entered = true
			sync.cond_broadcast(&ctrl.cond)
		}
		sync.mutex_unlock(&ctrl.mu)

		if gated {
			for i := 0; i < 4000; i += 1 {
				if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
					sync.mutex_lock(&ctrl.mu)
					ctrl.gen_saw_cancel = true
					sync.mutex_unlock(&ctrl.mu)
					return 0, .Cancelled
				}
				sync.mutex_lock(&ctrl.mu)
				rel := ctrl.gen_released
				sync.mutex_unlock(&ctrl.mu)
				if rel do break
				time.sleep(500 * time.Microsecond)
			}
		}
		if want_dl {
			return 0, .Deadline
		}
		if len(out) == 0 {
			return 0, .Done
		}
		cnt := 0
		if emit_unv && len(out) >= 2 {
			// Emit unverified "山山山" (wrong reading for "はしはしはし") first, then verified "端端端".
			s0, _ := strings.clone("山山山", alloc)
			out[cnt] = model.Generated_Candidate{surface = s0, log_prob = -0.01, exact_canonical_kkc = true}
			cnt += 1
		}
		s1, _ := strings.clone("端端端", alloc)
		out[cnt] = model.Generated_Candidate{surface = s1, log_prob = -0.05, exact_canonical_kkc = true}
		cnt += 1
		return cnt, .Done
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	adp := model.Adapter{
		name             = "gen-host",
		rank_deadline_ms = 2000,
		open             = gh_open,
		close            = gh_close,
		info             = gh_info,
		score            = gh_score,
		generate         = gh_gen,
	}
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = adp, dir = "mock-gen"},
		initial_model_name = "gen-host",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// 1. Live mode (`live = true`): "hashihashihashi" has 27 combinations > 16, so "端端端" is
	//    absent from Pass 1 top-16. Live generation runs 1-beam (`should_run_live_generation`),
	//    passes `draft_surface = cands[1].surface`, verifies "端端端", joins via
	//    `core/compose.add_generated`, wins live conversion, AND appears in the Space list!
	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	cands_p1 := engine.session_candidates(&entry.sess)
	testing.expect(t, len(cands_p1) == 16)
	for pc in cands_p1 {
		testing.expect(t, pc.surface != "端端端", "端端端 must be absent from Pass-1 top-16")
	}
	draft_want, _ := strings.clone(cands_p1[1].surface)
	defer delete(draft_want)

	dl1 := time.tick_add(time.tick_now(), 2 * time.Second)
	for entry.sess.comp.refined != entry.sess.comp.gen && time.tick_diff(time.tick_now(), dl1) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect_value(t, entry.sess.comp.refined, entry.sess.comp.gen)
	testing.expect_value(t, entry.sess.comp.gen_cands, u8(1))
	testing.expect(t, st.model_generations_delivered >= 1)
	// Non-final prefix segment updated immediately from generated candidate, last segment waits for pause.
	testing.expect_value(t, host_marked_text(&fc), "端はしはし")
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "端端端")
	testing.expect_value(t, ghc.last_beams, 1)
	testing.expect_value(t, string(ghc.last_draft_buf[:ghc.last_draft_len]), draft_want)

	// Open the candidate list with Space: verified generated candidate "端端端" joins the list
	// (projected cleanly onto aligned segments, e.g. [0,2) "端" + [2,6) "端端" or [0,6) "端端端")
	// and unverified "山山山" is absent.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, entry.sess.comp.mode == .Choose)
	seg_cands, _ := engine.session_seg_candidates(&entry.sess)
	testing.expect(t, len(seg_cands) >= 1 && (seg_cands[0].surface == "端端端" || seg_cands[0].surface == "端"))
	for sc in seg_cands {
		testing.expect(t, sc.surface != "山山山", "unverified surface must never enter list")
	}
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "端端端")

	// 2. Classic mode (`live = false`): 5-beam (`should_run_generation`) runs, rejects unverified
	//    "山山山" (even with higher score -0.01!), accepts verified "端端端", wins on Space, and joins list.
	session_toggle_live(st, id, &c)
	testing.expect(t, !entry.sess.comp.live)
	sync.mutex_lock(&ghc.mu)
	ghc.gen_calls = 0
	sync.mutex_unlock(&ghc.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	dl2 := time.tick_add(time.tick_now(), 2 * time.Second)
	for entry.sess.comp.refined != entry.sess.comp.gen && time.tick_diff(time.tick_now(), dl2) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect_value(t, entry.sess.comp.gen_cands, u8(1))
	testing.expect_value(t, ghc.last_beams, model.MAX_BEAMS)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) // Edit -> Convert
	testing.expect_value(t, host_marked_text(&fc), "端端端")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) // Convert -> Choose
	seg_cands2, _ := engine.session_seg_candidates(&entry.sess)
	testing.expect(t, len(seg_cands2) >= 1 && (seg_cands2[0].surface == "端端端" || seg_cands2[0].surface == "端"))
	for sc in seg_cands2 {
		testing.expect(t, sc.surface != "山山山")
	}
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	// 3. Exact argmax on Pass 1 in live mode skips generation (`should_run_live_generation == false`).
	session_toggle_live(st, id, &c)
	testing.expect(t, entry.sess.comp.live)
	sync.mutex_lock(&ghc.mu)
	ghc.exact_argmax = true
	ghc.gen_calls = 0
	sync.mutex_unlock(&ghc.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	dl3 := time.tick_add(time.tick_now(), 2 * time.Second)
	for entry.sess.comp.refined != entry.sess.comp.gen && time.tick_diff(time.tick_now(), dl3) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect_value(t, ghc.gen_calls, 0)
	testing.expect_value(t, entry.sess.comp.gen_cands, u8(0))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 4. Newer key cancels generation at once without delaying the key event; stale generated text is dropped.
	sync.mutex_lock(&ghc.mu)
	ghc.exact_argmax = false
	ghc.gen_gate = true
	ghc.gen_entered = false
	ghc.gen_released = false
	ghc.gen_saw_cancel = false
	sync.mutex_unlock(&ghc.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	{
		dl_g := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&ghc.mu)
		for !ghc.gen_entered {
			rem := time.tick_diff(time.tick_now(), dl_g)
			if rem <= 0 do break
			_ = sync.cond_wait_with_timeout(&ghc.cond, &ghc.mu, rem)
		}
		testing.expect(t, ghc.gen_entered)
		sync.mutex_unlock(&ghc.mu)
	}
	// Type a new key while generation is blocked: must return immediately and cancel generation.
	t_key0 := time.tick_now()
	testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = 'a'}))
	key_ms := time.duration_milliseconds(time.tick_since(t_key0))
	testing.expect(t, key_ms < 50.0)
	{
		dl_c := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl_c) > 0 {
			sync.mutex_lock(&ghc.mu)
			saw := ghc.gen_saw_cancel
			sync.mutex_unlock(&ghc.mu)
			if saw do break
			time.sleep(2 * time.Millisecond)
		}
		sync.mutex_lock(&ghc.mu)
		testing.expect(t, ghc.gen_saw_cancel)
		ghc.gen_gate = false
		ghc.gen_released = true
		sync.cond_broadcast(&ghc.cond)
		sync.mutex_unlock(&ghc.mu)
	}
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	pump_main_runloop(0.02)

	// 5. Open `Choose` list is NEVER mutated when generation finishes while the list is open.
	sync.mutex_lock(&ghc.mu)
	ghc.gen_gate = true
	ghc.gen_entered = false
	ghc.gen_released = false
	ghc.gen_saw_cancel = false
	sync.mutex_unlock(&ghc.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	{
		dl_g := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&ghc.mu)
		for !ghc.gen_entered {
			rem := time.tick_diff(time.tick_now(), dl_g)
			if rem <= 0 do break
			_ = sync.cond_wait_with_timeout(&ghc.cond, &ghc.mu, rem)
		}
		testing.expect(t, ghc.gen_entered)
		sync.mutex_unlock(&ghc.mu)
	}
	// Open the candidate list BEFORE releasing generation.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, entry.sess.comp.mode == .Choose)
	chosen_before, _ := strings.clone(host_marked_text(&fc))
	defer delete(chosen_before)
	testing.expect(t, chosen_before != "端端端")

	res_before_choose := st.model_results_received
	sync.mutex_lock(&ghc.mu)
	ghc.gen_gate = false
	ghc.gen_released = true
	sync.cond_broadcast(&ghc.cond)
	sync.mutex_unlock(&ghc.mu)
	testing.expect(t, pump_until_results(st, res_before_choose + 1, 2 * time.Second))
	testing.expect(t, entry.sess.comp.mode == .Choose)
	testing.expect_value(t, entry.sess.comp.gen_cands, u8(0))
	testing.expect_value(t, host_marked_text(&fc), chosen_before)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 5b. Chosen candidate is NEVER changed when generation finishes after user confirms a choice via digit.
	sync.mutex_lock(&ghc.mu)
	ghc.gen_gate = true
	ghc.gen_entered = false
	ghc.gen_released = false
	ghc.gen_saw_cancel = false
	sync.mutex_unlock(&ghc.mu)

	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	{
		dl_g := time.tick_add(time.tick_now(), 2 * time.Second)
		sync.mutex_lock(&ghc.mu)
		for !ghc.gen_entered {
			rem := time.tick_diff(time.tick_now(), dl_g)
			if rem <= 0 do break
			_ = sync.cond_wait_with_timeout(&ghc.cond, &ghc.mu, rem)
		}
		testing.expect(t, ghc.gen_entered)
		sync.mutex_unlock(&ghc.mu)
	}
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, entry.sess.comp.mode == .Choose)
	// Confirm candidate #2 with digit '2': closes Choose, sets `refined = gen`, cancels worker!
	testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = '2'}))
	testing.expect(t, entry.sess.comp.mode == .Edit)
	testing.expect_value(t, entry.sess.comp.refined, entry.sess.comp.gen)
	chosen_after_digit, _ := strings.clone(host_marked_text(&fc))
	defer delete(chosen_after_digit)
	testing.expect(t, chosen_after_digit != "端端端")

	sync.mutex_lock(&ghc.mu)
	ghc.gen_gate = false
	ghc.gen_released = true
	sync.cond_broadcast(&ghc.cond)
	sync.mutex_unlock(&ghc.mu)
	pump_main_runloop(0.03)
	testing.expect_value(t, host_marked_text(&fc), chosen_after_digit)
	testing.expect_value(t, entry.sess.comp.gen_cands, u8(0))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 6. Late generation (.Deadline) is ignored and leaves display & fails untouched.
	sync.mutex_lock(&ghc.mu)
	ghc.gen_deadline = true
	sync.mutex_unlock(&ghc.mu)
	res_dl := st.model_results_received
	testing.expect(t, send_ascii_string(ctl, "hashihashihashi"))
	testing.expect(t, pump_until_results(st, res_dl + 1, 2 * time.Second))
	testing.expect_value(t, entry.sess.comp.gen_cands, u8(0))
	testing.expect(t, host_marked_text(&fc) != "端端端")
	testing.expect_value(t, worker.snapshot(session_table_worker(st)).fails, u8(0))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
}

@(test)
test_word_panel_context_after_choice :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	// Drive the asynchronous worker through the real controller.
	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 30,
		mode             = .Context_Hashi,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "word-mock",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space, mods = {.Option}}))
	entry, _ := session_table_lookup(st,id)
	s := &entry.sess
	if !testing.expect(t, s.words.count == 2 && s.words.by_word) do return
	pick := -1
	for cand,i in s.seg_cands {
		if cand.surface == "端" do pick = i
	}
	if !testing.expect(t, pick >= 0 && pick < 9) do return
	testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = '1'+rune(pick)}))
	testing.expect(t, s.comp.mode == .Choose)
	deadline := time.tick_add(time.tick_now(), 2*time.Second)
	for entry.active_ticket != 0 && time.tick_diff(time.tick_now(),deadline) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect_value(t, entry.active_ticket, u32(0))
	testing.expect_value(t, host_marked_text(&fc), "端端")
	testing.expect_value(t, s.seg_cands[0].surface,"端")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Right}))
	testing.expect_value(t, s.focused_seg,1)
	testing.expect_value(t, s.seg_cands[0].surface,"端")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc),"端端")
}

@(private = "package")
pump_entry_idle :: proc(entry: ^Session_Entry, timeout: time.Duration) -> bool {
	dl := time.tick_add(time.tick_now(), timeout)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		done := entry.sess.comp.mode == .Empty ||
			entry.sess.comp.reading < 2 ||
			(entry.active_ticket == 0 && !entry.sess.comp.held && entry.sess.comp.refined == entry.sess.comp.gen)
		if done do return true
		pump_main_runloop(0.005)
	}
	return false
}

@(private = "file")
send_latin_word :: proc(ctl: rawptr, word: string) -> bool {
	for i in 0 ..< len(word) {
		c := word[i]
		if !send_key(ctl, engine.Key{kind = .Char, r = rune(c), latin = c}) do return false
	}
	return true
}

@(test)
test_part_a_ambiguous_english_controller_and_worker :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"まけ", "負け", 3, 3, 2000},
		{"まけ", "負", 3, 3, 2600},
		{"を", "を", 5, 5, 1000},
		{"ま", "ま", 3, 3, 2500},
		{"んらな", "ンラナ", 3, 3, 2000},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ma", "ま", ""},
		{"ke", "け", ""},
		{"wo", "を", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 40,
		mode             = .English_Context,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "en-mock",
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// 1. Ambiguous "make" with English context (both sides): shows Japanese at once on keystroke,
	//    switches ONCE to "make" when model resolves (zero flicker, allow_self_lm_skip == false).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするにはコマンド", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("ビルドするには")))
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect_value(t, host_marked_text(&fc), "まけ") // calm append, no wait!
		marks_before := fc.set_marked_calls

		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		// Point 6: ENGLISH_ROUND is not requested until calm pause; screen stays calm until pause.
		testing.expect_value(t, host_marked_text(&fc), "まけ")
		testing.expect_value(t, fc.set_marked_calls, marks_before)
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "make")
		testing.expect(t, !ctrl.saw_english_skip_true)

		// Point 5: Space on shown English keeps "make" first (d > 0 > -1.47) and "負け" second;
		// second Space moves to "負け"; Escape restores "make".
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, entry.sess.comp.mode, engine.Session{}.comp.mode == .Empty ? .Choose : .Choose)
		testing.expect_value(t, host_marked_text(&fc), "make")
		cands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "make" && cands[1].surface == "負け")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, host_marked_text(&fc), "負け")

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect_value(t, host_marked_text(&fc), "make")
		testing.expect(t, entry.sess.english.visible)

		// Enter commits "make "; Undo (Ctrl+Backspace) removes text and space together and restores "まけ" -> "負け".
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "ビルドするにはmake コマンド")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Undo}))
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, host_marked_text(&fc), "負け")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect_value(t, fake_client_text(&fc), "ビルドするにはコマンド")
	}

	// 2. Ambiguous "make" with Japanese context stays Japanese.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "試合はです", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("試合は")))
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "負け")
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "試合は負けです")
	}

	// 3. Left-only small difference stays Japanese; with right context switches to English;
	//    no context stays Japanese without sending an English comparison round.
	{
		fc_small_left: Fake_Client
		testing.expect(t, fake_client_init(&fc_small_left, "SMALL", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_small_left)
		c1 := fake_client_table(&fc_small_left)
		testing.expect(t, session_set_client_override(st, id, &c1))
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc_small_left), "負け")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

		fc_small_both: Fake_Client
		testing.expect(t, fake_client_init(&fc_small_both, "SMALLコマンド", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_small_both)
		fake_client_set_cursor_byte(&fc_small_both, u32(len("SMALL")))
		c2 := fake_client_table(&fc_small_both)
		testing.expect(t, session_set_client_override(st, id, &c2))
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc_small_both), "make")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

		fc_no_ctx: Fake_Client
		testing.expect(t, fake_client_init(&fc_no_ctx, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_no_ctx)
		c3 := fake_client_table(&fc_no_ctx)
		testing.expect(t, session_set_client_override(st, id, &c3))
		en_calls_before := ctrl.english_score_calls
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc_no_ctx), "負け")
		testing.expect_value(t, ctrl.english_score_calls, en_calls_before)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 4. Backspace into and out of ambiguous word ("makex" -> BS -> "make" -> BS -> "ま").
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_latin_word(ctl, "makex"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")

		testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
		testing.expect(t, !entry.sess.english.visible && !entry.sess.english.matched)
		testing.expect_value(t, host_marked_text(&fc), "ま")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 5. Newer key cancels in-flight ENGLISH_ROUND; late result is ignored.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.gate_english_only = true
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		en_before := ctrl.english_score_calls
		testing.expect(t, send_latin_word(ctl, "make"))
		// Finish Round 1, then fire calm pause so ENGLISH_ROUND gets published and enters score_gate.
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
			sync.mutex_lock(&ctrl.mu)
			entered := ctrl.english_score_calls > en_before
			sync.mutex_unlock(&ctrl.mu)
			if entered do break
		}
		testing.expect(t, ctrl.english_score_calls > en_before)

		// Newer key 'a' arrives while ENGLISH_ROUND is running -> cancels it.
		testing.expect(t, send_latin_word(ctl, "a"))
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = false
		ctrl.gate_english_only = false
		ctrl.score_released = true
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		pump_main_runloop(0.05)

		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, strings.has_prefix(host_marked_text(&fc), "負け"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 6. Mode changes (Romaji -> Roman commits shown English; live -> classic clears to raw kana)
	//    and client failure on insert retries cleanly without losing text.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")
		controller_set_mode(ctl, INPUT_MODE_ROMAN)
		testing.expect_value(t, fake_client_text(&fc), "ビルドするにはmake")
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")
		session_toggle_live(st, id, &c)
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "まけ")
		session_toggle_live(st, id, &c)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Client failure on Enter insert retries cleanly.
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")
		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "ビルドするにはmakemake ")
	}

	// 7. Kana mode with active model (Point 7): both "Hello" (くいりりら) and "you" (んらな)
	//    stay Japanese before the model decides, then switch on pause via raw Self-LM d > 0.5
	//    without using ENGLISH_BASE_ROUND.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		controller_set_mode(ctl, INPUT_MODE_KANA)
		base_calls_before := ctrl.english_base_score_calls
		hello_word := "Hello"
		hello_codes := [5]u16{4, 14, 37, 37, 31}
		for kc, i in hello_codes {
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(hello_word[i:i+1], kc)))
		}
		// Before calm pause, Japanese is shown (replaces immediate likely_english preview).
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "くいりりら")
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		// Stays calm until pause, then switches once to "Hello" without baseline round.
		testing.expect_value(t, host_marked_text(&fc), "くいりりら")
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "Hello")
		testing.expect_value(t, ctrl.english_base_score_calls, base_calls_before)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// "you" in Kana mode (んらな -> ンラナ): stays Japanese before decision, switches on pause.
		you_word := "you"
		you_codes := [3]u16{0x10, 0x1F, 0x20}
		for kc, i in you_codes {
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(you_word[i:i+1], kc)))
		}
		testing.expect_value(t, host_marked_text(&fc), "んらな")
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "you")
		testing.expect_value(t, ctrl.english_base_score_calls, base_calls_before)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "ビルドするにはyou ")
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	}

	// 8. Late ENGLISH_ROUND (.Deadline): ambiguous word stays Japanese and applies held Round 1.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .English_Late
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc), "負け")
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 9. Left-only baseline `b` cache: first left-only "make" runs one extra ENGLISH_BASE_ROUND
	//    (still one visible mark change, finding English even when raw d < 0), second hits cache
	//    with zero extra base request; whitespace-only left context stays Japanese without requests;
	//    cache clears on model reload, 60 s privacy timeout, and secure input; late ENGLISH_BASE_ROUND
	//    stays Japanese; newer key cancels in-flight ENGLISH_BASE_ROUND.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .English_Context
		sync.mutex_unlock(&ctrl.mu)

		// Clear cache cleanly first via reload.
		testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(200), dir = key}, "en-mock"), worker.Error.None)
		_, rok2 := worker.wait_for_have(session_table_worker(st), 2, 2 * time.Second)
		testing.expect(t, rok2)
		testing.expect_value(t, st.english_base_count, 0)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		// First left-only "make": misses baseline cache -> sends ENGLISH_BASE_ROUND once, switches to "make" on pause.
		base_before := ctrl.english_base_score_calls
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect_value(t, host_marked_text(&fc), "まけ")
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")
		testing.expect_value(t, ctrl.english_base_score_calls, base_before + 1)
		testing.expect_value(t, st.english_base_count, 1)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Second left-only "make": hits cache -> NO extra ENGLISH_BASE_ROUND request!
		base_before = ctrl.english_base_score_calls
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")
		testing.expect_value(t, ctrl.english_base_score_calls, base_before)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Finding 4: whitespace-only left context ("   \t　") stays Japanese with no English request.
		fc_ws: Fake_Client
		testing.expect(t, fake_client_init(&fc_ws, "   \t　", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_ws)
		c_ws := fake_client_table(&fc_ws)
		testing.expect(t, session_set_client_override(st, id, &c_ws))
		en_before_ws := ctrl.english_score_calls
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc_ws), "負け")
		testing.expect_value(t, ctrl.english_score_calls, en_before_ws)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Cache clears after 60 s privacy timeout.
		testing.expect(t, st.english_base_count > 0)
		g_part_b_clock_ns += PRIVACY_EXPIRE_NS + 1
		_, _ = session_expire_all_privacy(st)
		testing.expect_value(t, st.english_base_count, 0)

		// Repopulate cache, then verify model reload clears it.
		testing.expect(t, session_set_client_override(st, id, &c))
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "make")
		testing.expect_value(t, st.english_base_count, 1)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(200), dir = key}, "en-mock"), worker.Error.None)
		testing.expect_value(t, st.english_base_count, 0)
		_, rok3 := worker.wait_for_have(session_table_worker(st), 3, 2 * time.Second)
		testing.expect(t, rok3)

		// Late ENGLISH_BASE_ROUND (.Deadline): baseline `b` not available in time -> stays Japanese.
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .English_Base_Late
		sync.mutex_unlock(&ctrl.mu)
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "負け")
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, st.english_base_count, 0)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Newer key cancels in-flight ENGLISH_BASE_ROUND; late result ignored.
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .English_Context
		ctrl.score_gate = true
		ctrl.gate_english_base_only = true
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)
		base_before = ctrl.english_base_score_calls
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
			sync.mutex_lock(&ctrl.mu)
			entered := ctrl.english_base_score_calls > base_before
			sync.mutex_unlock(&ctrl.mu)
			if entered do break
		}
		testing.expect(t, ctrl.english_base_score_calls > base_before)
		testing.expect(t, send_latin_word(ctl, "a"))
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = false
		ctrl.gate_english_base_only = false
		ctrl.score_released = true
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		pump_main_runloop(0.05)
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, !entry.english_pending_valid)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Repopulate cache and confirm secure input clears it immediately.
		testing.expect(t, send_latin_word(ctl, "make"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, st.english_base_count, 1)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 10. Finding 3: ENGLISH_ROUND requires exact active ticket, accepted session_scores result,
	//     and sets english.visible ONLY when applied to the client.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするにはコマンド", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("ビルドするには")))
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		// Synthesize a valid-looking ENGLISH_ROUND worker.Result favoring English.
		make_en_result :: proc(entry: ^Session_Entry, ticket: u32) -> ^worker.Result {
			r := new(worker.Result)
			r._allocator = context.allocator
			j := new(worker.Job)
			j.allocator = context.allocator
			j.left = strings.clone("ビルドするには")
			j.right = strings.clone("コマンド")
			j.reading = strings.clone("まけ")
			j.candidates = make([]string, 2)
			j.candidates[0] = strings.clone("負け")
			j.candidates[1] = strings.clone("make")
			r.kind = .Rank
			r.ticket = ticket
			r.delivery = .Scores
			r.status = .Scores
			r.meta = worker.Job_Meta{session_id = u64(entry.id), gen = entry.sess.comp.gen, round = ENGLISH_ROUND, live = true}
			r.job = j
			r.score_count = 2
			r.scores[0] = model.Score{log_prob = -3.2, kkc_log_prob = -0.2, has_kkc_log_prob = true, diverge_at = -1}
			r.scores[1] = model.Score{log_prob = -13.0, kkc_log_prob = -12.0, has_kkc_log_prob = true, diverge_at = -1}
			return r
		}

		// Pause worker by setting mode to Japanese context so we can drive exact edge cases.
		testing.expect(t, send_latin_word(ctl, "make"))
		invalidate_entry_request(st, entry)
		// (a) active_ticket == 0: ENGLISH_ROUND with non-zero or zero ticket must be ignored.
		testing.expect_value(t, entry.active_ticket, u32(0))
		entry.sess.comp.refined = 0
		model_host_on_result(make_en_result(entry, 999), rawptr(st))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "まけ")

		// (b) Exact ticket matches, but generation is already refined (session_scores returns accepted=false):
		//     must NOT set english.visible or touch client.
		entry.active_ticket = 777
		entry.sess.comp.refined = entry.sess.comp.gen
		model_host_on_result(make_en_result(entry, 777), rawptr(st))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "まけ")

		// (c) Exact ticket matches and session_scores accepts, but mark_state == .None (will NOT apply to client):
		//     must NOT set english.visible!
		entry.active_ticket = 778
		entry.sess.comp.refined = 0
		saved_mark := entry.mark_state
		entry.mark_state = .None
		model_host_on_result(make_en_result(entry, 778), rawptr(st))
		entry.mark_state = saved_mark
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "まけ")

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 11. Secure input: clears baseline cache, no model request, no English switch, keys pass through.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .English_Context
		sync.mutex_unlock(&ctrl.mu)
		st.is_secure_input = proc() -> bool { return true }
		defer { st.is_secure_input = nil }

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		pub_before := st.model_requests_published
		testing.expect(t, !send_key(ctl, engine.Key{kind = .Char, r = 'm', latin = 'm'}))
		testing.expect_value(t, st.english_base_count, 0)
		testing.expect_value(t, st.model_requests_published, pub_before)
		testing.expect(t, !fc.has_marked)
	}
}

@(private = "file")
g_part_b_clock_ns: i64

@(private = "file")
part_b_test_clock :: proc() -> i64 {
	return g_part_b_clock_ns
}

@(test)
test_part_b_own_text_context_no_document_access :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"たべる", "食べる", 3, 3, 2000},
		{"かわ", "川", 3, 3, 2000},
		{"を", "を", 5, 5, 1000},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"be", "べ", ""},
		{"ru", "る", ""},
		{"wa", "わ", ""},
		{"wo", "を", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 41,
		mode             = .Context_Hashi,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "ctx-mock",
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// 1. Client WITHOUT document access: committing "食べる" keeps it as left context so "はし" -> "箸" (not "橋").
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.example.Electron", no_document_access = true}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc), "箸")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "食べる箸")
		testing.expect_value(t, entry.own_left, "食べる箸")
	}

	// 2. Context range cap: own_left keeps at most `context_range` trailing Unicode characters.
	{
		session_table_set_context_range(st, model.Context_Range{kind = .Chars, chars = 3})
		defer session_table_set_context_range(st, model.default_context_range())

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{no_document_access = true}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_ascii_string(ctl, "kyouha"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		// "今日は食べる" (6 chars) trimmed to last 3 chars -> "食べる".
		testing.expect_value(t, entry.own_left, "食べる")
	}

	// 3. Dropped on pass-through keys (arrows, Return, Tab, Delete/Backspace, shortcuts, Roman mode).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{no_document_access = true}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		pass_keys := [?]engine.Key{
			{kind = .Left},
			{kind = .Right},
			{kind = .Up},
			{kind = .Down},
			{kind = .Enter},
			{kind = .Backspace},
			{kind = .Pass_Mod, mods = {.Command}},
			{kind = .Pass_Mod, mods = {.Control}},
		}
		for pk in pass_keys {
			testing.expect(t, send_ascii_string(ctl, "taberu"))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			testing.expect_value(t, entry.own_left, "食べる")
			testing.expect(t, !send_key(ctl, pk))
			testing.expect_value(t, entry.own_left, "")
		}

		// Tab via NSEvent in imp_handle_event also drops own_left.
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", KEYCODE_TAB)))
		testing.expect_value(t, entry.own_left, "")

		// Roman mode key pass-through drops own_left.
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		controller_set_mode(ctl, INPUT_MODE_ROMAN)
		testing.expect(t, !send_key(ctl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, entry.own_left, "")
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	}

	// 4. Dropped on client change, focus change, privacy timeout, secure input, and use_context = false.
	{
		fc1: Fake_Client
		fc2: Fake_Client
		testing.expect(t, fake_client_init(&fc1, "", Fake_Client_Config{no_document_access = true}))
		defer fake_client_destroy(&fc1)
		testing.expect(t, fake_client_init(&fc2, "", Fake_Client_Config{no_document_access = true}))
		defer fake_client_destroy(&fc2)
		c1 := fake_client_table(&fc1)
		c2 := fake_client_table(&fc2)

		// Client change drops own_left.
		testing.expect(t, session_set_client_override(st, id, &c1))
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		testing.expect(t, session_set_client_override(st, id, &c2))
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc2), "橋") // did NOT inherit fc1's "食べる"!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

		// Focus change (deactivate/activate) drops own_left.
		testing.expect(t, session_set_client_override(st, id, &c1))
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		controller_deactivate(ctl)
		testing.expect_value(t, entry.own_left, "")
		controller_activate(ctl)

		// Privacy timeout (60 s) drops own_left.
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		g_part_b_clock_ns += PRIVACY_EXPIRE_NS + 1
		_, _ = session_expire_all_privacy(st)
		testing.expect_value(t, entry.own_left, "")

		// Secure input drops own_left.
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		st.is_secure_input = proc() -> bool { return true }
		testing.expect(t, !send_key(ctl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect_value(t, entry.own_left, "")
		st.is_secure_input = nil

		// use_context = false drops own_left and does not record new commits.
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる")
		session_table_set_use_context(st, false)
		testing.expect_value(t, entry.own_left, "")
		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "")
		session_table_set_use_context(st, true)
	}

	// 5. Real document context ALWAYS wins over any own_left, and undo corrects own_left.
	{
		fc_doc: Fake_Client
		testing.expect(t, fake_client_init(&fc_doc, "川を渡る", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_doc)
		c_doc := fake_client_table(&fc_doc)
		testing.expect(t, session_set_client_override(st, id, &c_doc))

		// Even if own_left held "食べる" from earlier, a readable client's real context ("川を渡る") wins.
		append_entry_own_left(st, entry, &c_doc, "食べる", current_time_ns(st))
		testing.expect_value(t, entry.own_left, "食べる")
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc_doc), "橋")
		testing.expect_value(t, entry.own_left, "")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

		// Undo corrects own_left by stripping the undone committed suffix while keeping earlier text.
		clear_entry_own_left(st, entry)
		append_entry_own_left(st, entry, &c_doc, "前段橋", current_time_ns(st))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Undo}))
		testing.expect_value(t, entry.own_left, "前段")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 6. Finding 2: Client that claims document access (supportsProperty + valid selectedRange +
	//    valid committed_range on commit) while every stringFromRange read fails MUST keep and use
	//    own_left when text must exist (cursor > 0 or document length > 0), whereas a client that
	//    is genuinely empty at the cursor still wins and discards own_left.
	{
		// 6a. Commit side (`committed_range` valid) + cursor > 0 with throw_on_string_from_range.
		fc_unreadable: Fake_Client
		testing.expect(t, fake_client_init(&fc_unreadable, "", Fake_Client_Config{
			bundle_id                  = "com.example.BrokenAX",
			throw_on_string_from_range = true,
		}))
		defer fake_client_destroy(&fc_unreadable)
		c_unr := fake_client_table(&fc_unreadable)
		testing.expect(t, session_set_client_override(st, id, &c_unr))

		testing.expect(t, send_ascii_string(ctl, "taberu"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		// Client reported a valid committed_range {0, 3}, yet own_left still recorded "食べる".
		testing.expect(t, entry.has_undo_range && range_valid(entry.undo_commit_range))
		testing.expect_value(t, entry.own_left, "食べる")

		// Next word at cursor 3 (> 0): stringFromRange fails, so own_left ("食べる") wins -> "箸".
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc_unreadable), "箸")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, entry.own_left, "食べる箸")

		// 6b. Same with unwritten_actual_range = true and cursor at 0 while document length > 0.
		fc_unwritten: Fake_Client
		testing.expect(t, fake_client_init(&fc_unwritten, "既存文書", Fake_Client_Config{
			bundle_id              = "com.example.BrokenAX2",
			unwritten_actual_range = true,
		}))
		defer fake_client_destroy(&fc_unwritten)
		fake_client_set_cursor_u16(&fc_unwritten, 0)
		c_unw := fake_client_table(&fc_unwritten)
		testing.expect(t, session_set_client_override(st, id, &c_unw))
		append_entry_own_left(st, entry, &c_unw, "食べる", current_time_ns(st))

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc_unwritten), "箸")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// 6c. Client that is REALLY empty at the cursor (doc="", sel={0,0}, length=0):
		//     real empty document MUST win and discard own_left -> "橋" (not "箸").
		fc_empty: Fake_Client
		testing.expect(t, fake_client_init(&fc_empty, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_empty)
		c_emp := fake_client_table(&fc_empty)
		testing.expect(t, session_set_client_override(st, id, &c_emp))
		append_entry_own_left(st, entry, &c_emp, "食べる", current_time_ns(st))
		testing.expect_value(t, entry.own_left, "食べる")

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc_empty), "橋")
		testing.expect_value(t, entry.own_left, "")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// 6d. Client that is REALLY empty on the current line ("\n", sel={1,0}, readable in Line mode):
		//     left_read_ok == true -> real empty line MUST win and discard own_left -> "橋".
		session_table_set_context_range(st, model.context_range_line())
		defer session_table_set_context_range(st, model.default_context_range())
		fc_newline: Fake_Client
		testing.expect(t, fake_client_init(&fc_newline, "\n", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_newline)
		c_nl := fake_client_table(&fc_newline)
		testing.expect(t, session_set_client_override(st, id, &c_nl))
		append_entry_own_left(st, entry, &c_nl, "食べる", current_time_ns(st))

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect_value(t, host_marked_text(&fc_newline), "橋")
		testing.expect_value(t, entry.own_left, "")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}
}

@(test)
test_kana_mode_self_lm_letters_decision :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"ちり", "地理", 3, 3, 1800},
		{"か", "か", 5, 5, 900},
		{"が", "が", 5, 5, 900},
		{"らの", "らの", 3, 3, 1800},
		{"のら", "野良", 3, 3, 1800},
		{"みこ", "巫女", 3, 3, 1800},
		{"な", "な", 5, 5, 900},
		{"はし", "橋", 3, 3, 1800},
		{"はし", "箸", 3, 3, 2100},
	}
	md := build_test_mock_dict(extra_entries[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 47,
		mode             = .English_Context,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "kana-mock",
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	controller_set_mode(ctl, INPUT_MODE_KANA)

	send_kana_seq :: proc(c: rawptr, word: string, codes: []u16) -> bool {
		for kc, i in codes {
			if !controller_send_key_event(c, make_raw_char_event(word[i:i + 1], kc)) do return false
		}
		return true
	}

	// 1. `konbu` with NO context at all (d = +2.5 > 0.5):
	//    - Japanese shown before decision;
	//    - Calm pause switches ONCE to "konbu" with 0 ENGLISH_BASE_ROUND calls;
	//    - Return after decision commits "konbu";
	//    - Undo restores Japanese reading (stays Japanese!) and Space opens list with BOTH!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		base_before := ctrl.english_base_score_calls
		konbu_codes := [5]u16{0x28, 0x1F, 0x2D, 0x0B, 0x20} // k,o,n,b,u -> の,ら,み,こ,な
		testing.expect(t, send_kana_seq(ctl, "konbu", konbu_codes[:]))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "konbu")
		testing.expect_value(t, ctrl.english_base_score_calls, base_before)

		// First Space keeps "konbu" (index 0, whole_comp) without collapsing segments;
		// second Space gives best Japanese; Escape from first Space restores "konbu".
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands, focused := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "konbu" && cands[0].whole_comp && cands[1].surface != "konbu")
		testing.expect_value(t, host_marked_text(&fc), "konbu")
		testing.expect(t, len(entry.sess.display_segs) >= 2)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect(t, host_marked_text(&fc) != "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect_value(t, host_marked_text(&fc), "konbu")

		// Return commits "konbu "; Undo removes text and space together and gives Japanese back!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "konbu ")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Undo}))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, host_marked_text(&fc) != "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		ucands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(ucands) >= 2 && ucands[1].surface == "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 2. Return BEFORE decision commits Japanese (gated ENGLISH_ROUND);
	//    late ENGLISH_ROUND also keeps Japanese.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.gate_english_only = true
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		alt_codes := [3]u16{0x00, 0x25, 0x11} // a,l,t -> ち,り,か
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		// Wait until ENGLISH_ROUND enters gate (decision not yet delivered).
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
			sync.mutex_lock(&ctrl.mu)
			entered := ctrl.score_entered
			sync.mutex_unlock(&ctrl.mu)
			if entered do break
		}
		// Return before decision commits Japanese ("地理か")!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "地理か")

		sync.mutex_lock(&ctrl.mu)
		ctrl.score_released = true
		ctrl.score_gate = false
		ctrl.gate_english_only = false
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		pump_main_runloop(0.02)
	}

	// 3. `ok` without context stays `らの` (d = -1.1), Space offers `ok` first (d > -1.47);
	//    after `ターミナルで` switches to `ok` (d = +0.9 > 0.5).
	{
		fc_no: Fake_Client
		testing.expect(t, fake_client_init(&fc_no, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_no)
		c_no := fake_client_table(&fc_no)
		testing.expect(t, session_set_client_override(st, id, &c_no))

		ok_codes := [2]u16{0x1F, 0x28} // o,k -> ら,の
		testing.expect(t, send_kana_seq(ctl, "ok", ok_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc_no), "らの")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		oc, ofoc := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, ofoc, 0)
		testing.expect(t, len(oc) >= 2 && oc[0].surface == "ok" && oc[1].surface == "らの")
		testing.expect_value(t, host_marked_text(&fc_no), "ok")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, host_marked_text(&fc_no), "らの")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_no), "らの")

		fc_ctx: Fake_Client
		testing.expect(t, fake_client_init(&fc_ctx, "ターミナルで", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_ctx)
		c_ctx := fake_client_table(&fc_ctx)
		testing.expect(t, session_set_client_override(st, id, &c_ctx))

		testing.expect(t, send_kana_seq(ctl, "ok", ok_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc_ctx), "ok")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_ctx), "ターミナルでok ")
	}

	// 4. Japanese word typed with letter keys only (`はし` via f,d): stays Japanese (`橋`).
	// 5. After a voicing key (`゛`) or symbol (`"`), composition reverts to Japanese immediately!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		fd_codes := [2]u16{0x03, 0x02} // f,d -> は,し
		testing.expect(t, send_kana_seq(ctl, "fd", fd_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "橋")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// `alt` -> pause shows "alt" -> voicing key `゛` brings Japanese back (`地理が`).
		alt_codes := [3]u16{0x00, 0x25, 0x11}
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "alt")

		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("[", 0x21))) // ゛ -> ちりが
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, !entry.calm.shown_english)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "地理が")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// `alt` -> pause shows "alt" -> symbol `"` (Shift+0x27) brings Japanese back (`地理か"`).
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "alt")

		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\"", 0x27, NSEVENT_MOD_SHIFT)))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect(t, !entry.calm.shown_english)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "地理か\"")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 6. Real IMK controller (staged_commits = true): sentence-end rollover (`はし。` + `alt`
	//    and `はし。` + `"alt`), `.Choose` rollover, and automatic cap-trim (> 40 kana) in both
	//    Kana and Romaji modes.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		fd_codes := [2]u16{0x03, 0x02}       // f,d -> は,し
		alt_codes := [3]u16{0x00, 0x25, 0x11} // a,l,t -> ち,り,か

		// (a) Sentence-end rollover: `はし。` + `alt` -> tracks "alt" (not "lt"), switches to "alt".
		testing.expect(t, send_kana_seq(ctl, "fd", fd_codes[:]))
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(".", 0x2F, NSEVENT_MOD_SHIFT))) // 。
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "alt")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		rcands, rfoc := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, rfoc, 0)
		testing.expect(t, len(rcands) >= 2 && rcands[0].surface == "alt" && rcands[1].surface == "地理か")
		testing.expect_value(t, host_marked_text(&fc), "alt")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, host_marked_text(&fc), "地理か")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "橋。alt ")

		// (b) Sentence-end rollover with leading `"`: `はし。` + `"alt` -> MUST keep `"` and NOT switch to "alt".
		testing.expect(t, send_kana_seq(ctl, "fd", fd_codes[:]))
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(".", 0x2F, NSEVENT_MOD_SHIFT))) // 。
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\"", 0x27, NSEVENT_MOD_SHIFT))) // "
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, !entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "\"地理か")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "橋。alt 橋。\"地理か")

		// (c) `.Choose` rollover: open list on `はし`, then type `alt` -> tracks "alt" completely.
		testing.expect(t, send_kana_seq(ctl, "fd", fd_codes[:]))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect(t, entry.sess.comp.mode == .Choose)
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "alt")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "橋。alt 橋。\"地理か橋alt ")

		// (d) Cap-trim (> 40 kana) in Kana mode through real controller: triggering key 'a' is preserved!
		fc_cap: Fake_Client
		testing.expect(t, fake_client_init(&fc_cap, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_cap)
		c_cap := fake_client_table(&fc_cap)
		testing.expect(t, session_set_client_override(st, id, &c_cap))

		for _ in 0 ..< 20 {
			testing.expect(t, send_kana_seq(ctl, "fd", fd_codes[:]))
		}
		testing.expect_value(t, entry.sess.comp.reading, u16(40))
		testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
		testing.expect(t, entry.sess.comp.reading < 43) // cap-trim fired on 41st kana ('a')
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		// Navigate to the segment whose reading is `ちりか` (starts at the triggering 'a' key) and verify `"alt"` is 2nd!
		found_alt := false
		for _ in 0 ..< len(entry.sess.display_segs) {
			cc, _ := engine.session_seg_candidates(&entry.sess)
			if len(cc) >= 2 && cc[0].surface == "地理か" && cc[1].surface == "alt" {
				found_alt = true
				break
			}
			testing.expect(t, send_key(ctl, engine.Key{kind = .Right}))
		}
		testing.expect(t, found_alt)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// (e) Cap-trim (> 40 kana) in Romaji mode through real controller: triggering key is preserved!
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		for _ in 0 ..< 20 {
			testing.expect(t, send_ascii_string(ctl, "hashi"))
		}
		testing.expect_value(t, entry.sess.comp.reading, u16(40))
		testing.expect(t, send_ascii_string(ctl, "kikai"))
		testing.expect(t, entry.sess.comp.reading < 43)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		found_kikai := false
		for _ in 0 ..< len(entry.sess.display_segs) {
			cc, _ := engine.session_seg_candidates(&entry.sess)
			for cand in cc {
				if cand.surface == "kikai" {
					found_kikai = true
					break
				}
			}
			if found_kikai do break
			testing.expect(t, send_key(ctl, engine.Key{kind = .Right}))
		}
		testing.expect(t, found_kikai)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
}

@(test)
test_part_b_kana_letters_list_timing_and_guard :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"ちり", "地理", 3, 3, 1800},
		{"ちり", "散り", 3, 3, 2200},
		{"か", "か", 3, 3, 900},
		{"らの", "らの", 3, 3, 1800},
		{"のら", "野良", 3, 3, 1800},
		{"みこ", "巫女", 3, 3, 1800},
		{"な", "な", 5, 5, 900},
		{"はし", "橋", 3, 3, 1800},
		{"はし", "箸", 3, 3, 2100},
	}
	md := build_test_mock_dict(extra_entries[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_part_b_clock_ns = 1_000_000_000
	st.now_mono_ns = part_b_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 48,
		mode             = .English_Context,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "kana-list-mock",
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	controller_set_mode(ctl, INPUT_MODE_KANA)

	send_kana_seq :: proc(c: rawptr, word: string, codes: []u16) -> bool {
		for kc, i in codes {
			if !controller_send_key_event(c, make_raw_char_event(word[i:i + 1], kc)) do return false
		}
		return true
	}

	ok_codes := [2]u16{0x1F, 0x28}                     // o,k -> ら,の
	fd_codes := [2]u16{0x03, 0x02}                     // f,d -> は,し
	konbu_codes := [5]u16{0x28, 0x1F, 0x2D, 0x0B, 0x20} // k,o,n,b,u -> の,ら,み,こ,な

	// 1. Japanese word with context (`川に` + `はし` via f,d + `をかける`, d = -2.5 <= -1.47):
	//    Japanese stays first, typed letters second.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "川にをかける", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("川に")))
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_kana_seq(ctl, "fd", fd_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "橋")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands, focused := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "橋" && cands[1].surface == "fd")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 2. Scores arrived BEFORE Space (after calm pause settled):
	//    `konbu` opens with `"konbu"` first immediately with zero extra model requests.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_kana_seq(ctl, "konbu", konbu_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible && entry.calm.shown_english)
		reqs_before := st.model_requests_published
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, st.model_requests_published, reqs_before)
		cands, focused := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "konbu" && cands[0].whole_comp)
		testing.expect_value(t, host_marked_text(&fc), "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Right}))
		testing.expect(t, !entry.sess.whole_comp_preview)
		testing.expect(t, host_marked_text(&fc) != "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 3. Scores arrive AFTER Space (while ENGLISH_ROUND is in flight):
	//    Space opens immediately with Japanese first, then reorders ONCE to letters first when scores arrive!
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.gate_english_only = true
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_kana_seq(ctl, "ok", ok_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		// Press Space BEFORE pause/ENGLISH_ROUND: keys never wait, opens Japanese first and launches ENGLISH_ROUND!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		c_before, f_before := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, f_before, 0)
		testing.expect(t, len(c_before) >= 2 && c_before[0].surface == "らの" && c_before[1].surface == "ok")
		testing.expect_value(t, host_marked_text(&fc), "らの")
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
			sync.mutex_lock(&ctrl.mu)
			entered := ctrl.score_entered
			sync.mutex_unlock(&ctrl.mu)
			if entered do break
		}

		// Release gate -> ENGLISH_ROUND delivers -> list reorders ONCE to `"ok"` first!
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_released = true
		ctrl.score_gate = false
		ctrl.gate_english_only = false
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

		c_after, f_after := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, f_after, 0)
		testing.expect(t, len(c_after) >= 2 && c_after[0].surface == "ok" && c_after[1].surface == "らの")
		testing.expect_value(t, host_marked_text(&fc), "ok")
		// Return commits "ok ".
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "ok ")
	}

	// 4. Scores arrive AFTER Space while Round 1 was still in flight (multi-segment `konbu`):
	//    opens Japanese first without waiting, then reorders ONCE keeping segments uncollapsed!
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.gate_english_only = false
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_kana_seq(ctl, "konbu", konbu_codes[:]))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		c_before, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(c_before) >= 2 && c_before[0].surface != "konbu" && c_before[1].surface == "konbu")

		sync.mutex_lock(&ctrl.mu)
		ctrl.score_released = true
		ctrl.score_gate = false
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		dl4 := time.tick_add(time.tick_now(), 2 * time.Second)
		for entry.active_ticket != 0 && time.tick_diff(time.tick_now(), dl4) > 0 {
			pump_main_runloop(0.005)
		}
		testing.expect_value(t, entry.active_ticket, u32(0))

		c_after, f_after := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, f_after, 0)
		testing.expect(t, len(c_after) >= 2 && c_after[0].surface == "konbu" && c_after[0].whole_comp)
		testing.expect(t, len(entry.sess.display_segs) >= 2)
		testing.expect_value(t, host_marked_text(&fc), "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 5. Scores arrive AFTER the user moved (Down then Up) or scrolled: NEVER reorders!
	{
		for kind in ([2]int{0, 1}) {
			sync.mutex_lock(&ctrl.mu)
			ctrl.score_gate = true
			ctrl.gate_english_only = true
			ctrl.score_entered = false
			ctrl.score_released = false
			sync.mutex_unlock(&ctrl.mu)

			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			testing.expect(t, session_set_client_override(st, id, &c))

			testing.expect(t, send_kana_seq(ctl, "ok", ok_codes[:]))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			dl := time.tick_add(time.tick_now(), 2 * time.Second)
			for time.tick_diff(time.tick_now(), dl) > 0 {
				pump_main_runloop(0.005)
				sync.mutex_lock(&ctrl.mu)
				entered := ctrl.score_entered
				sync.mutex_unlock(&ctrl.mu)
				if entered do break
			}
			if kind == 0 {
				// Move Down then Up back to index 0 before scores arrive.
				testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
				testing.expect(t, send_key(ctl, engine.Key{kind = .Up}))
			} else {
				// Scroll panel before scores arrive.
				panel_on_scroll(rawptr(st), 0)
			}

			sync.mutex_lock(&ctrl.mu)
			ctrl.score_released = true
			ctrl.score_gate = false
			ctrl.gate_english_only = false
			sync.cond_broadcast(&ctrl.cond)
			sync.mutex_unlock(&ctrl.mu)
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

			c_after, _ := engine.session_seg_candidates(&entry.sess)
			testing.expect(t, len(c_after) >= 2 && c_after[0].surface == "らの" && c_after[1].surface == "ok")
			testing.expect_value(t, host_marked_text(&fc), "らの")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		}
	}

	// 6. Late result (English_Late) and error (Always_Fail): list stays Japanese first, letters second.
	{
		for err_mode in ([2]Host_Adapter_Mode{.English_Late, .Always_Fail}) {
			sync.mutex_lock(&ctrl.mu)
			ctrl.mode = err_mode
			sync.mutex_unlock(&ctrl.mu)

			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			testing.expect(t, session_set_client_override(st, id, &c))

			testing.expect(t, send_kana_seq(ctl, "ok", ok_codes[:]))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			cands, _ := engine.session_seg_candidates(&entry.sess)
			testing.expect(t, len(cands) >= 2 && cands[0].surface == "らの" && cands[1].surface == "ok")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		}
	}

	// 7. Own-text context in Kana mode (client with no_document_access) feeds into English decision.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.mode = .English_Context
		sync.mutex_unlock(&ctrl.mu)

		fc_own: Fake_Client
		testing.expect(t, fake_client_init(&fc_own, "", Fake_Client_Config{
			bundle_id          = "com.apple.Terminal",
			no_document_access = true,
		}))
		defer fake_client_destroy(&fc_own)
		c_own := fake_client_table(&fc_own)
		testing.expect(t, session_set_client_override(st, id, &c_own))
		append_entry_own_left(st, entry, &c_own, "ターミナルで", current_time_ns(st))

		testing.expect(t, send_kana_seq(ctl, "ok", ok_codes[:]))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		fire_calm_pause_for_test(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc_own), "ok")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		oc, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(oc) >= 2 && oc[0].surface == "ok" && oc[1].surface == "らの")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_own), "ok ")
	}

	// 8. Regression (High Finding #1): multi-segment `alt` (`ちり` + `か`) with First_Whole leading
	//    -> pinning seg 0 triggers real WORD_ROUND -> deliver_word_scores -> apply_word_scores.
	//    Verifies marked text stays pinned (never corrupted to "altか"), no candidate is dropped/leaked,
	//    and no empty candidate is inserted.
	{
		alt_codes := [3]u16{0x00, 0x25, 0x11} // a,l,t -> ち,り,か
		check_list_intact :: proc(t: ^testing.T, list: []engine.Seg_Candidate) {
			for c, i in list {
				testing.expect(t, len(c.surface) > 0)
				for j in i + 1 ..< len(list) {
					testing.expect(t, !(list[j].surface == c.surface && list[j].whole_comp == c.whole_comp))
				}
			}
		}

		// 8a. 2nd Space to "地理" -> Right (move_word -> pin_word -> WORD_ROUND).
		{
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			testing.expect(t, session_set_client_override(st, id, &c))

			testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			fire_calm_pause_for_test(st)
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			testing.expect_value(t, host_marked_text(&fc), "alt")

			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			testing.expect_value(t, host_marked_text(&fc), "alt")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			testing.expect_value(t, host_marked_text(&fc), "地理か")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Right}))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

			testing.expect_value(t, entry.sess.display_segs[0].surface, "地理")
			testing.expect_value(t, host_marked_text(&fc), "地理か")
			seg0_list := engine.word_candidates(&entry.sess, 0)
			testing.expect(t, len(seg0_list) >= 6)
			check_list_intact(t, seg0_list)
			testing.expect_value(t, seg0_list[0].surface, "地理")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, engine.Typed_Slot.Second_Whole)
			testing.expect_value(t, seg0_list[2].surface, "al")
			testing.expect_value(t, seg0_list[3].surface, "ALT")
			testing.expect_value(t, seg0_list[4].surface, "Alt")
			testing.expect_value(t, seg0_list[5].surface, "チリ")

			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		}

		// 8b. Option+Space + digit '2' ("地理" -> session_choose -> pin_word -> WORD_ROUND).
		{
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			testing.expect(t, session_set_client_override(st, id, &c))

			testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			fire_calm_pause_for_test(st)
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

			testing.expect(t, send_key(ctl, engine.Key{kind = .Space, mods = {.Option}}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = '2'}))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

			testing.expect_value(t, entry.sess.display_segs[0].surface, "地理")
			testing.expect_value(t, host_marked_text(&fc), "地理か")
			seg0_list := engine.word_candidates(&entry.sess, 0)
			testing.expect(t, len(seg0_list) >= 6)
			check_list_intact(t, seg0_list)
			testing.expect_value(t, seg0_list[0].surface, "地理")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, engine.Typed_Slot.Second_Whole)
			testing.expect_value(t, seg0_list[2].surface, "al")
			testing.expect_value(t, seg0_list[3].surface, "ALT")
			testing.expect_value(t, seg0_list[4].surface, "Alt")
			testing.expect_value(t, seg0_list[5].surface, "チリ")

			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		}

		// 8c. Pinning segment 0's own letters ("al", Second_Seg) via Down, Down -> Right -> WORD_ROUND.
		{
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			testing.expect(t, session_set_client_override(st, id, &c))

			testing.expect(t, send_kana_seq(ctl, "alt", alt_codes[:]))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
			fire_calm_pause_for_test(st)
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down})) // "地理"
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down})) // "al"
			testing.expect_value(t, host_marked_text(&fc), "alか")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Right}))
			testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

			testing.expect_value(t, entry.sess.display_segs[0].surface, "al")
			testing.expect_value(t, host_marked_text(&fc), "alか")
			seg0_list := engine.word_candidates(&entry.sess, 0)
			testing.expect(t, len(seg0_list) >= 6)
			check_list_intact(t, seg0_list)
			testing.expect_value(t, seg0_list[0].surface, "al")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, engine.Typed_Slot.Second_Whole)
			testing.expect_value(t, seg0_list[2].surface, "チリ")

			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		}
	}

	// 9. Regression (Low Finding #2): pressing Escape from Choose back to Edit while an
	//    ENGLISH_ROUND launched in Choose (before Round 1 finished) is still in flight must NOT
	//    publish a duplicate ENGLISH_ROUND for the same generation.
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.gate_english_only = false
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_kana_seq(ctl, "konbu", konbu_codes[:]))
		// Space before Round 1 finishes: publishes ENGLISH_ROUND in Choose.
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, entry.active_round, ENGLISH_ROUND)
		reqs_before_esc := st.model_requests_published
		ticket_before_esc := entry.active_ticket

		// Escape back to Edit while ENGLISH_ROUND is still in flight: no duplicate publish!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect_value(t, st.model_requests_published, reqs_before_esc)
		testing.expect_value(t, entry.active_ticket, ticket_before_esc)
		testing.expect_value(t, entry.active_round, ENGLISH_ROUND)

		sync.mutex_lock(&ctrl.mu)
		ctrl.score_released = true
		ctrl.score_gate = false
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
}

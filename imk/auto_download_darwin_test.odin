#+test
#+build darwin
package imk

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import "konbu:settings"
import "konbu:worker"

@(test)
test_auto_download_decision_table :: proc(t: ^testing.T) {
	base :: proc() -> Auto_Download_Inputs {
		return Auto_Download_Inputs{
			enabled                   = true,
			auto_download_setting     = true,
			settings_broken           = false,
			model_choice              = .Genmai_90M,
			weights_installed         = false,
			user_deleted              = false,
			child_running             = false,
			other_process_downloading = false,
			network                   = .Ok,
			has_free_disk             = true,
			free_disk_bytes           = MIN_AUTO_DOWNLOAD_FREE_BYTES + 1024,
			min_free_bytes            = MIN_AUTO_DOWNLOAD_FREE_BYTES,
			now_ns                    = 100_000_000_000,
			next_retry_ns             = 0,
		}
	}

	Case :: struct {
		name: string,
		mut:  proc(inp: ^Auto_Download_Inputs),
		want: Auto_Download_Decision,
	}

	cases := [?]Case{
		{"all_ready_starts", proc(inp: ^Auto_Download_Inputs) {}, .Start},
		{"host_disabled", proc(inp: ^Auto_Download_Inputs) { inp.enabled = false }, .Skip_Disabled},
		{"setting_off", proc(inp: ^Auto_Download_Inputs) { inp.auto_download_setting = false }, .Skip_Disabled},
		{"settings_broken", proc(inp: ^Auto_Download_Inputs) { inp.settings_broken = true }, .Skip_Settings_Broken},
		{"model_none", proc(inp: ^Auto_Download_Inputs) { inp.model_choice = .None }, .Skip_Model_None},
		{"already_installed", proc(inp: ^Auto_Download_Inputs) { inp.weights_installed = true }, .Skip_Already_Installed},
		{"user_deleted", proc(inp: ^Auto_Download_Inputs) { inp.user_deleted = true }, .Skip_User_Deleted},
		{"child_running", proc(inp: ^Auto_Download_Inputs) { inp.child_running = true }, .Skip_Already_Running},
		{"second_process_lock", proc(inp: ^Auto_Download_Inputs) { inp.other_process_downloading = true }, .Skip_Other_Process},
		{"backoff_waiting", proc(inp: ^Auto_Download_Inputs) { inp.next_retry_ns = inp.now_ns + 1 }, .Wait_Backoff},
		{"backoff_expired_starts", proc(inp: ^Auto_Download_Inputs) { inp.next_retry_ns = inp.now_ns }, .Start},
		{"network_unknown", proc(inp: ^Auto_Download_Inputs) { inp.network = .Unknown }, .Wait_Network_Unknown},
		{"network_offline", proc(inp: ^Auto_Download_Inputs) { inp.network = .Offline }, .Wait_Network_Offline},
		{"network_expensive", proc(inp: ^Auto_Download_Inputs) { inp.network = .Expensive }, .Wait_Network_Expensive},
		{"network_constrained", proc(inp: ^Auto_Download_Inputs) { inp.network = .Constrained }, .Wait_Network_Constrained},
		{"little_disk_space", proc(inp: ^Auto_Download_Inputs) { inp.free_disk_bytes = MIN_AUTO_DOWNLOAD_FREE_BYTES - 1 }, .Wait_Disk_Space},
		{"exact_2gb_starts", proc(inp: ^Auto_Download_Inputs) { inp.free_disk_bytes = MIN_AUTO_DOWNLOAD_FREE_BYTES }, .Start},
		{"model_310m_starts", proc(inp: ^Auto_Download_Inputs) { inp.model_choice = .Genmai_310M }, .Start},
	}

	for c in cases {
		inp := base()
		c.mut(&inp)
		got := decide_auto_download(inp)
		testing.expectf(t, got == c.want, "%s: got %v, want %v", c.name, got, c.want)
	}
}

@(test)
test_auto_download_backoff_table :: proc(t: ^testing.T) {
	Case :: struct {
		fails: u32,
		want:  i64,
	}
	cases := [?]Case{
		{0, 0},
		{1, 1 * 60 * 1_000_000_000},
		{2, 5 * 60 * 1_000_000_000},
		{3, 30 * 60 * 1_000_000_000},
		{4, 24 * 60 * 60 * 1_000_000_000},
		{5, 24 * 60 * 60 * 1_000_000_000},
		{50, 24 * 60 * 60 * 1_000_000_000},
	}
	for c in cases {
		testing.expect_value(t, auto_download_backoff_ns(c.fails), c.want)
	}
}

@(test)
test_auto_download_progress_parser_and_menu_texts :: proc(t: ^testing.T) {
	// 1. Progress line parser table
	P_Case :: struct {
		line:   string,
		kind:   Progress_Line_Kind,
		pct:    int,
		reason: Download_Fail_Reason,
	}
	pcases := [?]P_Case{
		{"PROGRESS downloading 43 155000000 362000000 0 3\n", .Progress, 43, .None},
		{"PROGRESS converting 90 362000000 362000000 3 3\r\n", .Progress, 90, .None},
		{"PROGRESS downloading 150", .Progress, 100, .None},
		{"DONE 76000000 100", .Done, 100, .None},
		{"BUSY", .Busy, 0, .None},
		{"CANCELLED", .Cancelled, 0, .None},
		{"ERROR timeout download stalled", .Error, 0, .Timeout},
		{"ERROR verify SHA-256 mismatch", .Error, 0, .Verify},
		{"ERROR disk write failed", .Error, 0, .Disk},
		{"ERROR network curl exit 7", .Error, 0, .Network},
		{"ERROR convert bad weights", .Error, 0, .Convert},
		{"ERROR not_found missing", .Error, 0, .Not_Found},
		{"ERROR weird something", .Error, 0, .Unknown},
		{"random noise", .Ignored, 0, .None},
		{"", .Ignored, 0, .None},
	}
	for c in pcases {
		got := parse_progress_line(c.line)
		testing.expect_value(t, got.kind, c.kind)
		testing.expect_value(t, got.percent, c.pct)
		testing.expect_value(t, got.fail_reason, c.reason)
	}

	// 2. Menu texts table
	M_Case :: struct {
		name:   string,
		state:  Model_Menu_State,
		model:  string,
		phase:  Auto_Download_Phase,
		pct:    int,
		net:    Network_State,
		reason: Download_Fail_Reason,
		want:   string,
	}
	mcases := [?]M_Case{
		{"downloading_43", .Missing, "genmai-90M", .Downloading, 43, .Ok, .None, "モデル: genmai-90M ダウンロード中 43%"},
		{"downloading_0", .Missing, "genmai-310M", .Downloading, 0, .Ok, .None, "モデル: genmai-310M ダウンロード中 0%"},
		{"wait_expensive", .Missing, "genmai-90M", .Waiting_Network, 0, .Expensive, .None, "モデル: genmai-90M 回線待機中（従量制）"},
		{"wait_constrained", .Missing, "genmai-90M", .Waiting_Network, 0, .Constrained, .None, "モデル: genmai-90M 回線待機中（省データ）"},
		{"wait_offline", .Missing, "genmai-90M", .Waiting_Network, 0, .Offline, .None, "モデル: genmai-90M 回線待機中（オフライン）"},
		{"wait_disk", .Missing, "genmai-90M", .Waiting_Disk, 0, .Ok, .None, "モデル: genmai-90M 空き容量不足（2 GB 以上必要）"},
		{"fail_network", .Missing, "genmai-90M", .Failed, 0, .Ok, .Network, "モデル: genmai-90M ダウンロード失敗（通信エラー）"},
		{"fail_timeout", .Missing, "genmai-90M", .Failed, 0, .Ok, .Timeout, "モデル: genmai-90M ダウンロード失敗（タイムアウト）"},
		{"fail_verify", .Missing, "genmai-90M", .Failed, 0, .Ok, .Verify, "モデル: genmai-90M ダウンロード失敗（検証エラー）"},
		{"fail_disk", .Missing, "genmai-90M", .Failed, 0, .Ok, .Disk, "モデル: genmai-90M ダウンロード失敗（容量不足）"},
		{"fail_spawn", .Missing, "genmai-90M", .Failed, 0, .Ok, .Spawn, "モデル: genmai-90M ダウンロード失敗（起動失敗）"},
		{"ready_overrides_dl", .Ready, "genmai-90M", .Downloading, 99, .Ok, .None, "モデル: genmai-90M（準備完了）"},
		{"off_none", .Off, "", .Idle, 0, .Ok, .None, "モデル: オフ（辞書のみ）"},
		{"missing_idle", .Missing, "genmai-90M", .Idle, 0, .Ok, .None, "モデル: genmai-90M 未導入（辞書のみ）"},
	}
	for c in mcases {
		buf: [256]u8
		got := format_model_menu_label(c.state, c.model, c.phase, c.pct, c.net, c.reason, buf[:])
		testing.expectf(t, got == c.want, "%s: got %q, want %q", c.name, got, c.want)
	}
}

@(private = "file")
Fake_AutoDL_Env :: struct {
	now_ns:           i64,
	net_state:        Network_State,
	net_cb:           proc(host: ^Auto_Download_Host, state: Network_State),
	net_host:         ^Auto_Download_Host,
	net_started:      int,
	net_stopped:      int,

	free_bytes:       u64,
	has_disk:         bool,
	weights_present:  bool,
	user_deleted:     bool,
	ext_active:       bool,
	ext_model:        string,
	ext_pct:          int,

	spawn_count:      int,
	stop_count:       int,
	spawn_fail:       bool,
	last_model:       string,
	active_host:      ^Auto_Download_Host,
	active_on_line:   proc(host: ^Auto_Download_Host, line: string),
	active_on_exit:   proc(host: ^Auto_Download_Host, exit_code: i32),

	timer_arms:       int,
	timer_disarms:    int,
	last_timer_delay: i64,
	timer_cb:         proc(host: ^Auto_Download_Host),
	timer_host:       ^Auto_Download_Host,
}

@(private = "file")
g_fake_autodl_now: ^i64

@(private = "file")
fake_autodl_clock :: proc() -> i64 {
	if g_fake_autodl_now == nil {
		return 0
	}
	return g_fake_autodl_now^
}

@(private = "file")
make_fake_autodl_ops :: proc(env: ^Fake_AutoDL_Env) -> Auto_Download_Ops {
	return Auto_Download_Ops{
		user = rawptr(env),
		start_net_monitor = proc(user: rawptr, host: ^Auto_Download_Host, cb: proc(host: ^Auto_Download_Host, state: Network_State)) -> rawptr {
			e := (^Fake_AutoDL_Env)(user)
			e.net_started += 1
			e.net_cb = cb
			e.net_host = host
			cb(host, e.net_state)
			return rawptr(uintptr(1))
		},
		stop_net_monitor = proc(user: rawptr, handle: rawptr) {
			_ = handle
			e := (^Fake_AutoDL_Env)(user)
			e.net_stopped += 1
		},
		free_disk_bytes = proc(user: rawptr, path: string) -> (u64, bool) {
			_ = path
			e := (^Fake_AutoDL_Env)(user)
			return e.free_bytes, e.has_disk
		},
		spawn_fetch = proc(
			user: rawptr,
			host: ^Auto_Download_Host,
			exe_path, model_name, models_dir, manifest_path: string,
			on_line: proc(host: ^Auto_Download_Host, line: string),
			on_exit: proc(host: ^Auto_Download_Host, exit_code: i32),
		) -> (i32, rawptr, bool) {
			_ = exe_path; _ = models_dir; _ = manifest_path
			e := (^Fake_AutoDL_Env)(user)
			if e.spawn_fail {
				return 0, nil, false
			}
			e.spawn_count += 1
			e.last_model = model_name
			e.active_host = host
			e.active_on_line = on_line
			e.active_on_exit = on_exit
			return i32(1000 + e.spawn_count), rawptr(uintptr(2)), true
		},
		stop_fetch = proc(user: rawptr, handle: rawptr, pid: i32) {
			_ = handle; _ = pid
			e := (^Fake_AutoDL_Env)(user)
			e.stop_count += 1
			e.active_host = nil
			e.active_on_line = nil
			e.active_on_exit = nil
		},
		arm_retry_timer = proc(user: rawptr, host: ^Auto_Download_Host, delay_ns: i64, cb: proc(host: ^Auto_Download_Host)) {
			e := (^Fake_AutoDL_Env)(user)
			e.timer_arms += 1
			e.last_timer_delay = delay_ns
			e.timer_cb = cb
			e.timer_host = host
		},
		disarm_retry_timer = proc(user: rawptr, host: ^Auto_Download_Host) {
			_ = host
			e := (^Fake_AutoDL_Env)(user)
			e.timer_disarms += 1
			e.timer_cb = nil
		},
		read_external_download = proc(user: rawptr, models_dir: string, model_buf: []u8) -> (bool, string, int) {
			_ = models_dir
			e := (^Fake_AutoDL_Env)(user)
			if !e.ext_active {
				return false, "", 0
			}
			n := min(len(e.ext_model), len(model_buf))
			copy(model_buf[:n], transmute([]u8)e.ext_model[:n])
			return true, string(model_buf[:n]), e.ext_pct
		},
		is_user_deleted = proc(user: rawptr, models_dir, model_name: string) -> bool {
			_ = models_dir; _ = model_name
			e := (^Fake_AutoDL_Env)(user)
			return e.user_deleted
		},
		weights_exists = proc(user: rawptr, model_dir: string) -> bool {
			_ = model_dir
			e := (^Fake_AutoDL_Env)(user)
			return e.weights_present
		},
	}
}

@(private = "file")
test_autodl_resolver :: proc(
	user: rawptr,
	choice: settings.Model_Choice,
	models_dir: string,
	dir_buf: []u8,
) -> (cfg: worker.Model_Config, display_name: string) {
	e := (^Fake_AutoDL_Env)(user)
	if choice == .None {
		return {}, ""
	}
	name := settings.model_name(choice)
	pos := 0
	copy(dir_buf[pos:pos + len(models_dir)], transmute([]u8)models_dir)
	pos += len(models_dir)
	dir_buf[pos] = '/'
	pos += 1
	copy(dir_buf[pos:pos + len(name)], transmute([]u8)name)
	pos += len(name)
	dir := string(dir_buf[:pos])
	ad := model.Adapter{
		name = "fake",
		open = proc(dir: string, allocator := context.allocator) -> (model.Handle, model.Error) {
			_ = dir; _ = allocator
			return nil, .Not_Found
		},
		close = proc(h: model.Handle) { _ = h },
		score = proc(h: model.Handle, req: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = h; _ = req; _ = cancel; _ = out
			return .Done
		},
	}
	if e != nil && e.weights_present {
		ad.open = proc(dir: string, allocator := context.allocator) -> (model.Handle, model.Error) {
			_ = dir; _ = allocator
			return model.Handle(uintptr(1)), .None
		}
	}
	return worker.Model_Config{adapter = ad, dir = dir}, name
}

@(test)
test_auto_download_lifecycle_backoff_guards_and_reload :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-imk-autodl-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	md, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	defer { delete(sf); delete(md) }

	eng, eerr := engine.init(dictfile.View{})
	testing.expect(t, eerr == .None, "engine init")
	defer engine.destroy(&eng)

	st: Session_Table
	testing.expect(t, session_table_init(&st, &eng, true, false, context.allocator, panel_unattended = true))
	defer session_table_destroy(&st)

	env := Fake_AutoDL_Env{
		now_ns     = 10_000_000_000,
		net_state  = .Expensive,
		free_bytes = MIN_AUTO_DOWNLOAD_FREE_BYTES + 4096,
		has_disk   = true,
	}
	g_fake_autodl_now = &env.now_ns
	defer { g_fake_autodl_now = nil }
	st.now_mono_ns = fake_autodl_clock

	sync_handoff :: proc(res: ^worker.Result, sink: worker.Result_Proc, sink_ctx: rawptr) {
		if sink != nil {
			sink(res, sink_ctx)
		}
	}

	testing.expect(t, session_table_configure_model(&st, Model_Host_Config{
		enabled       = true,
		settings_path = sf,
		models_dir    = md,
		resolver      = test_autodl_resolver,
		resolver_user = rawptr(&env),
		handoff       = sync_handoff,
		use_context   = true,
	}))
	testing.expect(t, session_table_configure_auto_download(&st, Auto_Download_Config{
		enabled        = true,
		model_exe_path = "/fake/konbu-model",
		manifest_path  = "/fake/models.json",
		models_dir     = md,
		ops            = make_fake_autodl_ops(&env),
	}))

	// 1. Before first activateServer:, nothing starts (never at registration/init).
	testing.expect_value(t, env.net_started, 0)
	testing.expect_value(t, env.spawn_count, 0)

	sid, ok_s := session_table_create(&st, nil)
	testing.expect(t, ok_s)

	// 2. First activateServer: on Expensive network -> waits, does NOT spawn, shows menu text.
	session_activate(&st, sid)
	// Wait briefly for the background worker's initial open(.Not_Found) to settle to .Missing.
	for _ in 0 ..< 100 {
		sync_model_status_from_worker(&st)
		if st.model_state == .Missing {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	testing.expect_value(t, env.net_started, 1)
	testing.expect_value(t, env.spawn_count, 0)
	buf: [256]u8
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M 回線待機中（従量制）")

	// 3. Constrained network -> still waits.
	env.net_cb(env.net_host, .Constrained)
	testing.expect_value(t, env.spawn_count, 0)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M 回線待機中（省データ）")

	// 4. Network becomes Ok, but little disk space -> waits for disk.
	env.free_bytes = MIN_AUTO_DOWNLOAD_FREE_BYTES - 1
	env.net_cb(env.net_host, .Ok)
	testing.expect_value(t, env.spawn_count, 0)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M 空き容量不足（2 GB 以上必要）")

	// 5. Disk space freed and second process holds lock -> does NOT spawn, shows external progress.
	env.free_bytes = MIN_AUTO_DOWNLOAD_FREE_BYTES + 1024
	env.ext_active = true
	env.ext_model = "genmai-90M"
	env.ext_pct = 67
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 0)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M ダウンロード中 67%")

	// 6. Second process finishes without installing -> next activate spawns once!
	env.ext_active = false
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 1)
	testing.expect_value(t, env.last_model, "genmai-90M")
	if env.active_on_line == nil || env.active_on_exit == nil {
		return
	}

	// Progress line updates menu text to exact format.
	env.active_on_line(env.active_host, "PROGRESS downloading 43 155000000 362000000 0 3")
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M ダウンロード中 43%")

	// Switching to Expensive mid-download stops child cleanly and waits for network.
	env.net_cb(env.net_host, .Expensive)
	testing.expect_value(t, env.stop_count, 1)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M 回線待機中（従量制）")

	// Back to Ok -> restarts child.
	env.net_cb(env.net_host, .Ok)
	testing.expect_value(t, env.spawn_count, 2)
	if env.active_on_line == nil || env.active_on_exit == nil {
		return
	}

	// 7. Failure 1 -> backoff 1m, menu shows failure reason; activate before 1m does NOT retry.
	env.active_on_line(env.active_host, "ERROR timeout download stalled")
	env.active_on_exit(env.active_host, 1)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M ダウンロード失敗（タイムアウト）")
	testing.expect_value(t, env.last_timer_delay, BACKOFF_STEP_1_NS)
	env.now_ns += BACKOFF_STEP_1_NS - 1
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 2)

	// Advance past 1m and fire timer -> Failure 2 -> backoff 5m.
	env.now_ns += 1
	if env.timer_cb == nil { return }
	env.timer_cb(env.timer_host)
	testing.expect_value(t, env.spawn_count, 3)
	if env.active_on_line == nil || env.active_on_exit == nil { return }
	env.active_on_line(env.active_host, "ERROR verify SHA-256 mismatch")
	env.active_on_exit(env.active_host, 1)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M ダウンロード失敗（検証エラー）")
	testing.expect_value(t, env.last_timer_delay, BACKOFF_STEP_2_NS)

	// Failure 3 -> backoff 30m.
	env.now_ns += BACKOFF_STEP_2_NS
	if env.timer_cb == nil { return }
	env.timer_cb(env.timer_host)
	testing.expect_value(t, env.spawn_count, 4)
	if env.active_on_exit == nil { return }
	env.active_on_exit(env.active_host, 1)
	testing.expect_value(t, env.last_timer_delay, BACKOFF_STEP_3_NS)

	// Failure 4 -> backoff 24h.
	env.now_ns += BACKOFF_STEP_3_NS
	if env.timer_cb == nil { return }
	env.timer_cb(env.timer_host)
	testing.expect_value(t, env.spawn_count, 5)
	if env.active_on_exit == nil { return }
	env.active_on_exit(env.active_host, 1)
	testing.expect_value(t, env.last_timer_delay, BACKOFF_STEP_MAX_NS)

	// 8. Advance 24h -> starts again -> cancelled from Settings (writes auto_download_model=false + exit 4).
	env.now_ns += BACKOFF_STEP_MAX_NS
	if env.timer_cb == nil { return }
	env.timer_cb(env.timer_host)
	testing.expect_value(t, env.spawn_count, 6)
	cfg_off := settings.defaults()
	cfg_off.auto_download_model = false
	testing.expect_value(t, settings.save(sf, cfg_off, context.allocator), settings.Error.None)
	if env.active_on_exit == nil { return }
	env.active_on_exit(env.active_host, FETCH_EXIT_CANCELLED)
	for _ in 0 ..< 100 {
		sync_model_status_from_worker(&st)
		if st.model_state == .Missing {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: genmai-90M 未導入（辞書のみ）")
	// Subsequent activate must NOT start because auto_download_model is now false.
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 6)

	// 9. Re-enable auto_download_model, mark user_deleted -> still must NOT start.
	time.sleep(2 * time.Millisecond)
	cfg_on := settings.defaults()
	cfg_on.auto_download_model = true
	testing.expect_value(t, settings.save(sf, cfg_on, context.allocator), settings.Error.None)
	env.user_deleted = true
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 6)

	// 10. Switch model to none -> must NOT start, menu shows Off.
	time.sleep(2 * time.Millisecond)
	env.user_deleted = false
	cfg_none := settings.defaults()
	cfg_none.model = .None
	testing.expect_value(t, settings.save(sf, cfg_none, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	for _ in 0 ..< 100 {
		sync_model_status_from_worker(&st)
		if st.model_state == .Off {
			break
		}
		time.sleep(1 * time.Millisecond)
	}
	testing.expect_value(t, env.spawn_count, 6)
	testing.expect_value(t, format_model_status_label(&st, buf[:]), "モデル: オフ（辞書のみ）")

	// 11. Switch back to genmai-90M -> starts, completes -> weights reload without restart!
	time.sleep(2 * time.Millisecond)
	testing.expect_value(t, settings.save(sf, cfg_on, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 7)
	env.weights_present = true
	if env.active_on_exit == nil { return }
	env.active_on_exit(env.active_host, 0)
	// Next activate with weights already installed does NOT spawn again.
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 7)
	testing.expect_value(t, st.auto_dl.completions, u64(1))
}

@(test)
test_auto_download_stops_running_child_on_settings_change_and_applies_concurrent_cancel_settings :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-imk-autodl-stop-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	md, _ := filepath.join({tmp_dir, "models"}, context.allocator)
	defer { delete(sf); delete(md) }

	eng, eerr := engine.init(dictfile.View{})
	testing.expect(t, eerr == .None, "engine init")
	defer engine.destroy(&eng)

	st: Session_Table
	testing.expect(t, session_table_init(&st, &eng, true, false, context.allocator, panel_unattended = true))
	defer session_table_destroy(&st)

	env := Fake_AutoDL_Env{
		now_ns     = 10_000_000_000,
		net_state  = .Ok,
		free_bytes = MIN_AUTO_DOWNLOAD_FREE_BYTES + 4096,
		has_disk   = true,
	}
	g_fake_autodl_now = &env.now_ns
	defer { g_fake_autodl_now = nil }
	st.now_mono_ns = fake_autodl_clock

	sync_handoff :: proc(res: ^worker.Result, sink: worker.Result_Proc, sink_ctx: rawptr) {
		if sink != nil {
			sink(res, sink_ctx)
		}
	}

	testing.expect(t, session_table_configure_model(&st, Model_Host_Config{
		enabled       = true,
		settings_path = sf,
		models_dir    = md,
		resolver      = test_autodl_resolver,
		resolver_user = rawptr(&env),
		handoff       = sync_handoff,
		use_context   = true,
	}))
	testing.expect(t, session_table_configure_auto_download(&st, Auto_Download_Config{
		enabled        = true,
		model_exe_path = "/fake/konbu-model",
		manifest_path  = "/fake/models.json",
		models_dir     = md,
		ops            = make_fake_autodl_ops(&env),
	}))

	sid, ok_s := session_table_create(&st, nil)
	testing.expect(t, ok_s)

	// Start downloading genmai-90M.
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 1)
	testing.expect_value(t, env.last_model, "genmai-90M")
	testing.expect(t, st.auto_dl.child_running, "child running")
	testing.expect_value(t, st.auto_dl.child_model, settings.Model_Choice.Genmai_90M)

	// A1: Turning auto_download_model off stops running child immediately.
	time.sleep(2 * time.Millisecond)
	cfg_off := settings.defaults()
	cfg_off.auto_download_model = false
	testing.expect_value(t, settings.save(sf, cfg_off, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	testing.expect_value(t, env.stop_count, 1)
	testing.expect(t, !st.auto_dl.child_running, "child stopped when auto_download_model=false")
	testing.expect_value(t, st.auto_dl.phase, Auto_Download_Phase.Idle)

	// Re-enable -> starts genmai-90M again.
	time.sleep(2 * time.Millisecond)
	cfg_on := settings.defaults()
	cfg_on.auto_download_model = true
	testing.expect_value(t, settings.save(sf, cfg_on, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 2)
	testing.expect(t, st.auto_dl.child_running, "child running again")

	// A2: Switching model to none stops running child immediately.
	time.sleep(2 * time.Millisecond)
	cfg_none := settings.defaults()
	cfg_none.model = .None
	testing.expect_value(t, settings.save(sf, cfg_none, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	testing.expect_value(t, env.stop_count, 2)
	testing.expect(t, !st.auto_dl.child_running, "child stopped when model=none")
	testing.expect_value(t, st.auto_dl.phase, Auto_Download_Phase.Idle)

	// Re-enable genmai-90M -> starts genmai-90M.
	time.sleep(2 * time.Millisecond)
	testing.expect_value(t, settings.save(sf, cfg_on, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	testing.expect_value(t, env.spawn_count, 3)
	testing.expect_value(t, st.auto_dl.child_model, settings.Model_Choice.Genmai_90M)

	// A3: Switching model to genmai-310M mid-download stops genmai-90M and starts genmai-310M.
	time.sleep(2 * time.Millisecond)
	cfg_310 := settings.defaults()
	cfg_310.model = .Genmai_310M
	testing.expect_value(t, settings.save(sf, cfg_310, context.allocator), settings.Error.None)
	session_activate(&st, sid)
	testing.expect_value(t, env.stop_count, 3)
	testing.expect_value(t, env.spawn_count, 4)
	testing.expect_value(t, env.last_model, "genmai-310M")
	testing.expect_value(t, st.auto_dl.child_model, settings.Model_Choice.Genmai_310M)

	// B: On FETCH_EXIT_CANCELLED with concurrent changes to live/use_context in settings.json,
	// apply_loaded_settings applies ALL changed settings (not just auto_download_model).
	time.sleep(2 * time.Millisecond)
	cfg_cancel := cfg_310
	cfg_cancel.auto_download_model = false
	cfg_cancel.live = false
	cfg_cancel.use_context = false
	testing.expect_value(t, settings.save(sf, cfg_cancel, context.allocator), settings.Error.None)
	if env.active_on_exit == nil { return }
	env.active_on_exit(env.active_host, FETCH_EXIT_CANCELLED)
	testing.expect_value(t, st.settings_cur.auto_download_model, false)
	testing.expect_value(t, st.live_default, false)
	testing.expect_value(t, st.use_context, false)
}

@(test)
test_darwin_stop_fetch_reaps_sigterm_trapping_child :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-imk-reap-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	script_path, _ := filepath.join({tmp_dir, "slow_term.sh"}, context.allocator)
	defer delete(script_path)
	script := "#!/bin/sh\ntrap 'kill $w 2>/dev/null; sleep 0.05; exit 0' TERM\necho 'PROGRESS downloading 10 1 10 0 1'\nsleep 10 &\nw=$!\nwait $w\n"
	testing.expect(t, os.write_entire_file(script_path, transmute([]u8)script) == nil)
	cscript, _ := strings.clone_to_cstring(script_path, context.allocator)
	defer delete(cscript)
	testing.expect(t, posix.chmod(cscript, {.IRUSR, .IWUSR, .IXUSR}) == .OK)

	host := Auto_Download_Host{allocator = context.allocator}
	pid, handle, ok := darwin_spawn_fetch(
		nil,
		&host,
		script_path,
		"genmai-90M",
		tmp_dir,
		"",
		nil,
		nil,
	)
	testing.expect(t, ok && pid > 0 && handle != nil, "spawned trapping child")
	if !ok {
		return
	}
	// Give child a moment to install its SIGTERM trap, then stop it.
	time.sleep(50 * time.Millisecond)
	darwin_stop_fetch(nil, handle, pid)

	// Wait up to 1.5s for the detached NOTE_EXIT reaper to reap the child.
	// Use kill(pid, 0) while polling so the test never steals the waitpid from the reaper
	// (zombies still respond 0 to kill(pid, 0) on macOS until reaped).
	reaped_by_reaper := false
	for _ in 0 ..< 150 {
		if posix.kill(posix.pid_t(pid), posix.Signal(0)) != .OK && posix.errno() == .ESRCH {
			reaped_by_reaper = true
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	status: c.int = 0
	r := posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
	werr := posix.errno()
	testing.expectf(t, reaped_by_reaper && r < 0 && werr == .ECHILD, "reaped_by_reaper=%v waitpid=%d errno=%v pid=%d", reaped_by_reaper, r, werr, pid)
}

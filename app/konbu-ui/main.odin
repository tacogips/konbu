#+build darwin
package konbu_ui

// konbu-ui entry point and gekko window session host (design 11.2).
// Drawn exclusively by gekko (`window` + `scene_paint` + `ui`); zero direct AppKit/Metal imports.

import "core:fmt"
import "core:os"

import paint "gekko:scene_paint"
import tf "gekko:text_field"
import window "gekko:window"

import "konbu:settings"
import "konbu:setup"

@(private = "file")
CHECK_DEADLINE_POLL_S :: 0.25
@(private = "file")
EXT_DL_WATCH_POLL_S :: 1.0
@(private = "file")
PARKED_TIMER_DELAY_S :: 86400.0

@(private = "file")
on_waker :: proc(k: ^window.Waker, user: rawptr) {
	_ = k
	app := (^App)(user)
	if app == nil {
		return
	}
	_ = app_poll_download(app)
	_ = app_poll_check(app)
	_ = app_poll_setup(app)
}

@(private = "file")
on_poll_timer :: proc(timer: ^window.Service_Timer, user: rawptr) {
	_ = timer
	app := (^App)(user)
	if app == nil {
		return
	}
	if !app.waker_active || app.page == .Models || app.page == .Setup || app.ext_dl_was_active {
		_ = app_poll_download(app)
	}
	_ = app_poll_check(app)
	_ = app_poll_setup(app)
	app_sync_check_timer(app)
}

// Runs the service timer while a range check or external model download is active (or
// gently on the Models and Setup pages to notice background downloads); parks it while idle elsewhere.
@(private)
app_sync_check_timer :: proc(app: ^App) {
	if app == nil || app.config.unattended || app.win == nil || !app.waker_active {
		return
	}
	delay := PARKED_TIMER_DELAY_S
	if app.check.fix.phase == .Checking || (app.dl_snap.external && app.dl_snap.active) {
		delay = CHECK_DEADLINE_POLL_S
	} else if app.page == .Models || app.page == .Setup {
		delay = EXT_DL_WATCH_POLL_S
	}
	if delay < PARKED_TIMER_DELAY_S {
		if !app.poll_timer_active {
			if window.timer_start(&app.poll_timer, delay, on_poll_timer, app, common_modes = true) == .None {
				app.poll_timer_active = true
			}
		} else {
			_ = window.timer_set_next(&app.poll_timer, delay)
		}
	} else if app.poll_timer_active {
		_ = window.timer_set_next(&app.poll_timer, PARKED_TIMER_DELAY_S)
	}
}

@(private = "file")
on_host_init :: proc(h: ^paint.Host, w: ^window.Window) -> bool {
	app := (^App)(h.user)
	if app == nil {
		return false
	}
	app.win = w
	if app.native_view != nil && !app.check_slot_ready {
		if tf.slot_init(&app.check_slot, app.native_view) == .None {
			app.check_slot_ready = true
			sync_check_slot(app)
		}
	}
	if !app.config.unattended {
		if window.waker_start(&app.waker, on_waker, app, common_modes = true) == .None {
			app.waker_active = true
			download_set_waker(&app.downloads, &app.waker)
			check_set_waker(&app.check, &app.waker)
			setup_set_waker(app, &app.waker)
			app_sync_check_timer(app)
		} else if window.timer_start(&app.poll_timer, 0.05, on_poll_timer, app, common_modes = true) == .None {
			app.poll_timer_active = true
		}
	}
	app_setup_refresh(app)
	return true
}

@(private = "file")
on_host_draw :: proc(h: ^paint.Host, w: ^window.Window, f: window.Frame) -> bool {
	_ = w
	app := (^App)(h.user)
	if app == nil {
		return false
	}
	if app.width != f.metrics.width || app.height != f.metrics.height || app.scale != f.metrics.scale || app.dirty {
		app.width = f.metrics.width
		app.height = f.metrics.height
		app.scale = f.metrics.scale
		if !app_rebuild_scene(app) {
			return false
		}
	}
	sc := paint.Scene{
		scene      = &app.scene,
		generation = app.generation,
		width      = f.metrics.width,
		height     = f.metrics.height,
		scale      = f.metrics.scale,
		clear      = {0.96, 0.96, 0.97, 1.0},
		labels     = app.labels[:],
	}
	if paint.draw(h.painter, f, sc) != .None {
		return false
	}
	app.draws += 1
	return true
}

@(private = "file")
on_host_close :: proc(h: ^paint.Host, w: ^window.Window, reason: window.Reason) {
	_ = w
	_ = reason
	app := (^App)(h.user)
	if app == nil {
		return
	}
	download_set_waker(&app.downloads, nil)
	check_set_waker(&app.check, nil)
	setup_set_waker(app, nil)
	if app.poll_timer_active {
		_ = window.timer_release(&app.poll_timer)
		app.poll_timer_active = false
	}
	if app.check_slot_ready {
		_, _ = tf.slot_show(&app.check_slot, nil)
		_ = tf.slot_destroy(&app.check_slot)
		app.check_slot_ready = false
	}
	download_cancel_and_join(&app.downloads)
	app.dl_snap = download_poll(&app.downloads)
	if app.waker_active {
		_ = window.waker_release(&app.waker)
		app.waker_active = false
	}
	app.win = nil
}

@(private = "file")
on_close_request :: proc(w: ^window.Window, user: rawptr, req: window.Close_Request) -> window.Close_Answer {
	_ = w
	_ = req
	h := (^paint.Host)(user)
	if h != nil && h.user != nil {
		app := (^App)(h.user)
		if app.poll_timer_active {
			window.timer_invalidate(&app.poll_timer)
		}
		download_cancel_and_join(&app.downloads)
		app.dl_snap = download_poll(&app.downloads)
	}
	return .Allow
}

@(private = "file")
on_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	_ = w
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return
	}
	app := (^App)(h.user)
	app.width = m.width
	app.height = m.height
	app.scale = m.scale
	app.dirty = true
	_ = app_rebuild_scene(app)
}

@(private = "file")
on_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	_ = w
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return
	}
	app_handle_pointer((^App)(h.user), e)
}

@(private = "file")
on_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	_ = w
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return
	}
	app_handle_scroll((^App)(h.user), e)
}

@(private = "file")
on_key :: proc(w: ^window.Window, user: rawptr, e: window.Key) -> bool {
	_ = w
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return false
	}
	return app_handle_key((^App)(h.user), e)
}

@(private = "file")
on_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	_ = w
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return
	}
	app_handle_focus((^App)(h.user), active)
}

@(private = "file")
on_quiesce :: proc(user: rawptr, reason: window.Reason) {
	_ = reason
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return
	}
	app := (^App)(h.user)
	if app.poll_timer_active {
		window.timer_invalidate(&app.poll_timer)
	}
	download_cancel(&app.downloads)
}

@(private = "file")
run_smoke_step :: proc(app: ^App, w: ^window.Window) {
	snap := window.gpu_snapshot(w)
	switch app.smoke_stage {
	case 0:
		if app.draws >= 1 && snap.finished >= 1 {
			_ = app_click_control(app, ID_TAB_KEYS)
			app.smoke_stage = 1
		}
	case 1:
		if app.draws >= 2 && snap.finished >= 2 {
			_ = app_click_control(app, ID_TAB_MODELS)
			app.smoke_stage = 2
		}
	case 2:
		if app.draws >= 3 && snap.finished >= 3 {
			_ = app_click_control(app, ID_TAB_CHECK)
			app.smoke_stage = 3
		}
	case 3:
		if app.draws >= 4 && snap.finished >= 4 {
			_ = app_click_control(app, ID_TAB_SETUP)
			app.smoke_stage = 4
		}
	case 4:
		if app.draws >= 5 && snap.finished >= 5 {
			window.request_close(w)
			app.smoke_stage = 5
		}
	}
}

@(private = "file")
on_unattended_service :: proc(w: ^window.Window, user: rawptr) {
	h := (^paint.Host)(user)
	if h == nil || h.user == nil {
		return
	}
	app := (^App)(h.user)
	_ = app_poll_download(app)
	_ = app_poll_check(app)
	_ = app_poll_setup(app)
	if app.config.unattended_step != nil {
		app.config.unattended_step(app, w)
	} else if app.config.smoke {
		run_smoke_step(app, w)
	}
}

@(private = "file")
g_paint_init: type_of(window.Hooks{}.init)

@(private = "file")
wrapped_init :: proc(w: ^window.Window, user: rawptr, native: window.Native, renderer: ^type_of(window.Frame{}.renderer^)) -> bool {
	h := (^paint.Host)(user)
	if h != nil && h.user != nil {
		app := (^App)(h.user)
		app.native_view = rawptr(native.view)
	}
	if g_paint_init == nil {
		return false
	}
	return g_paint_init(w, user, native, renderer)
}

// run_ui initializes an App and runs one gekko window session (interactive or unattended).
run_ui :: proc(app: ^App, cfg: App_Config, allocator := context.allocator) -> (window.Result, bool) {
	if !app_init(app, cfg, allocator) {
		return {}, false
	}

	painter: paint.Painter
	if paint.init(&painter, {max_quads = MAX_SCENE_QUADS, max_labels = MAX_SCENE_LABELS}, allocator) != .None {
		return {}, false
	}
	defer paint.destroy(&painter)

	host := paint.Host{
		painter  = &painter,
		user     = rawptr(app),
		on_init  = on_host_init,
		on_close = on_host_close,
		draw     = on_host_draw,
	}

	hooks := paint.hooks()
	g_paint_init = hooks.init
	hooks.init = wrapped_init
	hooks.resize = on_resize
	hooks.pointer = on_pointer
	hooks.scroll = on_scroll
	hooks.key = on_key
	hooks.focus = on_focus
	hooks.quiesce = on_quiesce
	hooks.close_request = on_close_request
	if cfg.unattended {
		hooks.unattended_service = on_unattended_service
	}

	wcfg := window.Config{
		title      = TEXT_WINDOW_TITLE,
		width      = DEFAULT_WIDTH,
		height     = DEFAULT_HEIGHT,
		min_width  = MIN_WIDTH,
		min_height = MIN_HEIGHT,
		activate   = !cfg.unattended,
		unattended = cfg.unattended,
		key_mode   = .Text_Client,
		installer  = tf.install_class,
	}
	res := window.run(wcfg, hooks, &host)
	return res, true
}

main :: proc() {
	cfg := App_Config{
		initial_page  = .Settings,
		manifest_path = "models/models.json",
	}
	args := os.args[1:]
	if len(args) > 0 && args[0] == setup.TIS_HELPER_FLAG {
		// Short helper process of an open window: one input source call, then the end.
		os.exit(setup.tis_helper_main(args[1:]))
	}
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--page":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --page")
				os.exit(2)
			}
			i += 1
			switch args[i] {
			case "settings":
				cfg.initial_page = .Settings
			case "keys":
				cfg.initial_page = .Keys
			case "models":
				cfg.initial_page = .Models
			case "check":
				cfg.initial_page = .Check
			case "setup":
				cfg.initial_page = .Setup
			case:
				fmt.eprintf("unknown page: %s\n", args[i])
				os.exit(2)
			}
		case "--dict":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --dict")
				os.exit(2)
			}
			i += 1
			cfg.dict_path = args[i]
		case "--model-dir":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --model-dir")
				os.exit(2)
			}
			i += 1
			cfg.check_model_dir = args[i]
		case "--manifest":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --manifest")
				os.exit(2)
			}
			i += 1
			cfg.manifest_path = args[i]
		case "--base-url":
			if i + 1 >= len(args) {
				fmt.eprintln("missing value for --base-url")
				os.exit(2)
			}
			i += 1
			cfg.base_url = args[i]
		case "--unattended":
			cfg.unattended = true
		case "--smoke":
			cfg.unattended = true
			cfg.smoke = true
		case:
			fmt.eprintf("unknown flag: %s\n", args[i])
			os.exit(2)
		}
	}

	cfg.read_system_user_dict = !cfg.unattended

	lock := Window_Lock{fd = -1}
	setup_ctx: setup.Darwin_Setup_Ctx
	if !cfg.unattended {
		paths, perr := settings.resolve_paths(context.allocator)
		if perr == .None {
			res: Window_Lock_Result
			pid: i32
			lock, res, pid = window_lock_take(paths.data_dir)
			settings.destroy_paths(&paths, context.allocator)
			if res == .Taken {
				_ = setup.activate_process(pid)
				os.exit(0)
			}
		}

		// These live until the process ends; a worker of the Setup page may still use them then.
		cfg.setup_identity = setup.own_identity(context.allocator)
		exe, _ := setup.real_executable_path(context.allocator)
		setup_ctx = setup.Darwin_Setup_Ctx{own_bundle_id = cfg.setup_identity.bundle_id, tis_helper = exe}
		cfg.setup_ops = setup.window_setup_ops(&setup_ctx)
		cfg.has_setup_ops = true
	}

	app: App
	res, ok := run_ui(&app, cfg)

	// The window is gone. Ending below can still wait for a worker, and a start in that time must
	// open a new window. Nothing below writes settings.
	window_lock_release(&lock)

	exit_code := 0
	if !ok || !window.result_ok(res) {
		fmt.eprintf("konbu-ui failed: failure=%v diag=%s\n", res.failure, window.result_diag(&res))
		exit_code = 1
	} else if cfg.smoke {
		fmt.printfln("konbu-ui smoke ok draws=%d gpu_completed=%d models=%d", app.draws, res.gpu.completed, app.model_count)
	}
	app_destroy(&app)
	os.exit(exit_code)
}

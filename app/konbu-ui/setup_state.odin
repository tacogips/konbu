package konbu_ui

// State of the セットアップ page. Every macOS call (`setup.Setup_Ops`) runs on one worker
// thread, because starting the app or registering the bundle can take seconds and must not
// stop drawing. The decisions and steps are those of `konbu setup`, in the package `setup`.
//
// Ownership: `Setup_Shared` and its `Setup_Ops` belong to the runner. macOS can keep `open`
// waiting for the answer to its first-start question, so closing the window does not wait for
// the worker: a worker that is still busy keeps `Setup_Shared`, which is then never freed.
// What `Setup_Ops` and `Setup_Identity` point to must therefore live until the process ends.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import window "gekko:window"

import "konbu:setup"

Setup_Action :: enum u8 {
	None,
	Read,
	Start_App,
	Add_Romaji,
	Add_Kana,
	Open_Settings,
}

// Place of a message on the page.
Setup_Row :: enum u8 {
	App,
	Romaji,
	Kana,
	System_Settings,
}

Setup_Outcome :: struct {
	action:        Setup_Action,
	start:         setup.Start_Result,
	source:        setup.Source_Result,
	settings_open: bool,
	code:          i32,
	// State read after the action. `shadow_path` is not used here; it is in `shadow`.
	state:         setup.Setup_State,
	shadow:        [1024]u8,
	shadow_len:    int,
}

@(private)
Setup_Shared :: struct {
	mutex:    sync.Mutex,
	waker:    ^window.Waker, // guarded by mutex
	finished: bool,          // guarded by mutex
	outcome:  Setup_Outcome, // guarded by mutex; read after finished
	// Written only while no worker runs.
	action:   Setup_Action,
	ops:      setup.Setup_Ops,
	identity: setup.Setup_Identity,
}

Setup_Runner :: struct {
	allocator: runtime.Allocator,
	shared:    ^Setup_Shared,
	worker:    ^thread.Thread,
	running:   Setup_Action, // None while idle
	pending:   Setup_Action, // starts when the running one has finished
}

Setup_Page_State :: struct {
	runner:        Setup_Runner,
	available:     bool, // operations were given; false in tests and unattended runs without them
	have_state:    bool,
	state:         setup.Setup_State, // `shadow_path` owned by the app
	message:       [Setup_Row]string, // owned
	message_error: [Setup_Row]bool,
}

@(private = "file")
SETUP_CLOSE_WAIT :: 500 * time.Millisecond

@(private = "file")
setup_worker_proc :: proc(sh: ^Setup_Shared) {
	out := Setup_Outcome{action = sh.action}
	switch sh.action {
	case .None, .Read:
	case .Start_App:
		out.start, out.code = setup.start_app(sh.ops, sh.identity)
	case .Add_Romaji:
		out.source, out.code = setup.add_source(sh.ops, sh.identity, .Romaji)
	case .Add_Kana:
		out.source, out.code = setup.add_source(sh.ops, sh.identity, .Kana)
	case .Open_Settings:
		out.settings_open = sh.ops.open_input_sources_settings != nil && sh.ops.open_input_sources_settings(sh.ops.user)
	}
	out.state = setup.read_state(sh.ops, sh.identity, context.allocator)
	out.shadow_len = copy(out.shadow[:], out.state.shadow_path)
	delete(out.state.shadow_path, context.allocator)
	out.state.shadow_path = ""

	sync.mutex_lock(&sh.mutex)
	sh.outcome = out
	sh.finished = true
	if sh.waker != nil {
		window.waker_signal(sh.waker)
	}
	sync.mutex_unlock(&sh.mutex)
}

@(private = "file")
runner_start :: proc(r: ^Setup_Runner, action: Setup_Action) -> bool {
	r.shared.action = action
	// lifetime: the runner keeps `shared` until the worker is joined, or leaves it to the worker.
	r.worker = thread.create_and_start_with_poly_data(r.shared, setup_worker_proc)
	if r.worker == nil {
		return false
	}
	r.running = action
	return true
}

@(private)
setup_page_init :: proc(app: ^App, ops: setup.Setup_Ops, identity: setup.Setup_Identity) -> bool {
	sh, err := new(Setup_Shared, app.allocator)
	if err != nil || sh == nil {
		return false
	}
	sh.ops = ops
	sh.identity = identity
	app.setup.runner = Setup_Runner{allocator = app.allocator, shared = sh}
	app.setup.available = true
	return true
}

@(private)
setup_set_waker :: proc(app: ^App, waker: ^window.Waker) {
	sh := app.setup.runner.shared
	if sh == nil {
		return
	}
	sync.mutex_lock(&sh.mutex)
	sh.waker = waker
	sync.mutex_unlock(&sh.mutex)
}

@(private = "file")
setup_worker_finished :: proc(sh: ^Setup_Shared) -> bool {
	sync.mutex_lock(&sh.mutex)
	defer sync.mutex_unlock(&sh.mutex)
	return sh.finished
}

@(private)
setup_page_destroy :: proc(app: ^App) {
	st := &app.setup
	setup_set_waker(app, nil)
	r := &st.runner
	if r.worker != nil {
		deadline := time.tick_now()
		for !setup_worker_finished(r.shared) && time.tick_since(deadline) < SETUP_CLOSE_WAIT {
			time.sleep(5 * time.Millisecond)
		}
		if setup_worker_finished(r.shared) {
			thread.destroy(r.worker)
		} else {
			r.shared = nil // left to the worker; the process ends soon
		}
		r.worker = nil
	}
	if r.shared != nil {
		free(r.shared, r.allocator)
	}
	for row in Setup_Row {
		setup_set_message(app, row, "", false)
	}
	delete(st.state.shadow_path, app.allocator)
	st^ = {}
}

@(private)
setup_set_message :: proc(app: ^App, row: Setup_Row, text: string, is_error: bool) {
	delete(app.setup.message[row], app.allocator)
	app.setup.message[row] = ""
	app.setup.message_error[row] = is_error
	if len(text) > 0 {
		if s, err := strings.clone(text, app.allocator); err == nil {
			app.setup.message[row] = s
		}
	}
}

@(private = "file")
row_of_action :: proc "contextless" (action: Setup_Action) -> (Setup_Row, bool) {
	switch action {
	case .Start_App:     return .App, true
	case .Add_Romaji:    return .Romaji, true
	case .Add_Kana:      return .Kana, true
	case .Open_Settings: return .System_Settings, true
	case .None, .Read:
	}
	return .App, false
}

// An action other than reading runs or waits: its buttons are off until it is done.
@(private)
setup_busy_action :: proc "contextless" (app: ^App) -> Setup_Action {
	r := &app.setup.runner
	if r.running != .None && r.running != .Read {
		return r.running
	}
	if r.pending != .Read {
		return r.pending
	}
	return .None
}

// Starts `action`, or lets it follow the one that runs. A second press while an action is
// under way does nothing.
app_setup_begin :: proc(app: ^App, action: Setup_Action) {
	if app == nil || !app.setup.available || action == .None {
		return
	}
	if action != .Read && setup_busy_action(app) != .None {
		return
	}
	if row, has_row := row_of_action(action); has_row {
		setup_set_message(app, row, "", false)
	}
	app.dirty = true
	r := &app.setup.runner
	if r.running != .None {
		if action != .Read || r.pending == .None {
			r.pending = action
		}
		return
	}
	if !runner_start(r, action) {
		row, _ := row_of_action(action)
		setup_set_message(app, row, TEXT_SETUP_NO_THREAD, true)
	}
}

@(private = "file")
setup_report :: proc(app: ^App, out: ^Setup_Outcome) {
	st := &app.setup
	// A problem that has gone away in the meantime needs no message any more.
	if st.state.running {
		setup_set_message(app, .App, "", false)
	}
	for kind in setup.Source_Kind {
		if st.state.sources[kind] == .Enabled {
			setup_set_message(app, .Romaji if kind == .Romaji else .Kana, "", false)
		}
	}
	#partial switch out.action {
	case .Start_App:
		if !st.state.running {
			text := setup_start_error_ja(out.start, out.code, app.allocator)
			setup_set_message(app, .App, text, true)
			delete(text, app.allocator)
		}
	case .Add_Romaji, .Add_Kana:
		kind: setup.Source_Kind = .Romaji if out.action == .Add_Romaji else .Kana
		if st.state.sources[kind] != .Enabled {
			text := setup_source_error_ja(out.source, out.code, app.allocator)
			waiting := out.source == .Requested || out.source == .Already_Enabled
			setup_set_message(app, .Romaji if kind == .Romaji else .Kana, text, !waiting)
			delete(text, app.allocator)
		}
	case .Open_Settings:
		if !out.settings_open {
			setup_set_message(app, .System_Settings, TEXT_SETUP_SETTINGS_FAILED, true)
		}
	}
}

// Takes over the result of a finished worker. Main thread.
app_poll_setup :: proc(app: ^App) -> bool {
	if app == nil || app.setup.runner.worker == nil {
		return false
	}
	st := &app.setup
	r := &st.runner
	if !setup_worker_finished(r.shared) {
		return false
	}
	thread.destroy(r.worker) // joins; the worker has nothing left to do
	r.worker = nil
	r.running = .None
	r.shared.finished = false
	out := r.shared.outcome

	delete(st.state.shadow_path, app.allocator)
	st.state = out.state
	st.state.shadow_path, _ = strings.clone(string(out.shadow[:out.shadow_len]), app.allocator)
	st.have_state = true
	setup_report(app, &out)

	if next := r.pending; next != .None {
		r.pending = .None
		if !runner_start(r, next) {
			row, _ := row_of_action(next)
			setup_set_message(app, row, TEXT_SETUP_NO_THREAD, true)
		}
	}
	app.dirty = true
	_ = app_rebuild_scene(app)
	if app.win != nil {
		window.request_display(app.win)
	}
	return true
}

// Reads everything on the page again: when it opens and when the window comes to the front.
app_setup_refresh :: proc(app: ^App) {
	if app == nil || app.page != .Setup {
		return
	}
	app_setup_begin(app, .Read)
	app_reread_models(app)
	app.dirty = true
}

app_handle_focus :: proc(app: ^App, active: bool) {
	if app == nil || !active || app.page != .Setup || !app.scene_ready {
		return
	}
	app_setup_refresh(app)
	_ = app_rebuild_scene(app)
	if app.win != nil {
		window.request_display(app.win)
	}
}

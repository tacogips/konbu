package konbu_ui

// Range correction ("Check" page) host for konbu-ui (design 10.2, 10.3, 10.5, 11.2).
// Drives `correct.Checker` over `worker.Worker` using the verified `core/fix` state machine
// and `core/text.shift_range` over a `gekko:text_field` editable buffer.
// Contains zero direct Apple framework imports (stays portable).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:time"

import tf "gekko:text_field"
import window "gekko:window"

import "konbu:core/fix"
import "konbu:core/text"
import "konbu:correct"
import "konbu:dictfile"
import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:settings"
import "konbu:worker"

#assert(int(settings.DEFAULT_CONTEXT_RANGE) == model.DEFAULT_CONTEXT_RANGE)
#assert(int(settings.MIN_CONTEXT_RANGE) == model.MIN_CONTEXT_RANGE)
#assert(int(settings.MAX_CONTEXT_RANGE) == model.MAX_CONTEXT_RANGE)

@(private = "file")
model_context_range :: proc "contextless" (cr: settings.Context_Range) -> model.Context_Range {
	switch cr.kind {
	case .Line:
		return model.context_range_line()
	case .Chars:
		mcr, _ := model.context_range_chars(int(cr.chars))
		return mcr
	}
	return model.default_context_range()
}

MAX_CHECK_FINDINGS         :: int(fix.MAX_FINDINGS) // 32
MAX_CHECK_ALTS_PER_FINDING :: 4

Check_Handoff_Item :: struct {
	res:       ^worker.Result,
	on_result: worker.Result_Proc,
	sink_ctx:  rawptr,
}

// Heap-allocated handoff queue at a stable address so the worker thread can deliver
// results without importing Objective-C/GCD into portable `app/konbu-ui`.
// Preserves `worker`'s `gated_on_result` callback so `core/request.deliver` runs on
// the main thread before `handle_check_worker_result` inspects scores.
Check_Handoff :: struct {
	allocator:  runtime.Allocator,
	mutex:      sync.Mutex,
	queue:      [dynamic]Check_Handoff_Item,
	waker:      ^window.Waker, // optional main-thread waker; guarded by mutex
	active_app: ^App,
}

Check_Finding :: struct {
	finding:         correct.Finding,
	chosen_alt:      int,
	applied_surface: string,
}

Check_State :: struct {
	allocator:            runtime.Allocator,
	handoff:              ^Check_Handoff,
	worker:               ^worker.Worker,
	worker_model_choice:  settings.Model_Choice,
	worker_model_loaded:  bool,

	dict_file:            dictfile.File,
	dict_file_open:       bool,
	dict_view:            dictfile.View,
	has_dict_view:        bool,

	fix:                  fix.Fix,
	checker:              correct.Checker,
	checker_active:       bool,
	source_text:          string, // owned copy of text snapshot held while checker is active
	active_ticket:        u32,
	active_batch_last:    bool,
	check_deadline:       time.Tick,

	findings:             [dynamic]Check_Finding,
	last_stats:           correct.Check_Stats,
	status_msg:           string,
	status_is_error:      bool,
	suppress_field_reset: bool,

	// Observability counters for unattended tests.
	checks_started:       int,
	checks_completed:     int,
	applies_done:         int,
	copies_done:          int,
}

@(private = "file")
check_handoff_enqueue :: proc(res: ^worker.Result, on_result: worker.Result_Proc, sink_ctx: rawptr) {
	if res == nil {
		return
	}
	h := (^Check_Handoff)(sink_ctx)
	if h == nil {
		worker.free_result(res)
		return
	}
	sync.mutex_lock(&h.mutex)
	_, aerr := append(&h.queue, Check_Handoff_Item{
		res       = res,
		on_result = on_result,
		sink_ctx  = sink_ctx,
	})
	if aerr == nil && h.waker != nil {
		window.waker_signal(h.waker)
	}
	sync.mutex_unlock(&h.mutex)
	if aerr != nil {
		worker.free_result(res)
	}
}

@(private = "file")
check_on_worker_result :: proc(res: ^worker.Result, sink_ctx: rawptr) {
	h := (^Check_Handoff)(sink_ctx)
	if h == nil || h.active_app == nil {
		if res != nil {
			worker.free_result(res)
		}
		return
	}
	handle_check_worker_result(h.active_app, res)
}

@(private)
check_set_status :: proc(st: ^Check_State, msg: string, is_error := false) {
	if st == nil {
		return
	}
	if len(st.status_msg) > 0 {
		delete(st.status_msg, st.allocator)
		st.status_msg = ""
	}
	st.status_is_error = is_error
	if len(msg) > 0 {
		if c, err := strings.clone(msg, st.allocator); err == nil {
			st.status_msg = c
		}
	}
}

@(private = "file")
clear_check_findings :: proc(st: ^Check_State) {
	if st == nil {
		return
	}
	for &cf in st.findings {
		correct.free_finding(&cf.finding, st.allocator)
		if len(cf.applied_surface) > 0 {
			delete(cf.applied_surface, st.allocator)
			cf.applied_surface = ""
		}
	}
	clear(&st.findings)
}

@(private = "file")
teardown_active_checker :: proc(st: ^Check_State) {
	if st == nil {
		return
	}
	if st.worker != nil && st.active_ticket != 0 {
		_ = worker.invalidate(st.worker, st.active_ticket)
		st.active_ticket = 0
	}
	if st.checker_active {
		correct.checker_destroy(&st.checker)
		st.checker_active = false
	}
	if len(st.source_text) > 0 {
		delete(st.source_text, st.allocator)
		st.source_text = ""
	}
	st.active_batch_last = false
}

@(private)
check_set_waker :: proc(st: ^Check_State, waker: ^window.Waker) {
	if st == nil || st.handoff == nil {
		return
	}
	sync.mutex_lock(&st.handoff.mutex)
	st.handoff.waker = waker
	sync.mutex_unlock(&st.handoff.mutex)
}

@(private)
check_init :: proc(st: ^Check_State, allocator := context.allocator) -> bool {
	if st == nil || allocator.procedure == nil {
		return false
	}
	st^ = Check_State{allocator = allocator}

	h, herr := new(Check_Handoff, allocator)
	if herr != nil || h == nil {
		return false
	}
	q, qerr := make([dynamic]Check_Handoff_Item, 0, 8, allocator)
	if qerr != nil {
		free(h, allocator)
		return false
	}
	h.allocator = allocator
	h.queue = q
	st.handoff = h

	fl, ferr := make([dynamic]Check_Finding, 0, MAX_CHECK_FINDINGS, allocator)
	if ferr != nil {
		delete(h.queue)
		free(h, allocator)
		st.handoff = nil
		return false
	}
	st.findings = fl
	check_set_status(st, TEXT_CHECK_PLACEHOLDER)
	return true
}

@(private)
check_destroy :: proc(st: ^Check_State) {
	if st == nil || st.allocator.procedure == nil {
		return
	}
	al := st.allocator
	_ = fix.end(&st.fix)
	teardown_active_checker(st)

	// Destroy worker first so no further handoff calls can race with draining the queue.
	if st.worker != nil {
		worker.destroy(st.worker)
		st.worker = nil
	}
	if st.handoff != nil {
		for item in st.handoff.queue {
			worker.free_result(item.res)
		}
		delete(st.handoff.queue)
		free(st.handoff, al)
		st.handoff = nil
	}
	clear_check_findings(st)
	delete(st.findings)
	if st.dict_file_open {
		dictfile.close(&st.dict_file)
		st.dict_file_open = false
	}
	if len(st.status_msg) > 0 {
		delete(st.status_msg, al)
		st.status_msg = ""
	}
	st^ = {}
}

@(private)
check_reset_on_edit :: proc(app: ^App) {
	if app == nil || app.check.suppress_field_reset {
		return
	}
	st := &app.check
	if st.fix.phase != .Idle || len(st.findings) > 0 {
		_ = fix.end(&st.fix)
		teardown_active_checker(st)
		clear_check_findings(st)
		st.last_stats = {}
		check_set_status(st, TEXT_CHECK_EDITED)
	}
}

@(private = "file")
ensure_check_dict :: proc(app: ^App) -> (dictfile.View, dictfile.Error) {
	st := &app.check
	if app.config.has_dict_override {
		return app.config.dict_view_override, .None
	}
	if st.has_dict_view {
		return st.dict_view, .None
	}
	path := app.config.dict_path
	owned := false
	if len(path) == 0 {
		if len(os.args) > 0 && len(os.args[0]) > 0 {
			exe_dir := filepath.dir(os.args[0])
			if cand, jerr := filepath.join({exe_dir, "..", "Resources", "konbu.dict"}, st.allocator); jerr == .None {
				if os.exists(cand) {
					path = cand
					owned = true
				} else {
					delete(cand, st.allocator)
				}
			}
		}
		if len(path) == 0 {
			path = ".raven/konbu.dict"
		}
	}
	defer if owned {
		delete(path, st.allocator)
	}
	df, derr := dictfile.open(path)
	if derr != .None {
		return dictfile.View{}, derr
	}
	st.dict_file = df
	st.dict_file_open = true
	st.dict_view = df.v
	st.has_dict_view = true
	return st.dict_view, .None
}

@(private = "file")
resolve_check_model_config :: proc(app: ^App, dir_buf: []u8) -> (cfg: worker.Model_Config, available: bool) {
	if app.config.has_check_adapter {
		return worker.Model_Config{
			adapter = app.config.check_adapter,
			dir     = app.config.check_model_dir,
		}, app.config.check_adapter.open != nil && app.config.check_adapter.score != nil
	}

	if app.cfg.model == .None {
		return worker.Model_Config{}, false
	}

	model_name := settings.model_name(app.cfg.model)
	dir := ""
	if len(app.config.check_model_dir) > 0 {
		dir = app.config.check_model_dir
	} else {
		trimmed := strings.trim_right(app.paths.models_dir, "/")
		if len(trimmed) > 0 {
			dir = fmt.bprintf(dir_buf, "%s/%s", trimmed, model_name)
		} else {
			dir = fmt.bprintf(dir_buf, "%s", model_name)
		}
	}

	switch app.cfg.model {
	case .Genmai_90M, .Genmai_310M:
		inst, _ := model_fetch.inspect_model(app.paths.models_dir, model_name, gpt2.ADAPTER_NAME, app.allocator)
		if inst != .Installed && len(app.config.check_model_dir) == 0 {
			return worker.Model_Config{}, false
		}
		return worker.Model_Config{
			adapter = gpt2_metal.adapter(),
			dir     = dir,
		}, true
	case .None:
		return worker.Model_Config{}, false
	}
	return worker.Model_Config{}, false
}

@(private)
check_sync_model :: proc(app: ^App) {
	if app == nil || app.check.worker == nil || app.config.has_check_adapter {
		return
	}
	st := &app.check
	if st.worker_model_loaded && st.worker_model_choice == app.cfg.model {
		return
	}
	if st.fix.phase == .Checking {
		check_cancel_run(app)
	}
	dir_buf: [1024]u8
	mcfg, avail := resolve_check_model_config(app, dir_buf[:])
	if !avail {
		mcfg = worker.Model_Config{}
	}
	_ = worker.reload(st.worker, mcfg)
	st.worker_model_choice = app.cfg.model
	st.worker_model_loaded = true
}

@(private = "file")
ensure_check_worker :: proc(app: ^App) -> bool {
	st := &app.check
	dir_buf: [1024]u8
	mcfg, avail := resolve_check_model_config(app, dir_buf[:])
	if !avail {
		return false
	}
	if st.worker == nil {
		w, werr := worker.start(worker.Options{
			initial   = mcfg,
			on_result = check_on_worker_result,
			sink_ctx  = rawptr(st.handoff),
			handoff   = check_handoff_enqueue,
			allocator = st.allocator,
		})
		if werr != .None || w == nil {
			return false
		}
		st.worker = w
		st.worker_model_choice = app.cfg.model
		st.worker_model_loaded = true
		return true
	}
	if !app.config.has_check_adapter && st.worker_model_choice != app.cfg.model {
		_ = worker.reload(st.worker, mcfg)
		st.worker_model_choice = app.cfg.model
		st.worker_model_loaded = true
	} else {
		snap := worker.snapshot(st.worker)
		if snap.model_state == .Off {
			_ = worker.reload(st.worker, mcfg)
		}
	}
	return true
}

@(private = "file")
finalize_check_findings :: proc(app: ^App) {
	st := &app.check
	raw, ferr := correct.findings(&st.checker, st.allocator)
	st.last_stats = st.checker.stats
	teardown_active_checker(st)
	clear_check_findings(st)

	if ferr != .None {
		_ = fix.end(&st.fix)
		check_set_status(st, TEXT_CHECK_OOM_FINALIZE, is_error = true)
		return
	}

	eligible_mask := u32(0)
	count := min(len(raw), MAX_CHECK_FINDINGS)
	for i in 0 ..< count {
		f := raw[i]
		if f.eligible {
			eligible_mask |= u32(1) << u32(i)
		}
		if _, aerr := append(&st.findings, Check_Finding{finding = f, chosen_alt = 0}); aerr != nil {
			correct.free_finding(&f, st.allocator)
		}
	}
	for i in count ..< len(raw) {
		correct.free_finding(&raw[i], st.allocator)
	}
	if raw != nil {
		delete(raw, st.allocator)
	}

	actual_count := u8(len(st.findings))
	if st.fix.phase == .Checking {
		_ = fix.cut(&st.fix)
	}
	_ = fix.found(&st.fix, actual_count, eligible_mask)
	st.checks_completed += 1
	app_sync_check_timer(app)

	msg, merr := correct.ui_status_message(st.last_stats, len(st.findings), st.allocator)
	if merr == nil {
		check_set_status(st, msg, is_error = st.last_stats.no_model)
		delete(msg, st.allocator)
	} else if len(st.findings) == 0 {
		check_set_status(st, TEXT_CHECK_NO_FINDINGS)
	} else {
		check_set_status(st, TEXT_CHECK_READY)
	}
}

@(private = "file")
publish_next_check_batch :: proc(app: ^App) {
	st := &app.check
	if !st.checker_active || st.fix.phase != .Checking || st.worker == nil {
		return
	}
	if time.tick_diff(time.tick_now(), st.check_deadline) <= 0 {
		correct.cut(&st.checker)
		_ = fix.cut(&st.fix)
		finalize_check_findings(app)
		return
	}

	b, ok := correct.next_batch(&st.checker)
	if !ok || b == nil {
		finalize_check_findings(app)
		return
	}

	now := time.tick_now()
	b_dead := time.tick_add(now, correct.BATCH_DEADLINE_MS * time.Millisecond)
	deadline := b_dead if time.tick_diff(b_dead, st.check_deadline) >= 0 else st.check_deadline
	req := correct.batch_request(b, deadline)

	meta := worker.Job_Meta{
		session_id = u64(st.fix.session),
		gen        = u32(st.fix.batch),
		batch      = st.fix.batch,
	}
	ticket, pok := worker.publish(st.worker, .Check, meta, req)
	if !pok {
		// Could not publish batch: record failure and finalize partial results.
		_, _ = correct.apply_batch_result(&st.checker, .Failed, nil)
		_ = fix.cut(&st.fix)
		finalize_check_findings(app)
		return
	}
	st.active_ticket = ticket
	st.active_batch_last = b.last_of_part

	msg := fmt.aprintf(TEXT_CHECK_PROGRESS_FMT, int(b.part_idx) + 1, int(st.checker.stats.parts_total), allocator = st.allocator)
	check_set_status(st, msg)
	delete(msg, st.allocator)
}

@(private)
check_start_run :: proc(app: ^App) {
	if app == nil {
		return
	}
	st := &app.check

	// Cancel any prior check and clear stale findings.
	_ = fix.end(&st.fix)
	teardown_active_checker(st)
	clear_check_findings(st)
	st.last_stats = {}

	src := tf.text(&app.check_field)
	if len(strings.trim_space(src)) == 0 {
		check_set_status(st, TEXT_CHECK_EMPTY_PROMPT)
		return
	}

	if !ensure_check_worker(app) {
		st.last_stats = correct.Check_Stats{no_model = true}
		check_set_status(st, TEXT_CHECK_NO_MODEL, is_error = true)
		return
	}

	dv, derr := ensure_check_dict(app)
	if derr != .None {
		msg_buf: [256]u8
		msg := fmt.bprintf(msg_buf[:], TEXT_CHECK_DICT_ERR_FMT, dict_error_label_ja(derr))
		check_set_status(st, msg, is_error = true)
		return
	}

	owned_src, serr := strings.clone(src, st.allocator)
	if serr != nil {
		check_set_status(st, TEXT_CHECK_OOM_START, is_error = true)
		return
	}
	st.source_text = owned_src

	thr := app.config.check_thresholds if app.config.has_check_thresholds else correct.default_thresholds()
	snap := worker.snapshot(st.worker)
	max_toks := snap.max_tokens if snap.max_tokens > 0 else correct.DEFAULT_MAX_TOKENS

	ierr := correct.checker_init(
		&st.checker,
		dv,
		st.source_text,
		"",
		"",
		has_model = true,
		max_tokens = max_toks,
		thresholds = thr,
		allocator = st.allocator,
		context_range = model_context_range(app.cfg.context_range),
	)
	if ierr != .None {
		st.last_stats = st.checker.stats
		correct.checker_destroy(&st.checker)
		delete(st.source_text, st.allocator)
		st.source_text = ""
		#partial switch ierr {
		case .Text_Too_Long:
			check_set_status(st, TEXT_CHECK_TOO_LONG, is_error = true)
		case .No_Model:
			check_set_status(st, TEXT_CHECK_NO_MODEL, is_error = true)
		case .Bad_Dict:
			check_set_status(st, TEXT_CHECK_BAD_DICT, is_error = true)
		case:
			check_set_status(st, TEXT_CHECK_START_FAILED, is_error = true)
		}
		return
	}
	st.checker_active = true

	if st.checker.stats.parts_total == 0 {
		finalize_check_findings(app)
		return
	}

	if !fix.begin(&st.fix, st.checker.stats.parts_total) {
		teardown_active_checker(st)
		check_set_status(st, TEXT_CHECK_START_FAILED, is_error = true)
		return
	}

	st.checks_started += 1
	st.check_deadline = time.tick_add(time.tick_now(), correct.TOTAL_DEADLINE_MS * time.Millisecond)
	publish_next_check_batch(app)
	app_sync_check_timer(app)
}

@(private)
check_cancel_run :: proc(app: ^App) {
	if app == nil {
		return
	}
	st := &app.check
	if st.fix.phase != .Checking {
		return
	}
	if st.checker_active {
		correct.cut(&st.checker)
	}
	_ = fix.cut(&st.fix)
	finalize_check_findings(app)
}

@(private = "file")
handle_check_worker_result :: proc(app: ^App, res: ^worker.Result) {
	if res == nil {
		return
	}
	defer worker.free_result(res)

	st := &app.check
	if res.delivery == .Drop || res.kind != .Check || st.fix.phase != .Checking || !st.checker_active {
		return
	}
	if res.meta.session_id != u64(st.fix.session) || res.meta.batch != st.fix.batch {
		return
	}
	if st.active_ticket != 0 && res.ticket != st.active_ticket {
		return
	}
	st.active_ticket = 0

	next: fix.Next
	if res.status == .Too_Long {
		_, _ = correct.apply_batch_over_budget(&st.checker)
		next = fix.batch_done(&st.fix, u32(res.meta.session_id), res.meta.batch, true, true)
	} else {
		m_status := model.Status.Failed
		batch_ok := false
		scores: []model.Score = nil
		if res.delivery == .Scores && res.status == .Scores {
			m_status = .Done
			scores = worker.result_scores(res)
			batch_ok = true
		} else if res.status == .Deadline {
			m_status = .Deadline
		} else if res.status == .Cancelled {
			m_status = .Cancelled
		}
		_, _ = correct.apply_batch_result(&st.checker, m_status, scores)
		next = fix.batch_done(&st.fix, u32(res.meta.session_id), res.meta.batch, batch_ok, st.active_batch_last)
	}

	snap := worker.snapshot(st.worker)
	if snap.model_state == .Off && snap.fails >= 3 {
		correct.cut(&st.checker)
		_ = fix.cut(&st.fix)
		finalize_check_findings(app)
		return
	}

	switch next {
	case .Ignore:
	case .Publish:
		publish_next_check_batch(app)
	case .Finished:
		finalize_check_findings(app)
	}
}

@(private)
app_poll_check :: proc(app: ^App) -> bool {
	if app == nil || app.check.handoff == nil {
		return false
	}
	h := app.check.handoff
	h.active_app = app
	defer h.active_app = nil

	local: [16]Check_Handoff_Item
	n := 0
	for {
		sync.mutex_lock(&h.mutex)
		avail := len(h.queue)
		take := min(avail, len(local))
		for i in 0 ..< take {
			local[i] = h.queue[i]
		}
		if take > 0 {
			if take < avail {
				copy(h.queue[:avail - take], h.queue[take:avail])
			}
			resize(&h.queue, avail - take)
		}
		sync.mutex_unlock(&h.mutex)

		if take == 0 {
			break
		}
		for i in 0 ..< take {
			item := local[i]
			if item.on_result != nil {
				item.on_result(item.res, item.sink_ctx)
			} else if item.res != nil {
				worker.free_result(item.res)
			}
			n += 1
		}
	}

	// Enforce the 15 s total check budget even if a slow batch is still running.
	if app.check.fix.phase == .Checking && time.tick_diff(time.tick_now(), app.check.check_deadline) <= 0 {
		check_cancel_run(app)
		n += 1
	}

	if n > 0 {
		app.dirty = true
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
		return true
	}
	return false
}

@(private = "file")
shift_other_findings :: proc(st: ^Check_State, skip_idx: int, edit_bytes: text.Range, new_byte_len: u32, edit_u16: text.Range, new_u16_len: u32) {
	for &other, j in st.findings {
		if j == skip_idx {
			continue
		}
		ob := text.Range{start = other.finding.byte_start, len = other.finding.byte_end - other.finding.byte_start}
		sb := text.shift_range(ob, edit_bytes, new_byte_len)
		if sb.shifted && !sb.overlap {
			other.finding.byte_start = sb.range.start
			other.finding.byte_end = sb.range.start + sb.range.len
		}
		ou := text.Range{start = other.finding.utf16_start, len = other.finding.utf16_len}
		su := text.shift_range(ou, edit_u16, new_u16_len)
		if su.shifted && !su.overlap {
			other.finding.utf16_start = su.range.start
			other.finding.utf16_len = su.range.len
		}
	}
}

@(private)
finding_selected_surface :: proc(cf: ^Check_Finding) -> string {
	if cf == nil {
		return ""
	}
	if cf.chosen_alt >= 0 && cf.chosen_alt < len(cf.finding.alternatives) {
		return cf.finding.alternatives[cf.chosen_alt].surface
	}
	return cf.finding.proposal
}

@(private = "file")
run_fix_apply_loop :: proc(app: ^App, initial_step: fix.Step) -> bool {
	st := &app.check
	step := initial_step
	if step != .Verify {
		return false
	}

	applied_any := false
	last_mode := st.fix.apply_mode

	for step == .Verify {
		idx := int(st.fix.target)
		if idx < 0 || idx >= len(st.findings) {
			_ = fix.verified(&st.fix, false)
			check_set_status(st, TEXT_CHECK_APPLY_BAD_IDX, is_error = true)
			return false
		}
		cf := &st.findings[idx]
		is_revert := (st.fix.apply_mode == .Revert)
		is_all := (st.fix.apply_mode == .All_Eligible)

		cur := tf.text(&app.check_field)
		byte_r := text.Range{
			start = cf.finding.byte_start,
			len   = cf.finding.byte_end - cf.finding.byte_start,
		}
		expected := cf.applied_surface if is_revert else cf.finding.original
		verify_ok := text.range_ok(transmute([]u8)cur, byte_r) &&
			cur[byte_r.start:byte_r.start + byte_r.len] == expected

		step = fix.verified(&st.fix, verify_ok)
		if step != .Replace {
			check_set_status(st, TEXT_CHECK_VERIFY_FAILED, is_error = true)
			return applied_any
		}

		replacement := cf.finding.original
		if !is_revert {
			replacement = cf.finding.proposal if is_all else finding_selected_surface(cf)
		}

		// Build replaced text buffer.
		new_len := len(cur) - int(byte_r.len) + len(replacement)
		buf, berr := make([]u8, new_len, st.allocator)
		if berr != nil {
			_ = fix.replaced(&st.fix, false)
			check_set_status(st, TEXT_CHECK_OOM_APPLY, is_error = true)
			return applied_any
		}
		copy(buf[:byte_r.start], cur[:byte_r.start])
		copy(buf[byte_r.start:int(byte_r.start) + len(replacement)], replacement)
		copy(buf[int(byte_r.start) + len(replacement):], cur[byte_r.start + byte_r.len:])
		next_str := string(buf)

		caret := int(byte_r.start) + len(replacement)
		st.suppress_field_reset = true
		set_err := tf.set_text(&app.check_field, next_str, caret, caret)
		st.suppress_field_reset = false
		delete(buf, st.allocator)

		after := tf.text(&app.check_field)
		new_r := text.Range{start = byte_r.start, len = u32(len(replacement))}
		replace_ok := set_err == .None &&
			text.range_ok(transmute([]u8)after, new_r) &&
			after[new_r.start:new_r.start + new_r.len] == replacement

		if replace_ok {
			old_u16 := text.Range{start = cf.finding.utf16_start, len = cf.finding.utf16_len}
			new_u16_len := text.unit_count(transmute([]u8)replacement)
			cf.finding.byte_end = byte_r.start + u32(len(replacement))
			cf.finding.utf16_len = new_u16_len
			shift_other_findings(st, idx, byte_r, u32(len(replacement)), old_u16, new_u16_len)

			if len(cf.applied_surface) > 0 {
				delete(cf.applied_surface, st.allocator)
				cf.applied_surface = ""
			}
			if !is_revert {
				if cloned, cerr := strings.clone(replacement, st.allocator); cerr == nil {
					cf.applied_surface = cloned
				}
			}
			applied_any = true
			st.applies_done += 1
		}

		step = fix.replaced(&st.fix, replace_ok)
		if step == .Failed {
			check_set_status(st, TEXT_CHECK_POST_VERIFY_FAIL, is_error = true)
			return applied_any
		}
	}

	switch last_mode {
	case .One:
		check_set_status(st, TEXT_CHECK_APPLIED_ONE)
	case .All_Eligible:
		check_set_status(st, TEXT_CHECK_APPLIED_ALL)
	case .Revert:
		check_set_status(st, TEXT_CHECK_REVERTED)
	case .None:
	}
	return applied_any
}

@(private)
check_select_alt :: proc(app: ^App, finding_idx: int, alt_idx: int) -> bool {
	if app == nil {
		return false
	}
	st := &app.check
	if st.fix.phase != .Showing || finding_idx < 0 || finding_idx >= len(st.findings) {
		return false
	}
	bit := u32(1) << u32(finding_idx)
	if (st.fix.applied & bit) != 0 || (st.fix.skipped & bit) != 0 {
		return false
	}
	cf := &st.findings[finding_idx]
	if alt_idx < 0 || alt_idx >= len(cf.finding.alternatives) {
		return false
	}
	st.fix.cursor = u8(finding_idx)
	cf.chosen_alt = alt_idx
	return true
}

@(private)
check_apply_one :: proc(app: ^App, finding_idx: int) -> bool {
	if app == nil {
		return false
	}
	st := &app.check
	if st.fix.phase != .Showing || finding_idx < 0 || finding_idx >= len(st.findings) {
		return false
	}
	st.fix.cursor = u8(finding_idx)
	step := fix.apply_one(&st.fix)
	return run_fix_apply_loop(app, step)
}

@(private)
check_apply_all_eligible :: proc(app: ^App) -> bool {
	if app == nil {
		return false
	}
	st := &app.check
	if st.fix.phase != .Showing {
		return false
	}
	step := fix.apply_all_eligible(&st.fix)
	return run_fix_apply_loop(app, step)
}

@(private)
check_revert_all :: proc(app: ^App) -> bool {
	if app == nil {
		return false
	}
	st := &app.check
	if st.fix.phase != .Showing {
		return false
	}
	step := fix.revert(&st.fix)
	return run_fix_apply_loop(app, step)
}

@(private)
check_copy_result :: proc(app: ^App) -> bool {
	if app == nil {
		return false
	}
	st := &app.check
	val := tf.text(&app.check_field)
	if len(val) == 0 {
		check_set_status(st, TEXT_CHECK_COPY_EMPTY)
		return false
	}
	if app.check_clipboard.write == nil {
		check_set_status(st, TEXT_CHECK_CLIP_UNAVAIL, is_error = true)
		return false
	}
	if !app.check_clipboard.write(app.check_clipboard.user, val) {
		check_set_status(st, TEXT_CHECK_COPY_FAILED, is_error = true)
		return false
	}
	st.copies_done += 1
	check_set_status(st, TEXT_CHECK_COPIED)
	return true
}

@(private)
check_paste_from_clipboard :: proc(app: ^App) {
	if app == nil || !app.check_field_ready {
		return
	}
	if app.check_clipboard.read == nil {
		check_set_status(&app.check, TEXT_CHECK_CLIP_UNAVAIL, is_error = true)
		return
	}
	data, present, ok := app.check_clipboard.read(app.check_clipboard.user, app.allocator)
	defer if data != nil {
		delete(data, app.allocator)
	}
	if !ok {
		check_set_status(&app.check, TEXT_CHECK_PASTE_FAILED, is_error = true)
		return
	}
	if !present || len(data) == 0 {
		check_set_status(&app.check, TEXT_CHECK_PASTE_EMPTY)
		return
	}
	ierr := tf.insert(&app.check_field, string(data))
	if ierr != .None {
		check_set_status(&app.check, TEXT_CHECK_PASTE_BAD, is_error = true)
		return
	}
	app.dirty = true
}

@(private)
check_clear_text :: proc(app: ^App) {
	if app == nil {
		return
	}
	st := &app.check
	_ = fix.end(&st.fix)
	teardown_active_checker(st)
	clear_check_findings(st)
	st.last_stats = {}
	st.suppress_field_reset = true
	_ = tf.set_text(&app.check_field, "", 0, 0)
	st.suppress_field_reset = false
	check_set_status(st, TEXT_CHECK_PLACEHOLDER)
}

@(private)
check_is_finding_applied :: proc "contextless" (st: ^Check_State, idx: int) -> bool {
	if st == nil || idx < 0 || idx >= MAX_CHECK_FINDINGS {
		return false
	}
	return (st.fix.applied & (u32(1) << u32(idx))) != 0
}

@(private)
check_is_finding_skipped :: proc "contextless" (st: ^Check_State, idx: int) -> bool {
	if st == nil || idx < 0 || idx >= MAX_CHECK_FINDINGS {
		return false
	}
	return (st.fix.skipped & (u32(1) << u32(idx))) != 0
}

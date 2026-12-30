package imk

import "base:runtime"
import "core:strings"
import "core:time"
import "konbu:engine"
import "konbu:model"
import "konbu:settings"
import "konbu:worker"

// Resolves a settings.Model_Choice into a worker.Model_Config and display name.
// Provided by the host (app/konbu) so `imk` stays independent of concrete model adapters (design 3).
// Implementations write any needed directory path into `dir_buf` and return a slice of it in `cfg.dir`.
Model_Resolver :: proc(
	user: rawptr,
	choice: settings.Model_Choice,
	models_dir: string,
	dir_buf: []u8,
) -> (cfg: worker.Model_Config, display_name: string)

// Configuration for background model ranking and settings hot-reload on Session_Table (design 9, 11.2, 12).
Model_Host_Config :: struct {
	enabled:            bool,
	settings_path:      string,              // optional path to settings.json (re-checked at activateServer:)
	models_dir:         string,              // optional directory holding downloaded models
	initial_model:      worker.Model_Config, // direct model config used when resolver == nil
	initial_model_name: string,              // optional display name for initial_model
	resolver:           Model_Resolver,      // maps settings.Model_Choice -> worker.Model_Config
	resolver_user:      rawptr,
	handoff:            worker.Handoff_Proc, // nil -> worker.dispatch_to_main_queue
	rank_params:        engine.Rank_Params,  // zero -> engine.default_rank_params()
	use_context:        bool,                // initial context flag (default true unless overridden by settings)
	context_range:      model.Context_Range, // initial context range (zero -> default 40 chars)
}

#assert(int(settings.DEFAULT_CONTEXT_RANGE) == model.DEFAULT_CONTEXT_RANGE)
#assert(int(settings.MIN_CONTEXT_RANGE) == model.MIN_CONTEXT_RANGE)
#assert(int(settings.MAX_CONTEXT_RANGE) == model.MAX_CONTEXT_RANGE)

model_context_range :: proc "contextless" (sr: settings.Context_Range) -> model.Context_Range {
	if sr.kind == .Line {
		return model.context_range_line()
	}
	cr, ok := model.context_range_chars(int(sr.chars))
	return cr if ok else model.default_context_range()
}

@(private = "package")
free_model_host_config :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	if len(st.model_host.settings_path) > 0 {
		delete(st.model_host.settings_path, st.allocator)
	}
	if len(st.model_host.models_dir) > 0 {
		delete(st.model_host.models_dir, st.allocator)
	}
	if len(st.model_host.initial_model.dir) > 0 {
		delete(st.model_host.initial_model.dir, st.allocator)
	}
	if len(st.model_host.initial_model_name) > 0 {
		delete(st.model_host.initial_model_name, st.allocator)
	}
	st.model_host = {}
	if len(st.configured_model_name) > 0 {
		delete(st.configured_model_name, st.allocator)
		st.configured_model_name = ""
	}
	if len(st.active_model_cfg.dir) > 0 {
		delete(st.active_model_cfg.dir, st.allocator)
	}
	st.active_model_cfg = {}
	st.watched_weights_stamp = {}
}

// Compute the filesystem stamp of `<model_dir>/konbu.weights` using a stack path buffer.
// Called ONLY on `activateServer:` / reload — never in a key event.
@(private = "file")
weights_file_stamp :: proc(model_dir: string) -> settings.File_Stamp {
	trimmed := strings.trim_right(model_dir, "/")
	if len(trimmed) == 0 {
		return {}
	}
	suffix :: "/konbu.weights"
	if len(trimmed) + len(suffix) >= 1024 {
		return {}
	}
	buf: [1024]u8
	copy(buf[:len(trimmed)], transmute([]u8)trimmed)
	copy(buf[len(trimmed):len(trimmed) + len(suffix)], transmute([]u8)string(suffix))
	return settings.file_stamp(string(buf[:len(trimmed) + len(suffix)]))
}

// Store the active model config on `st` (handling self-aliasing safely) and snapshot
// the current `konbu.weights` file stamp.
@(private = "file")
set_active_model_cfg :: proc(st: ^Session_Table, cfg: worker.Model_Config) {
	if st == nil {
		return
	}
	next_dir := ""
	if len(cfg.dir) > 0 {
		if cloned, cerr := strings.clone(cfg.dir, st.allocator); cerr == .None {
			next_dir = cloned
		} else {
			return
		}
	}
	if len(st.active_model_cfg.dir) > 0 {
		delete(st.active_model_cfg.dir, st.allocator)
	}
	st.active_model_cfg = worker.Model_Config{
		adapter          = cfg.adapter,
		dir              = next_dir,
		rank_deadline_ms = cfg.rank_deadline_ms,
	}
	st.watched_weights_stamp = weights_file_stamp(next_dir) if cfg.adapter.open != nil else settings.File_Stamp{}
}

// Worker-thread hook delegating Pass-1 generation gating and speculative draft selection
// directly to the single shared `engine.decide_generation` (`core/rank`).
@(private = "file")
imk_generate_gate :: proc(
	user: rawptr,
	meta: worker.Job_Meta,
	candidates: []string,
	scores: []model.Score,
	deadline: time.Tick,
	has_generator: bool,
) -> worker.Generate_Gate_Decision {
	_ = user
	fallback := candidates[0] if len(candidates) > 0 else ""
	dec := engine.decide_generation(
		meta.live,
		has_generator,
		meta.has_constraints,
		deadline,
		candidates,
		scores,
		fallback,
	)
	return worker.Generate_Gate_Decision{
		run           = dec.run,
		num_beams     = dec.num_beams,
		draft_surface = dec.draft_surface,
	}
}

// Worker-thread hook delegating generated-candidate deduplication and reading verification
// directly to the single shared `engine.filter_verified_generated` (`core/verify`).
// Reads only immutable `eng.dict` (outlives the worker because `session_table_destroy` joins
// the worker thread before tearing down the table).
@(private = "file")
imk_verify_generated :: proc(
	user: rawptr,
	reading: string,
	existing_surfaces: []string,
	gen_cands: []model.Generated_Candidate,
	out_indices: []int,
) -> int {
	eng := (^engine.Engine)(user)
	if eng == nil {
		return 0
	}
	return engine.filter_verified_generated(eng.dict, reading, existing_surfaces, "", gen_cands, out_indices)
}

@(private = "package")
clear_entry_round2_cands :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil || entry.round2_cands == nil {
		return
	}
	for &c in entry.round2_cands {
		engine.free_candidate_output(&c, st.allocator)
	}
	delete(entry.round2_cands, st.allocator)
	entry.round2_cands = nil
	entry.round2_gen = 0
}

@(private = "file")
free_candidate_slice :: proc(cands: []engine.Candidate_Output, allocator: runtime.Allocator) {
	if cands == nil {
		return
	}
	for &c in cands {
		engine.free_candidate_output(&c, allocator)
	}
	delete(cands, allocator)
}

@(private = "package")
invalidate_entry_request :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	clear_entry_round2_cands(st, entry)
	if st != nil && st.model_worker != nil && entry.active_ticket != 0 {
		_ = worker.invalidate(st.model_worker, entry.active_ticket)
	}
	entry.active_ticket = 0
}

@(private = "file")
set_configured_model_name :: proc(st: ^Session_Table, name: string) {
	if st == nil {
		return
	}
	next_name := ""
	if len(name) > 0 {
		if cloned, cerr := strings.clone(name, st.allocator); cerr == .None {
			next_name = cloned
		} else {
			return
		}
	}
	if len(st.configured_model_name) > 0 {
		delete(st.configured_model_name, st.allocator)
	}
	st.configured_model_name = next_name
}

@(private = "package")
model_is_active :: proc(st: ^Session_Table) -> bool {
	if st == nil || st.model_worker == nil {
		return false
	}
	return st.model_state == .Ready || st.model_state == .Loading
}

@(private = "package")
sync_model_status_from_worker :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized || st.model_worker == nil {
		return
	}
	snap := worker.snapshot(st.model_worker)
	snap_name := worker.snapshot_model_name(&snap)
	display_name := snap_name if len(snap_name) > 0 else st.configured_model_name

	next_state: Model_Menu_State
	switch snap.model_state {
	case .Loading:
		next_state = .Loading
	case .Ready:
		next_state = .Ready
	case .Off:
		if snap.fails >= 3 {
			next_state = .Off
		} else if snap.last_open_error == .Not_Found {
			next_state = .Missing
		} else if snap.last_open_error != .None {
			next_state = .Error
		} else {
			next_state = .Off
		}
	}
	if next_state != st.model_state || display_name != st.model_name {
		_ = session_table_set_model_status(st, next_state, display_name)
	}
	model_off := !model_is_active(st)
	for _, entry in st.entries {
		if entry != nil && entry.has_sess {
			entry.sess.model_off = model_off
		}
	}
}

@(private = "file")
effective_rank_params :: proc(st: ^Session_Table) -> engine.Rank_Params {
	if st != nil && (st.rank_params.lm_weight != 0 || st.rank_params.dict_weight != 0 || st.rank_params.name_margin != 0) {
		return st.rank_params
	}
	return engine.default_rank_params()
}

// Configure background model worker and optional settings file watching on `st`.
// Does NOT start the worker thread yet: per design 9.2, the worker starts lazily at
// the first `activateServer:` of the process.
session_table_configure_model :: proc(st: ^Session_Table, cfg: Model_Host_Config) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if st.model_worker != nil {
		worker.destroy(st.model_worker)
		st.model_worker = nil
		st.worker_started = false
		st.worker_start_attempted = false
	}
	free_model_host_config(st)

	next := Model_Host_Config{
		enabled       = cfg.enabled,
		initial_model = worker.Model_Config{
			adapter          = cfg.initial_model.adapter,
			rank_deadline_ms = cfg.initial_model.rank_deadline_ms,
		},
		resolver      = cfg.resolver,
		resolver_user = cfg.resolver_user,
		handoff       = cfg.handoff,
		rank_params   = cfg.rank_params,
		use_context   = cfg.use_context,
		context_range = model.resolve_context_range(cfg.context_range),
	}

	ok := false
	defer if !ok {
		if len(next.settings_path) > 0 do delete(next.settings_path, st.allocator)
		if len(next.models_dir) > 0 do delete(next.models_dir, st.allocator)
		if len(next.initial_model.dir) > 0 do delete(next.initial_model.dir, st.allocator)
		if len(next.initial_model_name) > 0 do delete(next.initial_model_name, st.allocator)
	}

	if len(cfg.settings_path) > 0 {
		s, err := strings.clone(cfg.settings_path, st.allocator)
		if err != .None do return false
		next.settings_path = s
	}
	if len(cfg.models_dir) > 0 {
		s, err := strings.clone(cfg.models_dir, st.allocator)
		if err != .None do return false
		next.models_dir = s
	}
	if len(cfg.initial_model.dir) > 0 {
		s, err := strings.clone(cfg.initial_model.dir, st.allocator)
		if err != .None do return false
		next.initial_model.dir = s
	}
	if len(cfg.initial_model_name) > 0 {
		s, err := strings.clone(cfg.initial_model_name, st.allocator)
		if err != .None do return false
		next.initial_model_name = s
	}

	st.model_host = next
	st.rank_params = cfg.rank_params if (cfg.rank_params.lm_weight != 0 || cfg.rank_params.dict_weight != 0 || cfg.rank_params.name_margin != 0) else engine.default_rank_params()
	st.use_context = cfg.use_context
	st.context_range = model.resolve_context_range(cfg.context_range)
	st.settings_loaded = false
	st.settings_broken = false
	st.settings_invalid_context_range = false
	st.settings_has_mtime = false
	st.settings_mtime = {}
	st.settings_cur = settings.defaults()
	st.punctuation_default = engine_punctuation(st.settings_cur.punctuation)
	ok = true
	return true
}

// Configure the active context range on `st` (used by tests and settings reload).
session_table_set_context_range :: proc(st: ^Session_Table, cr: model.Context_Range) {
	if st == nil || !st.initialized {
		return
	}
	st.context_range = model.resolve_context_range(cr)
}

@(private = "file")
engine_punctuation :: proc "contextless" (p: settings.Punctuation) -> engine.Punctuation {
	switch p {
	case .Kuten_Touten: return .Kuten_Touten
	case .Comma_Period: return .Comma_Period
	case .Kuten_Period: return .Kuten_Period
	case .Comma_Touten: return .Comma_Touten
	}
	return .Kuten_Touten
}

// Enable or disable sending surrounding context to the model (design 4.3, S08 #9).
session_table_set_use_context :: proc(st: ^Session_Table, on: bool) {
	if st == nil || !st.initialized {
		return
	}
	st.use_context = on
	if !on {
		for _, entry in st.entries {
			clear_entry_context(st, entry)
		}
		sync_privacy_timer_after_clear(st)
	}
}

// Schedule a non-blocking model reload on the resident worker (design 9.1).
// Returns immediately even while a request is running or another model is opening.
session_table_reload_model :: proc(st: ^Session_Table, cfg: worker.Model_Config, display_name := "") -> worker.Error {
	if st == nil || !st.initialized || st.model_worker == nil {
		return .Invalid_Arg
	}
	set_configured_model_name(st, display_name)
	set_active_model_cfg(st, cfg)
	err := worker.reload(st.model_worker, st.active_model_cfg)
	if err == .None {
		sync_model_status_from_worker(st)
		fix_host_on_model_change(st)
	}
	return err
}

// Access the resident worker (nil until the first activateServer: when model host is enabled).
session_table_worker :: proc(st: ^Session_Table) -> ^worker.Worker {
	if st == nil || !st.initialized {
		return nil
	}
	return st.model_worker
}

@(private = "file")
apply_loaded_settings :: proc(st: ^Session_Table, lr: settings.Load_Result, is_reload: bool) -> (reloaded_model: bool) {
	prev := st.settings_cur
	st.settings_cur = lr.settings
	st.settings_mtime = lr.mod_time
	st.settings_has_mtime = lr.has_mtime
	st.settings_broken = (lr.status == .Broken)
	st.settings_invalid_context_range = lr.invalid_context_range
	st.settings_loaded = true

	st.live_default = lr.settings.live
	st.use_context = lr.settings.use_context
	st.context_range = model_context_range(lr.settings.context_range)
	punct := engine_punctuation(lr.settings.punctuation)
	st.punctuation_default = punct
	for _, e in st.entries {
		if e != nil && !e.closed && e.has_sess {
			engine.session_set_punctuation(&e.sess, punct)
		}
	}
	if !lr.settings.use_context {
		for _, e in st.entries {
			clear_entry_context(st, e)
		}
		sync_privacy_timer_after_clear(st)
	}

	if !st.dict_error && (!is_reload || lr.settings.live != prev.live) {
		for _, e in st.entries {
			if e != nil && !e.closed && e.has_sess &&
			   e.sess.comp.mode == .Empty && e.sess.kana_state.pending_len == 0 {
				e.sess.comp.live = lr.settings.live
			}
		}
	}

	if is_reload && st.model_worker != nil && st.model_host.resolver != nil {
		model_changed := lr.settings.model != prev.model
		retry_unready := lr.settings.model != .None && st.model_state != .Ready && st.model_state != .Loading
		if model_changed || retry_unready {
			dir_buf: [1024]u8
			mcfg, mname := st.model_host.resolver(st.model_host.resolver_user, lr.settings.model, st.model_host.models_dir, dir_buf[:])
			_ = session_table_reload_model(st, mcfg, mname)
			reloaded_model = true
		}
	}
	return reloaded_model
}

// Lazily start the resident worker at the first `activateServer:` (design 9.2),
// hot-reload `settings.json` when its mtime changed (design 11.2), and detect
// weights file appearance, replacement, repair, or removal without restarting.
// Called from `finish_entry_callback` once `entry.in_flight` drops to 0 so any synchronous
// `.Cancelled` delivery from `worker.reload` is never dropped.
@(private = "package")
model_host_on_activate :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	if !st.model_host.enabled {
		if len(st.model_host.settings_path) > 0 {
			if !st.settings_loaded {
				lr := settings.load(st.model_host.settings_path, st.allocator)
				_ = apply_loaded_settings(st, lr, is_reload = false)
			} else {
				mt, has_mt := settings.file_mtime(st.model_host.settings_path)
				changed := (has_mt != st.settings_has_mtime) || (has_mt && mt._nsec != st.settings_mtime._nsec)
				if changed {
					lr := settings.load(st.model_host.settings_path, st.allocator)
					_ = apply_loaded_settings(st, lr, is_reload = true)
				}
			}
		}
		return
	}

	if !st.worker_started {
		if st.worker_start_attempted {
			return
		}
		st.worker_start_attempted = true

		if len(st.model_host.settings_path) > 0 {
			lr := settings.load(st.model_host.settings_path, st.allocator)
			_ = apply_loaded_settings(st, lr, is_reload = false)
		}

		dir_buf: [1024]u8
		init_cfg: worker.Model_Config
		init_name: string
		if st.model_host.resolver != nil {
			choice := st.settings_cur.model if st.settings_loaded else settings.defaults().model
			init_cfg, init_name = st.model_host.resolver(
				st.model_host.resolver_user,
				choice,
				st.model_host.models_dir,
				dir_buf[:],
			)
		} else {
			init_cfg = st.model_host.initial_model
			init_name = st.model_host.initial_model_name
		}
		set_configured_model_name(st, init_name)
		set_active_model_cfg(st, init_cfg)

		w, werr := worker.start(worker.Options{
			initial              = st.active_model_cfg,
			on_result            = model_host_on_result,
			sink_ctx             = rawptr(st),
			handoff              = st.model_host.handoff,
			generate_gate        = imk_generate_gate,
			verify_generated     = imk_verify_generated,
			verify_generated_ctx = rawptr(st.eng),
			allocator            = st.allocator,
		})
		if werr == .None && w != nil {
			st.model_worker = w
			st.worker_started = true
			sync_model_status_from_worker(st)
		} else {
			_ = session_table_set_model_status(st, .Error, init_name)
		}
		return
	}

	sync_model_status_from_worker(st)
	reloaded_model := false
	if len(st.model_host.settings_path) > 0 {
		mt, has_mt := settings.file_mtime(st.model_host.settings_path)
		changed := (has_mt != st.settings_has_mtime) || (has_mt && mt._nsec != st.settings_mtime._nsec)
		if changed {
			lr := settings.load(st.model_host.settings_path, st.allocator)
			reloaded_model = apply_loaded_settings(st, lr, is_reload = true)
		}
	}

	// Detect appearance, replacement, repair, or removal of the active model's
	// `konbu.weights` file without requiring a restart or a settings.json change.
	if !reloaded_model && st.active_model_cfg.adapter.open != nil && len(st.active_model_cfg.dir) > 0 {
		cur_stamp := weights_file_stamp(st.active_model_cfg.dir)
		if cur_stamp != st.watched_weights_stamp {
			_ = session_table_reload_model(st, st.active_model_cfg, st.configured_model_name)
		}
	}
}

// Step 4 of `apply_step_to_client` (design 12): cancel stale requests and publish a new
// Rank request to the background worker whenever `core/compose` asks for one.
@(private = "package")
model_host_after_step :: proc(st: ^Session_Table, entry: ^Session_Entry, out: engine.Step_Output) {
	if st == nil || !st.initialized || entry == nil || entry.closed || !entry.has_sess {
		return
	}
	if st.model_worker == nil {
		return
	}
	if entry.sess.english.visible {
		invalidate_entry_request(st, entry)
		return
	}

	if out.effect.cancel || entry.sess.comp.mode == .Empty || entry.sess.comp.secure {
		clear_entry_round2_cands(st, entry)
		if !out.effect.request && entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
		}
	}

	if entry.sess.words.refresh && entry.sess.comp.mode == .Choose {
		entry.sess.words.refresh = false
		invalidate_entry_request(st, entry)
		request_word_scores(st, entry, 0)
		return
	}
	if !out.effect.request {
		return
	}
	if st.dict_error || entry.sess.comp.secure || entry.sess.comp.pending_insert > 0 {
		return
	}
	if entry.sess.comp.mode == .Empty || entry.sess.comp.mode == .Choose {
		return
	}

	sync_model_status_from_worker(st)
	if !model_is_active(st) {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
		}
		clear_entry_round2_cands(st, entry)
		return
	}

	cands := engine.session_candidates(&entry.sess)
	rd := out.reading
	if len(cands) == 0 || len(rd) == 0 {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
		}
		clear_entry_round2_cands(st, entry)
		return
	}

	left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	right := entry.ctx_right if (st.use_context && entry.has_context) else ""
	ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)

	deadline_ms := worker.rank_deadline_ms(st.model_worker)
	deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

	surf_buf: [model.MAX_CANDIDATES]string
	req, rok := engine.build_request(left, right, rd, cands, deadline, surf_buf[:], ctx_range, model.COMPOSITION_RESERVE_TOKENS)
	if !rok {
		return
	}
	req.allow_self_lm_skip = true

	clear_entry_round2_cands(st, entry)
	is_live := entry.sess.comp.live && entry.sess.comp.mode == .Edit
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = entry.sess.comp.gen,
		round           = 1,
		allow_generate  = true,
		live            = is_live,
		has_constraints = len(entry.sess.constraints) > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if pok {
		entry.active_ticket = ticket
		entry.rank_gen = entry.sess.comp.gen
		entry.rank_deadline = deadline
		st.model_requests_published += 1
	} else {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
		}
	}
}

// Capture the current visible marked string into `buf` so we can detect whether
// an async model result actually changed the displayed text.
@(private = "package")
capture_visible_marked :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	pos := 0
	for sg in engine.session_display_segs(&entry.sess) {
		if pos + len(sg.surface) > len(buf) {
			return "", false
		}
		if len(sg.surface) > 0 {
			copy(buf[pos:pos + len(sg.surface)], transmute([]u8)sg.surface)
			pos += len(sg.surface)
		}
	}
	plen := int(entry.sess.kana_state.pending_len)
	if plen > 0 {
		if plen > len(entry.sess.kana_state.pending) || pos + plen > len(buf) {
			return "", false
		}
		copy(buf[pos:pos + plen], entry.sess.kana_state.pending[:plen])
		pos += plen
	}
	return string(buf[:pos]), true
}

@(private = "file")
apply_async_model_output :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	out: engine.Step_Output,
	gen: u32,
	prev_marked: string,
	has_prev_marked: bool,
) {
	if entry == nil || entry.closed || gc == nil || client_aborted(gc) {
		return
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	if !out.effect.apply {
		return
	}
	if entry.deferred_commit || entry.deferred_deactivate {
		return
	}
	if entry.sess.comp.mode == .Empty || entry.sess.comp.mode == .Choose {
		return
	}
	if entry.sess.comp.mode == .Edit && !entry.sess.comp.live {
		return
	}
	if entry.mark_state == .None || len(out.marked) == 0 {
		return
	}

	changed := !has_prev_marked || out.marked != prev_marked
	if changed {
		_ = set_client_marked_combined(st, entry, gc, out.marked)
		if entry.closed {
			return
		}
		entry.model_revisions += 1
		st.model_results_applied += 1
	}
	entry.last_applied_gen = gen
	engine.session_scrub_buffers(&entry.sess)
}

// Main-thread result callback registered with `worker.Worker` (design 5.3, 7.1, 9.2, 12).
// Always frees `res` via `worker.free_result(res)` on every path, including closed or inactive sessions.
@(private = "package")
model_host_on_result :: proc(res: ^worker.Result, sink_ctx: rawptr) {
	if res == nil {
		return
	}
	defer worker.free_result(res)

	st := (^Session_Table)(sink_ctx)
	if st == nil || !st.initialized {
		return
	}
	st.model_results_received += 1

	// Always refresh model status from the worker first so a 3rd failure or open failure
	// immediately flips the menu state to Off/Error/Missing even if the session is gone.
	sync_model_status_from_worker(st)

	if res.kind == .Check {
		fix_host_on_result(st, res)
		return
	}
	if res.kind != .Rank {
		st.model_results_ignored += 1
		return
	}

	id := Session_ID(res.meta.session_id)
	entry, found := session_table_lookup(st, id)
	if !found || !entry.active || !entry.has_sess || entry.closed {
		st.model_results_ignored += 1
		return
	}
	if entry.in_flight > 0 {
		st.model_results_ignored += 1
		return
	}

	// Design 12: look up live controller/client at delivery time; if nil/gone, free result.
	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	if client == nil {
		st.model_results_ignored += 1
		return
	}

	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)

	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		st.model_results_ignored += 1
		return
	}

	if res.delivery == .Drop || res.status == .Stale {
		st.model_results_ignored += 1
		return
	}
	if res.meta.gen != entry.sess.comp.gen {
		st.model_results_ignored += 1
		return
	}
	if entry.active_ticket != 0 && res.ticket != entry.active_ticket {
		st.model_results_ignored += 1
		return
	}
	if res.meta.round == WORD_ROUND {
		if res.ticket != 0 && res.ticket == entry.active_ticket {
			entry.active_ticket = 0
			deliver_word_scores(st, entry, gc, res)
		}
		return
	}
	if res.ticket == entry.active_ticket {
		entry.active_ticket = 0
	}

	params := effective_rank_params(st)
	req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
	req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
	req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))
	eff_params := engine.effective_rank_params(params, req_left, req_right, req_ctx_range)
	prev_buf: [1024]u8
	prev_marked, has_prev := capture_visible_marked(entry, prev_buf[:])

	if res.meta.round == 2 {
		r2_cands: []engine.Candidate_Output = nil
		if entry.round2_gen == res.meta.gen {
			r2_cands = entry.round2_cands
			entry.round2_cands = nil
			entry.round2_gen = 0
		} else {
			clear_entry_round2_cands(st, entry)
		}
		defer free_candidate_slice(r2_cands, st.allocator)

		out: engine.Step_Output
		err: engine.Error
		if res.delivery == .Scores && res.status == .Scores && len(r2_cands) > 0 {
			scores := worker.result_scores(res)
			lp2: [model.MAX_CANDIDATES]i32
			qn2, qok2 := engine.quantize_scores(scores, lp2[:])
			if qok2 && qn2 > 0 {
				out, err = engine.session_scores(&entry.sess, res.meta.gen, true, false, lp2[:qn2], r2_cands, params, req_left, req_right, req_ctx_range)
			} else {
				out, err = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
			}
		} else {
			// Failed, cancelled, or late round 2 resolves the held round 1 via core/compose.scores (design 5.3, 7.1).
			out, err = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		}
		if err == .None {
			apply_async_model_output(st, entry, gc, out, res.meta.gen, prev_marked, has_prev)
		}
		return
	}

	// Round 1 result.
	clear_entry_round2_cands(st, entry)
	if res.delivery != .Scores || res.status != .Scores {
		_, _ = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		st.model_results_ignored += 1
		return
	}

	scores := worker.result_scores(res)
	lp1: [model.MAX_CANDIDATES]i32
	qn1, qok1 := engine.quantize_scores(scores, lp1[:])
	if !qok1 || qn1 == 0 {
		_, _ = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		st.model_results_ignored += 1
		return
	}

	cands := engine.session_candidates(&entry.sess)
	rd := res.job.reading if res.job != nil else ""

	// Deliver any reading-verified, scored generated candidates through `core/compose.add_generated`
	// BEFORE `session_scores` finalizes (or holds) the generation, matching `engine/model_rank.odin`.
	gen_cands := worker.result_generated(res)
	gen_scores := worker.result_generated_scores(res)
	if len(gen_cands) > 0 && len(gen_scores) == len(gen_cands) && len(rd) > 0 {
		lp_g: [model.MAX_BEAMS]i32
		qn_g, qok_g := engine.quantize_scores(gen_scores, lp_g[:])
		if qok_g && qn_g > 0 {
			beam_cands: [model.MAX_BEAMS]engine.Candidate_Output
			beam_n := 0
			defer for bi in 0 ..< beam_n {
				engine.free_candidate_output(&beam_cands[bi], st.allocator)
			}
			base_cand: ^engine.Candidate_Output = &cands[0] if len(cands) > 0 else nil
			for gi in 0 ..< min(qn_g, len(beam_cands)) {
				bc, berr := engine.make_beam_candidate(rd, gen_cands[gi].surface, base_cand, eff_params.beam_dict_penalty, st.allocator)
				if berr != .None {
					break
				}
				beam_cands[beam_n] = bc
				beam_n += 1
			}
			if beam_n > 0 {
				g_out, g_err := engine.session_add_generated(
					&entry.sess,
					res.meta.gen,
					beam_cands[:beam_n],
					lp_g[:beam_n],
					params,
					req_left,
					req_right,
					req_ctx_range,
				)
				if g_err == .None && g_out.effect.accepted {
					st.model_generations_delivered += u64(beam_n)
				}
			}
		}
	}

	// Shared Round 2 decision rule (`engine.decide_round2`): runs only when `!live`
	// (pause/classic/full mode), no exact greedy KKC argmax, valid prefix, and >= 25 ms remaining.
	can_round2 := st.model_worker != nil &&
		model_is_active(st) &&
		entry.sess.comp.mode != .Empty &&
		entry.sess.comp.mode != .Choose &&
		entry.sess.comp.refined != res.meta.gen &&
		!entry.sess.comp.held &&
		entry.rank_gen == res.meta.gen

	if can_round2 {
		n1 := min(len(cands), qn1)
		if n1 > 0 && len(rd) > 0 {
			ch1 := engine.rerank_candidates(
				cands[:n1],
				lp1[:n1],
				rd,
				entry.sess.constraints[:],
				eff_params.lm_weight,
				eff_params.dict_weight,
				eff_params.name_margin,
			)
			if ch1.found && int(ch1.idx) < n1 {
				pref_buf: [engine.MAX_PREFIX_BYTES]u8
				r2_dec := engine.decide_round2(
					res.meta.live,
					scores,
					cands[ch1.idx].surface,
					scores[ch1.idx],
					entry.rank_deadline,
					pref_buf[:],
				)
				if r2_dec.want && r2_dec.has_budget && engine.session_lattice_matches(&entry.sess, rd) {
					pref_res, cerr := engine.convert_with_prefix(
						st.eng,
						r2_dec.prefix,
						engine.ROUND2_MAX_CANDS,
						engine.SECOND_ROUND_MAX_POPS,
						entry.sess.constraints[:],
						st.allocator,
					)
					entry.path_ok_failures += u64(pref_res.path_ok_failures)
					st.total_path_ok_failures += u64(pref_res.path_ok_failures)
					if cerr == .None && !pref_res.path_ok_failed && len(pref_res.candidates) > 0 {
						hold_out, hold_err := engine.session_scores(&entry.sess, res.meta.gen, true, true, lp1[:n1], nil, params, req_left, req_right, req_ctx_range)
						if hold_err == .None && hold_out.effect.second {
							left := entry.ctx_left if (st.use_context && entry.has_context) else ""
							right := entry.ctx_right if (st.use_context && entry.has_context) else ""
							surf2: [model.MAX_CANDIDATES]string
							req2, rok2 := engine.build_request(left, right, rd, pref_res.candidates, entry.rank_deadline, surf2[:], req_ctx_range, model.COMPOSITION_RESERVE_TOKENS)
							if rok2 {
								meta2 := worker.Job_Meta{
									session_id      = u64(entry.id),
									gen             = res.meta.gen,
									round           = 2,
									allow_generate  = false,
									live            = res.meta.live,
									has_constraints = res.meta.has_constraints,
								}
								ticket2, pok2 := worker.publish(st.model_worker, .Rank, meta2, req2)
								if pok2 {
									entry.round2_cands = pref_res.candidates
									entry.round2_gen = res.meta.gen
									entry.active_ticket = ticket2
									st.model_round2_published += 1
									// Round 1 is held; display stays untouched until round 2 resolves.
									return
								}
							}
							// Could not publish round 2: free candidates and immediately apply held round 1.
							engine.free_prefix_result(&pref_res, st.allocator)
							fb_out, fb_err := engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
							if fb_err == .None {
								apply_async_model_output(st, entry, gc, fb_out, res.meta.gen, prev_marked, has_prev)
							}
							return
						}
						engine.free_prefix_result(&pref_res, st.allocator)
						if hold_err == .None && hold_out.effect.apply {
							apply_async_model_output(st, entry, gc, hold_out, res.meta.gen, prev_marked, has_prev)
						}
						return
					}
					engine.free_prefix_result(&pref_res, st.allocator)
				}
			}
		}
	}

	out, err := engine.session_scores(&entry.sess, res.meta.gen, true, false, lp1[:qn1], nil, params, req_left, req_right, req_ctx_range)
	if err == .None {
		apply_async_model_output(st, entry, gc, out, res.meta.gen, prev_marked, has_prev)
	}
}

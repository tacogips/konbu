// Configures the session table’s model worker and applies settings at activation. It tracks
// which weights are active and reflects the worker state in the menu.
package imk

import "core:strings"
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
	context_range:      model.Context_Range, // initial context range (zero -> default 80 chars)
}

#assert(int(settings.DEFAULT_CONTEXT_RANGE) == model.DEFAULT_CONTEXT_RANGE)
#assert(int(settings.MIN_CONTEXT_RANGE) == model.MIN_CONTEXT_RANGE)
#assert(int(settings.MAX_CONTEXT_RANGE) == model.MAX_CONTEXT_RANGE)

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
	clear_english_base_cache(st)
	st.english_base_model_have = 0
	st.english_base_model_want = 0
	sync_privacy_timer_after_clear(st)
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
	st.settings_invalid_keys = false
	st.settings_has_mtime = false
	st.settings_mtime = {}
	st.settings_cur = settings.defaults()
	st.punctuation_default = engine_punctuation(st.settings_cur.punctuation)
	st.latin_keys = st.settings_cur.latin_keys
	st.space_after_english = st.settings_cur.space_after_english
	st.predict_enabled = st.settings_cur.predict
	st.learn_choices = st.settings_cur.learn_choices
	st.keys = st.settings_cur.keys
	if len(next.settings_path) > 0 {
		choice_host_set_paths_from_settings(st, next.settings_path)
	}
	ok = true
	return true
}

// Access the resident worker (nil until the first activateServer: when model host is enabled).
session_table_worker :: proc(st: ^Session_Table) -> ^worker.Worker {
	if st == nil || !st.initialized {
		return nil
	}
	return st.model_worker
}

// Schedule a non-blocking model reload on the resident worker (design 9.1).
// Returns immediately even while a request is running or another model is opening.
session_table_reload_model :: proc(st: ^Session_Table, cfg: worker.Model_Config, display_name := "") -> worker.Error {
	if st == nil || !st.initialized || st.model_worker == nil {
		return .Invalid_Arg
	}
	set_configured_model_name(st, display_name)
	set_active_model_cfg(st, cfg)
	if st.english_base_count > 0 {
		clear_english_base_cache(st)
		sync_privacy_timer_after_clear(st)
	}
	err := worker.reload(st.model_worker, st.active_model_cfg)
	if err == .None {
		sync_model_status_from_worker(st)
		fix_host_on_model_change(st)
	}
	return err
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
	defer choice_host_on_activate(st)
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
			generate_gate        = allow_worker_generation,
			verify_generated     = verify_worker_generated_reading,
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
		auto_download_on_activate(st)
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

	auto_download_on_activate(st)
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
	if entry.active_ticket == 0 || res.ticket == 0 || res.ticket != entry.active_ticket ||
	   (entry.active_round != 0 && res.meta.round != entry.active_round) {
		st.model_results_ignored += 1
		return
	}
	switch res.meta.round {
	case WORD_ROUND:
		entry.active_ticket = 0
		entry.active_round = 0
		deliver_word_scores(st, entry, gc, res)
	case MIXED_ROUND:
		apply_mixed_rank_result(st, entry, gc, res)
	case ENGLISH_ROUND, ENGLISH_BASE_ROUND:
		apply_english_rank_result(st, entry, gc, res)
	case:
		apply_conversion_rank_result(st, entry, gc, res)
	}
}

// Configure the active context range on `st` (used by tests and settings reload).
session_table_set_context_range :: proc(st: ^Session_Table, cr: model.Context_Range) {
	if st == nil || !st.initialized {
		return
	}
	st.context_range = model.resolve_context_range(cr)
	for _, entry in st.entries {
		trim_entry_own_left_to_range(st, entry)
	}
}

// Enable or disable sending surrounding context to the model (design 4.3, S08 #9).
session_table_set_use_context :: proc(st: ^Session_Table, on: bool) {
	if st == nil || !st.initialized {
		return
	}
	st.use_context = on
	if !on {
		clear_english_base_cache(st)
		for _, entry in st.entries {
			clear_entry_context(st, entry)
			clear_entry_own_left(st, entry)
		}
		sync_privacy_timer_after_clear(st)
	}
}

@(private = "package")
apply_loaded_settings :: proc(st: ^Session_Table, lr: settings.Load_Result, is_reload: bool) -> (reloaded_model: bool) {
	prev := st.settings_cur
	st.settings_cur = lr.settings
	st.settings_mtime = lr.mod_time
	st.settings_has_mtime = lr.has_mtime
	st.settings_broken = (lr.status == .Broken)
	st.settings_invalid_context_range = lr.invalid_context_range
	st.settings_invalid_keys = lr.invalid_keys
	st.settings_loaded = true

	st.live_default = lr.settings.live
	st.use_context = lr.settings.use_context
	st.context_range = model_context_range(lr.settings.context_range)
	st.latin_keys = lr.settings.latin_keys
	st.space_after_english = lr.settings.space_after_english
	session_table_set_predict_enabled(st, lr.settings.predict)
	st.learn_choices = lr.settings.learn_choices
	st.keys = lr.settings.keys
	punct := engine_punctuation(lr.settings.punctuation)
	st.punctuation_default = punct
	for _, e in st.entries {
		if e != nil && !e.closed && e.has_sess {
			engine.session_set_punctuation(&e.sess, punct)
			if e.sess.comp.mode == .Empty && e.sess.kana_state.pending_len == 0 {
				e.active_keys = lr.settings.keys
				engine.session_set_space_after_english(&e.sess, lr.settings.space_after_english)
			}
		}
	}
	if !lr.settings.use_context {
		clear_english_base_cache(st)
		for _, e in st.entries {
			clear_entry_context(st, e)
			clear_entry_own_left(st, e)
		}
		sync_privacy_timer_after_clear(st)
	} else {
		for _, e in st.entries {
			trim_entry_own_left_to_range(st, e)
		}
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
	if snap.have != st.english_base_model_have || snap.want != st.english_base_model_want || model_off {
		if st.english_base_count > 0 {
			clear_english_base_cache(st)
			sync_privacy_timer_after_clear(st)
		}
		st.english_base_model_have = snap.have
		st.english_base_model_want = snap.want
	}
	for _, entry in st.entries {
		if entry != nil && entry.has_sess {
			entry.sess.model_off = model_off
		}
	}
}

@(private = "package")
effective_rank_params :: proc(st: ^Session_Table) -> engine.Rank_Params {
	if st != nil && (st.rank_params.lm_weight != 0 || st.rank_params.dict_weight != 0 || st.rank_params.name_margin != 0) {
		return st.rank_params
	}
	return engine.default_rank_params()
}

@(private = "file")
engine_punctuation :: proc "contextless" (p: settings.Punctuation) -> engine.Punctuation {
	switch p {
	case .Kuten_Touten: return .Kuten_Touten
	case .Comma_Period: return .Comma_Period
	case .Kuten_Period: return .Kuten_Period
	case .Comma_Touten: return .Comma_Touten
	case .Ascii_Comma_Touten: return .Ascii_Comma_Touten
	case .Ascii_Comma_Period: return .Ascii_Comma_Period
	case .Kuten_Ascii_Period: return .Kuten_Ascii_Period
	case .Comma_Ascii_Period: return .Comma_Ascii_Period
	case .Ascii_Comma_Ascii_Period: return .Ascii_Comma_Ascii_Period
	}
	return .Kuten_Touten
}

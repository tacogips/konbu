package imk

import "base:runtime"
import "core:math"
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
	learning_path:      string,              // optional path to predict_learning.bin (empty disables disk persistence)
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
	if len(st.model_host.learning_path) > 0 {
		delete(st.model_host.learning_path, st.allocator)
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
clear_entry_english_pending :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.english_pending_valid = false
	entry.english_pending_gen = 0
	entry.english_pending_jp_score = {}
	entry.english_pending_en_score = {}
	entry.english_pending_jp_buf = {}
	entry.english_pending_jp_len = 0
	entry.english_pending_en_buf = {}
	entry.english_pending_en_len = 0
	entry.english_pending_has_pair = false
	entry.english_pending_pair_sc = {}
}

@(private = "package")
clear_english_base_cache :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	st.english_base_cache = {}
	st.english_base_count = 0
	st.english_base_lru_seq = 0
}

@(private = "package")
expire_english_base_cache :: proc(st: ^Session_Table, now: i64, expire_ns: i64) -> (min_rem: i64, has_pending: bool, expired_any: bool) {
	if st == nil || st.english_base_count <= 0 {
		return 0, false, false
	}
	count := 0
	for &e in st.english_base_cache {
		if !e.occupied {
			continue
		}
		if now - e.used_ns >= expire_ns {
			e = {}
			expired_any = true
			continue
		}
		count += 1
		rem := expire_ns - (now - e.used_ns)
		if rem < 0 do rem = 0
		if !has_pending || rem < min_rem {
			min_rem = rem
			has_pending = true
		}
	}
	st.english_base_count = count
	return min_rem, has_pending, expired_any
}

@(private = "package")
fire_english_base_privacy_gen :: proc(st: ^Session_Table, gen: u64, now: i64, expire_ns: i64) -> bool {
	if st == nil || gen == 0 || st.english_base_count <= 0 {
		return false
	}
	cleared := false
	for &e in st.english_base_cache {
		if e.occupied && e.privacy_gen == gen && now - e.used_ns >= expire_ns {
			e = {}
			if st.english_base_count > 0 {
				st.english_base_count -= 1
			}
			cleared = true
		}
	}
	return cleared
}

@(private = "file")
english_base_cache_lookup :: proc(st: ^Session_Table, jp: string, en: string) -> (diff: f32, found: bool) {
	if st == nil || !st.initialized || st.english_base_count <= 0 {
		return 0, false
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	_, _, expired_any := expire_english_base_cache(st, now, expire_ns)
	if expired_any {
		sync_privacy_timer_after_clear(st)
	}
	if len(jp) == 0 || len(jp) > len(English_Base_Entry{}.jp) || len(en) == 0 || len(en) > len(English_Base_Entry{}.en) {
		return 0, false
	}
	for &e in st.english_base_cache {
		if !e.occupied {
			continue
		}
		if int(e.jp_len) == len(jp) && int(e.en_len) == len(en) &&
		   string(e.jp[:e.jp_len]) == jp && string(e.en[:e.en_len]) == en {
			st.english_base_lru_seq += 1
			e.lru_seq = st.english_base_lru_seq
			e.used_ns = now
			e.privacy_gen = next_privacy_token(st)
			schedule_privacy_timer(st, 0, e.privacy_gen)
			return e.diff, true
		}
	}
	return 0, false
}

@(private = "file")
english_base_cache_store :: proc(st: ^Session_Table, jp: string, en: string, diff: f32) {
	if st == nil || !st.initialized || !st.use_context || !model_is_active(st) {
		return
	}
	if st.is_secure_input != nil && st.is_secure_input() {
		return
	}
	if len(jp) == 0 || len(jp) > len(English_Base_Entry{}.jp) || len(en) == 0 || len(en) > len(English_Base_Entry{}.en) {
		return
	}
	if math.is_nan(diff) || math.is_inf(diff, 0) {
		return
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	_, _, _ = expire_english_base_cache(st, now, expire_ns)

	target := -1
	free_slot := -1
	lru_slot := 0
	for &e, i in st.english_base_cache {
		if !e.occupied {
			if free_slot < 0 {
				free_slot = i
			}
			continue
		}
		if int(e.jp_len) == len(jp) && int(e.en_len) == len(en) &&
		   string(e.jp[:e.jp_len]) == jp && string(e.en[:e.en_len]) == en {
			target = i
			break
		}
		if !st.english_base_cache[lru_slot].occupied || e.lru_seq < st.english_base_cache[lru_slot].lru_seq {
			lru_slot = i
		}
	}
	was_new := false
	if target < 0 {
		if free_slot >= 0 {
			target = free_slot
			was_new = true
		} else {
			target = lru_slot
			st.english_base_cache[target] = {}
		}
	}
	slot := &st.english_base_cache[target]
	slot^ = {}
	copy(slot.jp[:len(jp)], transmute([]u8)jp)
	copy(slot.en[:len(en)], transmute([]u8)en)
	slot.jp_len = u8(len(jp))
	slot.en_len = u16(len(en))
	slot.diff = diff
	slot.used_ns = now
	st.english_base_lru_seq += 1
	slot.lru_seq = st.english_base_lru_seq
	slot.privacy_gen = next_privacy_token(st)
	slot.occupied = true
	if was_new {
		st.english_base_count += 1
	}
	schedule_privacy_timer(st, 0, slot.privacy_gen)
}

@(private = "package")
clear_entry_mixed_pending :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if entry.has_mixed_pending {
		engine.free_mixed_candidate_set(&entry.mixed_pending_set)
		entry.has_mixed_pending = false
	}
}

@(private = "package")
invalidate_entry_request :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)
	clear_entry_predict_pending(st, entry)
	if st != nil && st.model_worker != nil && entry.active_ticket != 0 {
		_ = worker.invalidate(st.model_worker, entry.active_ticket)
	}
	entry.active_ticket = 0
	entry.active_round = 0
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
	if len(cfg.learning_path) > 0 {
		s, err := strings.clone(cfg.learning_path, st.allocator)
		if err != .None do return false
		next.learning_path = s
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
	st.keys = st.settings_cur.keys
	if len(next.learning_path) > 0 {
		_ = session_table_set_predict_learning_path(st, next.learning_path)
	}
	ok = true
	return true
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

// Access the resident worker (nil until the first activateServer: when model host is enabled).
session_table_worker :: proc(st: ^Session_Table) -> ^worker.Worker {
	if st == nil || !st.initialized {
		return nil
	}
	return st.model_worker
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

// Worker round tags beyond standard Rank rounds 1 and 2 (`WORD_ROUND = 3` in words_darwin.odin).
@(private = "package")
ENGLISH_ROUND      :: u8(4)
@(private = "package")
ENGLISH_BASE_ROUND :: u8(5)
@(private = "package")
MIXED_ROUND        :: u8(6)

@(private = "file")
capture_reading_with_pending :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	s := &entry.sess
	rlen := s.reading_bytes
	plen := int(s.kana_state.pending_len)
	if rlen < 0 || rlen > len(s.reading_buf) || plen < 0 || plen > len(s.kana_state.pending) {
		return "", false
	}
	if rlen + plen == 0 || rlen + plen > len(buf) {
		return "", false
	}
	if rlen > 0 {
		copy(buf[:rlen], s.reading_buf[:rlen])
	}
	if plen > 0 {
		copy(buf[rlen:rlen + plen], s.kana_state.pending[:plen])
	}
	return string(buf[:rlen + plen]), true
}

// True iff `entry` will want a pause-time English/symbol/pair/mixed judgement once typing pauses.
@(private = "package")
entry_needs_pause_english :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || st.model_worker == nil || entry == nil || entry.closed || !entry.has_sess {
		return false
	}
	if st.dict_error || !model_is_active(st) || entry.sess.english.visible || entry.sess.comp.secure {
		return false
	}
	if entry.mixed_attempt_gen != entry.sess.comp.gen && engine.session_may_need_mixed(&entry.sess) {
		return true
	}
	if entry.kana_english_attempt_gen == entry.sess.comp.gen {
		return false
	}
	if w, romaji_complete, ok := engine.typed_english_candidate(&entry.sess); ok {
		_ = w
		if !romaji_complete {
			return true
		}
		// Single-kana complete Romaji syllables (e.g. "ha" -> "は") do not trigger model judgement.
		if entry.sess.comp.reading < 2 {
			return false
		}
		left := entry.ctx_left if (st.use_context && entry.has_context) else ""
		right := entry.ctx_right if (st.use_context && entry.has_context) else ""
		ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
		has_left, has_right := engine.english_has_context(left, right, ctx_range)
		if has_left || has_right {
			return true
		}
	}
	if plan, pok := engine.analyze_enclosing_pairs(&entry.sess); pok && plan.matched_pairs > 0 {
		return true
	}
	return false
}

// Publish at most ONE combined ENGLISH_ROUND request ([jp, ascii?, pair?]) for `gen`.
@(private = "package")
publish_pause_english_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gen: u32,
	for_choose: bool,
) -> bool {
	if st == nil || st.model_worker == nil || entry == nil || entry.closed || !entry.has_sess {
		return false
	}
	if st.dict_error || entry.sess.comp.secure || entry.sess.comp.pending_insert > 0 {
		return false
	}
	if gen == 0 || entry.sess.comp.gen != gen || entry.kana_english_attempt_gen == gen || (!for_choose && entry.last_failed_gen == gen) {
		return false
	}
	if !for_choose && entry.sess.english.visible {
		return false
	}
	sync_model_status_from_worker(st)
	if !model_is_active(st) {
		return false
	}

	jp_buf: [1024]u8
	jp_surf, jp_ok := capture_real_marked(entry, jp_buf[:])
	if !jp_ok || len(jp_surf) == 0 {
		return false
	}
	rd_buf: [512]u8
	rd, rd_ok := capture_reading_with_pending(entry, rd_buf[:])
	if !rd_ok || len(rd) == 0 {
		return false
	}

	left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	right := entry.ctx_right if (st.use_context && entry.has_context) else ""
	ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
	has_left, has_right := engine.english_has_context(left, right, ctx_range)

	ascii_buf: [engine.MAX_TYPED_KEYS]u8
	ascii_word := ""
	has_ascii := false
	romaji_complete := false
	if for_choose {
		if w, wok := engine.kana_list_english_candidate(&entry.sess, ascii_buf[:]); wok && len(w) >= 2 && w != jp_surf {
			ascii_word = w
			has_ascii = true
			romaji_complete = !entry.sess.kana_mode && entry.sess.english.romaji_complete
		}
	} else {
		if w, rc, wok := engine.typed_english_candidate(&entry.sess); wok && len(w) >= 2 && w != jp_surf {
			if !rc || has_left || has_right {
				ascii_word = w
				has_ascii = true
				romaji_complete = rc
			}
		}
	}

	pair_buf: [288]u8
	pair_surf := ""
	has_pair := false
	if ps, pok := engine.session_paired_candidate(&entry.sess, pair_buf[:]); pok && len(ps) > 0 && ps != jp_surf {
		if !has_ascii || ps != ascii_word {
			pair_surf = ps
			has_pair = true
		}
	}

	if !has_ascii && !has_pair && (for_choose || entry.mixed_attempt_gen == gen || !engine.session_may_need_mixed(&entry.sess)) {
		return false
	}

	// True iff `has_pair` comes from a genuine non-natural enclosing pair (not a natural
	// Japanese yoon `ょ` + particle `を` like `きょうの...を...` accidentally matching `(...)`).
	pair_is_yoon_wo := false
	if has_pair && entry.sess.kana_mode {
		if plan, pok := engine.analyze_enclosing_pairs(&entry.sess); pok && plan.matched_pairs == 1 && plan.primary_kind == .Paren {
			m0 := plan.marks[0]
			if m0.ascii == '(' && m0.rune_pos > 0 && int(m0.rune_pos) < int(entry.sess.comp.reading) {
				b0 := int(entry.sess.rune_offs[m0.rune_pos - 1])
				b1 := int(entry.sess.rune_offs[m0.rune_pos])
				if b0 >= 0 && b1 > b0 && b1 <= entry.sess.reading_bytes {
					pr := string(entry.sess.reading_buf[b0:b1])
					if pr == "き" || pr == "し" || pr == "ち" || pr == "に" || pr == "ひ" ||
					   pr == "み" || pr == "り" || pr == "ぎ" || pr == "じ" || pr == "び" || pr == "ぴ" {
						pair_is_yoon_wo = true
					}
				}
			}
		}
	}

	// For live calm pause (`!for_choose`): run mixed-span lattice + cheap-evidence selection
	// unless this is a genuine enclosing pair or a Romaji complete-kana single word with context
	// (which uses the existing ENGLISH_ROUND + ENGLISH_BASE_ROUND path).
	use_mixed := !for_choose &&
		(!has_pair || pair_is_yoon_wo) &&
		!(has_ascii && romaji_complete && (has_left || has_right)) &&
		entry.mixed_attempt_gen != gen &&
		engine.session_may_need_mixed(&entry.sess)

	if use_mixed {
		entry.mixed_attempt_gen = gen
		set, merr := engine.build_mixed_candidates(&entry.sess, st.allocator)
		if merr == .None && !set.skipped && set.count > 0 {
			if !engine.mixed_set_is_simple_whole_word(&entry.sess, &set) {
				score_cands: [engine.MAX_MIXED_CANDS + 1]string
				arena_buf: [(engine.MAX_MIXED_CANDS + 1) * (engine.MAX_MIXED_SURF_BYTES + 8)]u8
				n_sc, _ := engine.prepare_mixed_scoring_candidates(&set, right, ctx_range, score_cands[:], arena_buf[:])
				if n_sc >= 2 {
					deadline_ms := worker.rank_deadline_ms(st.model_worker)
					deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

					clear_entry_round2_cands(st, entry)
					clear_entry_english_pending(entry)
					clear_entry_mixed_pending(entry)

					req := model.Request{
						left                   = left,
						right                  = right,
						reading                = rd,
						candidates             = score_cands[:n_sc],
						deadline               = deadline,
						allow_self_lm_skip     = false,
						self_lm_only           = true,
						context_range          = ctx_range,
						context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
					}
					meta := worker.Job_Meta{
						session_id      = u64(entry.id),
						gen             = gen,
						round           = MIXED_ROUND,
						allow_generate  = false,
						live            = true,
						has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
					}
					ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
					if pok {
						entry.mixed_pending_set = set
						entry.has_mixed_pending = true
						entry.active_ticket = ticket
						entry.active_round = MIXED_ROUND
						entry.rank_gen = gen
						entry.rank_deadline = deadline
						entry.mixed_requested_count += 1
						st.model_requests_published += 1
						return true
					}
				}
				engine.free_mixed_candidate_set(&set)
				return false
			}
			// Simple single whole-composition word (`konbu`, `alt`, `ok`, `Hello`): fall through
			// to 2-cand ENGLISH_ROUND below.
			engine.free_mixed_candidate_set(&set)
		} else {
			if merr == .None {
				engine.free_mixed_candidate_set(&set)
				entry.mixed_skipped_count += 1
			}
			// Skip gate fired (Japanese is good everywhere): only fall through to ENGLISH_ROUND
			// for whole-composition symbol tokens (`a==b`, `(ok)`, `a[0]`, `~/tmp`, `*.txt`) or
			// short <= 3-key Kana words (for Space/live parity on 2-3 char tokens).
			if !(has_ascii && (engine.has_whole_ascii_symbol_token(ascii_word) || (entry.sess.kana_mode && len(ascii_word) <= 3))) {
				return false
			}
		}
	}

	if !has_ascii && !has_pair {
		return false
	}

	cands: [3]string
	n_cands := 1
	cands[0] = jp_surf
	if has_ascii {
		cands[n_cands] = ascii_word
		n_cands += 1
	}
	if has_pair {
		cands[n_cands] = pair_surf
		n_cands += 1
	}

	deadline_ms := worker.rank_deadline_ms(st.model_worker)
	deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)

	req := model.Request{
		left                   = left,
		right                  = right,
		reading                = rd,
		candidates             = cands[:n_cands],
		deadline               = deadline,
		allow_self_lm_skip     = false,
		self_lm_only           = true,
		context_range          = ctx_range,
		context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
	}
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = gen,
		round           = ENGLISH_ROUND,
		allow_generate  = false,
		live            = true,
		has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if !pok {
		return false
	}
	entry.kana_english_attempt_gen = gen
	entry.active_ticket = ticket
	entry.active_round = ENGLISH_ROUND
	entry.rank_gen = gen
	entry.rank_deadline = deadline
	entry.english_req_has_ascii = has_ascii
	entry.english_req_has_pair = has_pair
	entry.english_req_romaji_complete = romaji_complete
	if has_pair && len(pair_surf) <= len(entry.english_req_pair_buf) {
		copy(entry.english_req_pair_buf[:len(pair_surf)], transmute([]u8)pair_surf)
		entry.english_req_pair_len = u16(len(pair_surf))
	} else {
		entry.english_req_pair_len = 0
	}
	st.model_requests_published += 1
	return true
}

@(private = "file")
publish_english_request :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	round: u8,
	gen: u32,
	reading: string,
	jp_surface: string,
	en_word: string,
	left: string,
	right: string,
	ctx_range: model.Context_Range,
	deadline: time.Tick,
) -> bool {
	if st == nil || st.model_worker == nil || entry == nil || !model_is_active(st) {
		return false
	}
	if len(reading) == 0 || len(jp_surface) == 0 || len(en_word) == 0 || jp_surface == en_word {
		return false
	}
	if time.tick_diff(time.tick_now(), deadline) <= 0 {
		return false
	}
	cands := [2]string{jp_surface, en_word}
	req := model.Request{
		left                   = left,
		right                  = right,
		reading                = reading,
		candidates             = cands[:],
		deadline               = deadline,
		allow_self_lm_skip     = false,
		self_lm_only           = true,
		context_range          = ctx_range,
		context_reserve_tokens = model.COMPOSITION_RESERVE_TOKENS,
	}
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = gen,
		round           = round,
		allow_generate  = false,
		live            = true,
		has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if !pok {
		return false
	}
	entry.active_ticket = ticket
	entry.active_round = round
	entry.rank_gen = gen
	entry.rank_deadline = deadline
	st.model_requests_published += 1
	return true
}

@(private = "file")
publish_english_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gen: u32,
	reading: string,
	jp_surface: string,
	en_word: string,
	left: string,
	right: string,
	ctx_range: model.Context_Range,
	deadline: time.Tick,
) -> bool {
	clear_entry_english_pending(entry)
	if entry.sess.kana_mode {
		entry.kana_english_attempt_gen = gen
	}
	return publish_english_request(
		st, entry, ENGLISH_ROUND, gen, reading, jp_surface, en_word, left, right, ctx_range, deadline,
	)
}

@(private = "file")
publish_english_base_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gen: u32,
	reading: string,
	jp_surface: string,
	en_word: string,
	ctx_range: model.Context_Range,
	deadline: time.Tick,
) -> bool {
	return publish_english_request(
		st, entry, ENGLISH_BASE_ROUND, gen, reading, jp_surface, en_word, "", "", ctx_range, deadline,
	)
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

	if entry.sess.words.refresh && entry.sess.comp.mode == .Choose {
		entry.sess.words.refresh = false
		invalidate_entry_request(st, entry)
		request_word_scores(st, entry, 0)
		return
	}

	if entry.sess.comp.mode == .Choose {
		if entry.sess.choose_touched {
			if entry.active_ticket != 0 && (entry.active_round == ENGLISH_ROUND || entry.active_round == ENGLISH_BASE_ROUND) {
				invalidate_entry_request(st, entry)
			}
			return
		}
		if !entry.sess.kana_list_reordered &&
		   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != entry.sess.comp.gen) {
			if entry.active_ticket != 0 && entry.active_round == ENGLISH_ROUND && entry.rank_gen == entry.sess.comp.gen {
				clear_entry_round2_cands(st, entry)
				clear_entry_english_pending(entry)
				clear_entry_mixed_pending(entry)
				return
			}
			if entry.active_ticket != 0 && entry.active_round == ENGLISH_BASE_ROUND && entry.rank_gen == entry.sess.comp.gen {
				clear_entry_round2_cands(st, entry)
				// Keep entry.english_pending_* intact so Space pressed while ENGLISH_BASE_ROUND
				// runs still delivers the 95% leader decision once while the list is untouched.
				return
			}
			wait_for_r1 := !entry.sess.kana_mode && !out.effect.cancel &&
				entry.active_ticket != 0 && entry.active_round == 1 && entry.rank_gen == entry.sess.comp.gen
			if !wait_for_r1 && entry.kana_english_attempt_gen != entry.sess.comp.gen &&
			   (entry.sess.comp.refined != entry.sess.comp.gen || entry.sess.comp.has_result) {
				if out.effect.cancel && entry.active_ticket != 0 {
					invalidate_entry_request(st, entry)
				}
				if publish_pause_english_decision(st, entry, entry.sess.comp.gen, for_choose = true) {
					return
				}
			}
		}
		if out.effect.cancel {
			invalidate_entry_request(st, entry)
		}
		return
	}

	if out.effect.cancel || entry.sess.comp.mode == .Empty || entry.sess.comp.secure {
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		if !out.effect.request && entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
	}

	if !out.effect.request {
		// Point 6: live Edit English/symbol/pair judgement is requested at most once per calm pause
		// (never immediately on every keystroke). Ensure the pause timer is armed if eligible.
		if entry_in_calm_live_edit(entry) {
			calm_sync_entry_pause(st, entry)
		}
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
			entry.active_round = 0
		}
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		return
	}

	cands := engine.session_candidates(&entry.sess)
	rd := out.reading
	if len(cands) == 0 || len(rd) == 0 {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
		clear_entry_round2_cands(st, entry)
		clear_entry_english_pending(entry)
		clear_entry_mixed_pending(entry)
		return
	}

	left := entry.ctx_left if (st.use_context && entry.has_context) else ""
	right := entry.ctx_right if (st.use_context && entry.has_context) else ""
	ctx_range := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)

	deadline_ms := worker.rank_deadline_ms(st.model_worker)
	deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond)

	surf_buf: [model.MAX_CANDIDATES]string
	model_rd_buf: [engine.MAX_MIXED_SURF_BYTES]u8
	model_rd := engine.session_model_reading(&entry.sess, model_rd_buf[:])
	if len(model_rd) == 0 {
		model_rd = rd
	}
	req, rok := engine.build_request(left, right, model_rd, cands, deadline, surf_buf[:], ctx_range, model.COMPOSITION_RESERVE_TOKENS)
	if !rok {
		return
	}
	req.allow_self_lm_skip = true

	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)
	is_live := entry.sess.comp.live && entry.sess.comp.mode == .Edit
	meta := worker.Job_Meta{
		session_id      = u64(entry.id),
		gen             = entry.sess.comp.gen,
		round           = 1,
		allow_generate  = true,
		live            = is_live,
		has_constraints = len(entry.sess.constraints) > 0 || entry.sess.decided_mixed_count > 0,
	}
	ticket, pok := worker.publish(st.model_worker, .Rank, meta, req)
	if pok {
		entry.active_ticket = ticket
		entry.active_round = 1
		entry.rank_gen = entry.sess.comp.gen
		entry.rank_deadline = deadline
		st.model_requests_published += 1
	} else {
		if entry.active_ticket != 0 {
			_ = worker.invalidate(st.model_worker, entry.active_ticket)
			entry.active_ticket = 0
			entry.active_round = 0
		}
	}
}

// Public test/eval wrapper for capturing the session's current real marked text into `buf`.
capture_real_marked_eval :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	return capture_real_marked(entry, buf)
}

// Capture the current real conversion marked string into `buf` (from `entry.sess.display_segs`
// or `english_word` when `english.visible`), independent of any calm presentation deferral.
@(private = "package")
capture_real_marked :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	if entry.sess.english.visible {
		w := engine.english_word(&entry.sess)
		if len(w) > len(buf) {
			return "", false
		}
		copy(buf[:len(w)], transmute([]u8)w)
		return string(buf[:len(w)]), true
	}
	if entry.sess.comp.mode == .Choose && entry.sess.mixed_span_preview && entry.sess.mixed_preview_len > 0 {
		w := string(entry.sess.mixed_preview_buf[:entry.sess.mixed_preview_len])
		if len(w) > len(buf) {
			return "", false
		}
		copy(buf[:len(w)], transmute([]u8)w)
		return string(buf[:len(w)]), true
	}
	if entry.sess.comp.mode == .Choose && entry.sess.whole_comp_preview &&
	   entry.sess.focused_cand >= 0 && entry.sess.focused_cand < len(entry.sess.seg_cands) {
		w := entry.sess.seg_cands[entry.sess.focused_cand].surface
		if len(w) > len(buf) {
			return "", false
		}
		copy(buf[:len(w)], transmute([]u8)w)
		return string(buf[:len(w)]), true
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
) -> bool {
	if entry == nil || entry.closed || gc == nil || client_aborted(gc) {
		return false
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	if !out.effect.apply {
		return false
	}
	if entry.deferred_commit || entry.deferred_deactivate {
		return false
	}
	if entry.sess.comp.mode == .Empty || entry.sess.comp.mode == .Choose {
		return false
	}
	if entry.sess.comp.mode == .Edit && !entry.sess.comp.live {
		return false
	}
	if entry.mark_state == .None || len(out.marked) == 0 {
		return false
	}

	// Live Edit uses calm presentation: at most one non-pause update per key, touching only
	// segments before the last one, while the last segment waits for a follow-up segment or pause.
	if entry_in_calm_live_edit(entry) {
		aok, drew := calm_apply_nonfinal_to_client(st, entry, gc, gen, is_fallback = false)
		if entry.closed || !aok {
			return false
		}
		if drew {
			entry.model_revisions += 1
			st.model_results_applied += 1
		}
		entry.last_applied_gen = gen
		engine.session_scrub_buffers(&entry.sess)
		return true
	}

	changed := !has_prev_marked || out.marked != prev_marked
	if changed {
		mstat, accepted, called := set_client_marked_combined_ex(st, entry, gc, out.marked)
		if entry.closed || !accepted || mstat == .Refused {
			return false
		}
		if called {
			entry.model_revisions += 1
			st.model_results_applied += 1
		}
	}
	entry.last_applied_gen = gen
	engine.session_scrub_buffers(&entry.sess)
	return true
}

@(private = "file")
finish_english_decision :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	res: ^worker.Result,
	prefer_en: bool,
	prefer_pair: bool,
	en_word: string,
	pair_surface: string,
	params: engine.Rank_Params,
	req_left: string,
	req_right: string,
	req_ctx_range: model.Context_Range,
	prev_marked: string,
	has_prev: bool,
) {
	was_held := entry.sess.comp.held
	if entry.sess.comp.reading >= 2 && (was_held || entry.sess.comp.refined != res.meta.gen) {
		out, err := engine.session_scores(&entry.sess, res.meta.gen, prefer_en || prefer_pair, false, nil, nil, params, req_left, req_right, req_ctx_range)
		if err != .None {
			return
		}
		if !out.effect.accepted && entry.sess.comp.refined != res.meta.gen {
			st.model_results_ignored += 1
			return
		}
		entry.path_ok_failures += u64(out.path_ok_failures)
		st.total_path_ok_failures += u64(out.path_ok_failures)
		if was_held && !prefer_en && !prefer_pair {
			_ = apply_async_model_output(st, entry, gc, out, res.meta.gen, prev_marked, has_prev)
			return
		}
	}
	if entry.closed || gc == nil || client_aborted(gc) ||
	   entry.deferred_commit || entry.deferred_deactivate ||
	   entry.mark_state == .None || !entry_in_calm_live_edit(entry) || entry.sess.comp.gen != res.meta.gen {
		return
	}
	if prefer_pair && len(pair_surface) > 0 {
		if !engine.session_set_pair_preview(&entry.sess, pair_surface) {
			return
		}
	} else if prefer_en && len(en_word) > 0 {
		entry.sess.english.pair_visible = false
		entry.sess.english.visible = true
	} else {
		if res.delivery != .Scores || res.status != .Scores {
			st.model_results_ignored += 1
		}
		entry.calm.fallback_deadline_ns = 0
		entry.calm.fallback_gen = 0
		calm_sync_entry_pause(st, entry)
		if !entry.closed && entry.active_ticket == 0 && entry.calm.pause_applied_gen == res.meta.gen && entry.sess.comp.gen == res.meta.gen {
			_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
		}
		return
	}

	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0
	entry.calm.nonfinal_updated_gen = res.meta.gen
	if entry.calm.pause_applied_gen == res.meta.gen {
		aok, drew := calm_apply_post_pause_to_client(st, entry, gc, res.meta.gen)
		if entry.closed || !aok {
			return
		}
		if drew {
			entry.model_revisions += 1
			st.model_results_applied += 1
		}
	} else {
		calm_sync_entry_pause(st, entry)
	}
	entry.last_applied_gen = res.meta.gen
	engine.session_scrub_buffers(&entry.sess)
	if !entry.closed && entry.active_ticket == 0 && entry.calm.pause_applied_gen == res.meta.gen && entry.sess.comp.gen == res.meta.gen {
		_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
	}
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
	if res.meta.round == PREDICT_ROUND {
		if entry.active_ticket != 0 && res.ticket == entry.active_ticket && entry.active_round == PREDICT_ROUND {
			entry.active_ticket = 0
			entry.active_round = 0
			deliver_predict_result(st, entry, gc, res)
		} else {
			st.predict_results_ignored += 1
			st.model_results_ignored += 1
		}
		return
	}
	if res.meta.round == WORD_ROUND {
		if res.ticket != 0 && res.ticket == entry.active_ticket {
			entry.active_ticket = 0
			entry.active_round = 0
			deliver_word_scores(st, entry, gc, res)
		} else {
			st.model_results_ignored += 1
		}
		return
	}
	if res.meta.round == MIXED_ROUND {
		if entry.active_ticket == 0 || res.ticket != entry.active_ticket ||
		   entry.active_round != MIXED_ROUND || !entry.has_mixed_pending ||
		   entry.mixed_attempt_gen != res.meta.gen {
			st.model_results_ignored += 1
			return
		}
		entry.active_ticket = 0
		entry.active_round = 0
		set := entry.mixed_pending_set
		entry.mixed_pending_set = {}
		entry.has_mixed_pending = false
		defer engine.free_mixed_candidate_set(&set)

		req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
		req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
		req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))

		if res.delivery == .Scores && res.status == .Scores &&
		   res.job != nil && entry.sess.comp.reading > 0 &&
		   entry_in_calm_live_edit(entry) && entry.sess.comp.gen == res.meta.gen {
			sc := worker.result_scores(res)
			if len(sc) == set.count + 1 {
				dec := engine.decide_mixed_candidate(&entry.sess, &set, sc, req_left, req_right, req_ctx_range)
				if st.mixed_ab_capture {
					dec_no_kw := engine.decide_mixed_candidate(&entry.sess, &set, sc, req_left, req_right, req_ctx_range, use_keep_whole = false)
					dec_no_gd := engine.decide_mixed_candidate(&entry.sess, &set, sc, req_left, req_right, req_ctx_range, use_keep_whole = true, use_particle_guard = false)
					s_no_kw := set.cands[dec_no_kw.winner_idx].surface if (dec_no_kw.accept && dec_no_kw.winner_idx >= 0 && dec_no_kw.winner_idx < set.count) else set.jp_surface
					s_no_gd := set.cands[dec_no_gd.winner_idx].surface if (dec_no_gd.accept && dec_no_gd.winner_idx >= 0 && dec_no_gd.winner_idx < set.count) else set.jp_surface
					entry.mixed_ab_no_kw_len = u16(min(len(s_no_kw), len(entry.mixed_ab_no_kw_buf)))
					copy(entry.mixed_ab_no_kw_buf[:entry.mixed_ab_no_kw_len], transmute([]u8)s_no_kw[:entry.mixed_ab_no_kw_len])
					entry.mixed_ab_no_guard_len = u16(min(len(s_no_gd), len(entry.mixed_ab_no_guard_buf)))
					copy(entry.mixed_ab_no_guard_buf[:entry.mixed_ab_no_guard_len], transmute([]u8)s_no_gd[:entry.mixed_ab_no_guard_len])
					entry.mixed_ab_valid = true
				}
				// Record list-lead decision ONLY when a sub-span mixed candidate did NOT win
				// (otherwise setting whole-comp lead would displace the winning mixed segment at Space!).
				if !entry.sess.typed.prefix_trimmed && entry.sess.english.count >= 2 {
					tw := engine.typed_ascii_word(&entry.sess)
					sub_span_won := dec.accept && dec.winner_idx >= 0 && dec.winner_idx < set.count &&
						set.cands[dec.winner_idx].surface != tw
					if sub_span_won {
						engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, false, false)
						entry.kana_english_attempt_gen = res.meta.gen
					} else {
						for ci in 0 ..< set.count {
							if set.cands[ci].surface == tw {
								lead := engine.should_lead_kana_letters_list(sc[0], sc[ci + 1])
								engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead, false)
								entry.kana_english_attempt_gen = res.meta.gen
								break
							}
						}
					}
				}
				changed, aerr := engine.session_apply_mixed_decision(&entry.sess, &set, dec)
				if aerr == .None && changed {
					entry.calm.fallback_deadline_ns = 0
					entry.calm.fallback_gen = 0
					entry.calm.nonfinal_updated_gen = res.meta.gen
					if entry.calm.pause_applied_gen == res.meta.gen {
						aok, drew := calm_apply_post_pause_to_client(st, entry, gc, res.meta.gen)
						if entry.closed || !aok {
							return
						}
						if drew {
							entry.model_revisions += 1
							st.model_results_applied += 1
						}
					} else {
						calm_sync_entry_pause(st, entry)
					}
					entry.last_applied_gen = res.meta.gen
					engine.session_scrub_buffers(&entry.sess)
					if !entry.closed && entry.active_ticket == 0 && entry.calm.pause_applied_gen == res.meta.gen && entry.sess.comp.gen == res.meta.gen {
						_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
					}
					return
				}
			}
		} else {
			st.model_results_ignored += 1
		}
		entry.calm.fallback_deadline_ns = 0
		entry.calm.fallback_gen = 0
		calm_sync_entry_pause(st, entry)
		if !entry.closed && entry.active_ticket == 0 && entry.calm.pause_applied_gen == res.meta.gen && entry.sess.comp.gen == res.meta.gen {
			_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
		}
		return
	}
	if res.meta.round == ENGLISH_ROUND || res.meta.round == ENGLISH_BASE_ROUND {
		if entry.active_ticket == 0 || res.ticket != entry.active_ticket ||
		   (entry.active_round != ENGLISH_ROUND && entry.active_round != ENGLISH_BASE_ROUND) {
			st.model_results_ignored += 1
			return
		}
		entry.active_ticket = 0
		entry.active_round = 0

		params := effective_rank_params(st)
		prev_buf: [1024]u8
		prev_marked, has_prev := capture_real_marked(entry, prev_buf[:])
		en_word := engine.typed_ascii_word(&entry.sess)
		pair_surf := string(entry.english_req_pair_buf[:entry.english_req_pair_len])

		if res.meta.round == ENGLISH_ROUND {
			clear_entry_english_pending(entry)
			has_ascii := entry.english_req_has_ascii
			has_pair := entry.english_req_has_pair
			romaji_complete := entry.english_req_romaji_complete
			want_n := 1 + (1 if has_ascii else 0) + (1 if has_pair else 0)
			ascii_idx := 1 if has_ascii else -1
			pair_idx := (2 if has_ascii else 1) if has_pair else -1

			if entry.sess.comp.mode == .Choose {
				if res.delivery == .Scores && res.status == .Scores &&
				   res.job != nil && len(res.job.candidates) == want_n {
					sc := worker.result_scores(res)
					if len(sc) == want_n {
						lead_ascii := has_ascii && engine.should_lead_kana_letters_list(sc[0], sc[ascii_idx])
						lead_pair := has_pair && engine.should_prefer_kana_letters(sc[0], sc[pair_idx])
						if lead_ascii && lead_pair {
							if d_a, aok := engine.english_self_lm_diff(sc[0], sc[ascii_idx]); aok {
								if d_p, pok := engine.english_self_lm_diff(sc[0], sc[pair_idx]); pok {
									if d_p >= d_a { lead_ascii = false } else { lead_pair = false }
								}
							}
						}
						engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead_ascii, lead_pair)
						if (lead_ascii || lead_pair) && !entry.sess.choose_touched && !entry.sess.kana_list_reordered {
							if engine.session_reorder_kana_letters_first(&entry.sess) {
								buf: [4096]u8
								if text, valid := capture_real_marked(entry, buf[:]); valid {
									mstat, accepted, _ := set_client_marked_combined_ex(st, entry, gc, text)
									if entry.closed || entry.deferred_commit || entry.deferred_deactivate {
										return
									}
									if accepted && mstat != .Refused {
										_ = calm_sync_from_real(st, entry)
									}
									sync_panel_for_session(st, entry, gc, .Char)
									entry.model_revisions += 1
									st.model_results_applied += 1
									engine.session_scrub_buffers(&entry.sess)
								}
							}
						}
						return
					}
				}
				st.model_results_ignored += 1
				return
			}

			req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
			req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
			req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))
			prefer_en := false
			prefer_pair := false
			lead_ascii := false
			lead_pair := false

			if res.delivery == .Scores && res.status == .Scores &&
			   !entry.sess.english.visible &&
			   entry.sess.comp.mode == .Edit && entry.sess.comp.live && !entry.sess.comp.escaped && !entry.sess.comp.secure &&
			   res.job != nil && len(res.job.candidates) == want_n {
				sc := worker.result_scores(res)
				if len(sc) == want_n {
					if has_pair && len(pair_surf) > 0 && res.job.candidates[pair_idx] == pair_surf {
						prefer_pair = engine.should_prefer_kana_letters(sc[0], sc[pair_idx])
						lead_pair = prefer_pair
					}
					if has_ascii && len(en_word) > 0 && res.job.candidates[ascii_idx] == en_word {
						lead_ascii = engine.should_lead_kana_letters_list(sc[0], sc[ascii_idx])
						if !romaji_complete {
							// Kana mode OR Romaji incomplete-kana (`git`, `tmux`, `mp3`, `foo-bar`, `node.js`):
							// raw Self-LM margin d > 0.5 (also without context).
							prefer_en = engine.should_prefer_kana_letters(sc[0], sc[ascii_idx])
						} else {
							// Romaji complete-kana (`make`, `konbu`, `you`, `name`, `data`):
							// right context: d > 0; left-only: d - b > 0.5; no context: Japanese.
							has_left, has_right := engine.english_has_context(req_left, req_right, req_ctx_range)
							if has_right {
								prefer_en = engine.should_prefer_english(sc[0], sc[ascii_idx], req_left, req_right, req_ctx_range)
							} else if has_left {
								if _, d_ok := engine.english_self_lm_diff(sc[0], sc[ascii_idx]); d_ok {
									jp_surface := res.job.candidates[0]
									if base_diff, base_found := english_base_cache_lookup(st, jp_surface, en_word); base_found {
										prefer_en = engine.should_prefer_english(
											sc[0], sc[ascii_idx], req_left, req_right, req_ctx_range,
											has_base = true, base_diff = base_diff,
										)
									} else if len(jp_surface) > 0 && len(jp_surface) <= len(entry.english_pending_jp_buf) &&
									          len(en_word) <= len(entry.english_pending_en_buf) &&
									          len(res.job.reading) > 0 &&
									          publish_english_base_decision(
										          st, entry, res.meta.gen, res.job.reading, jp_surface, en_word,
										          req_ctx_range, entry.rank_deadline,
									          ) {
										entry.english_pending_valid = true
										entry.english_pending_gen = res.meta.gen
										entry.english_pending_jp_score = sc[0]
										entry.english_pending_en_score = sc[ascii_idx]
										copy(entry.english_pending_jp_buf[:len(jp_surface)], transmute([]u8)jp_surface)
										entry.english_pending_jp_len = u8(len(jp_surface))
										copy(entry.english_pending_en_buf[:len(en_word)], transmute([]u8)en_word)
										entry.english_pending_en_len = u16(len(en_word))
										entry.english_pending_has_pair = has_pair
										if has_pair {
											entry.english_pending_pair_sc = sc[pair_idx]
										}
										// Wait for ENGLISH_BASE_ROUND within the same deadline.
										return
									}
								}
							}
						}
					}
					if prefer_en && prefer_pair {
						if d_a, aok := engine.english_self_lm_diff(sc[0], sc[ascii_idx]); aok {
							if d_p, pok := engine.english_self_lm_diff(sc[0], sc[pair_idx]); pok {
								if d_p >= d_a { prefer_en = false } else { prefer_pair = false }
							}
						}
					}
					if lead_ascii && lead_pair {
						if d_a, aok := engine.english_self_lm_diff(sc[0], sc[ascii_idx]); aok {
							if d_p, pok := engine.english_self_lm_diff(sc[0], sc[pair_idx]); pok {
								if d_p >= d_a { lead_ascii = false } else { lead_pair = false }
							}
						}
					}
					engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead_ascii, lead_pair)
				}
			}
			finish_english_decision(
				st, entry, gc, res, prefer_en, prefer_pair, en_word, pair_surf,
				params, req_left, req_right, req_ctx_range, prev_marked, has_prev,
			)
			return
		}

		// ENGLISH_BASE_ROUND result: resolve the pending left-only Romaji complete-kana decision using `b`.
		p_valid := entry.english_pending_valid
		p_gen := entry.english_pending_gen
		p_jp_sc := entry.english_pending_jp_score
		p_en_sc := entry.english_pending_en_score
		p_jp_buf := entry.english_pending_jp_buf
		p_jp_len := entry.english_pending_jp_len
		p_en_buf := entry.english_pending_en_buf
		p_en_len := entry.english_pending_en_len
		p_has_pair := entry.english_pending_has_pair
		p_pair_sc := entry.english_pending_pair_sc
		clear_entry_english_pending(entry)

		cur_left := entry.ctx_left if (st.use_context && entry.has_context) else ""
		cur_right := entry.ctx_right if (st.use_context && entry.has_context) else ""
		cur_cr := entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range)
		p_jp := string(p_jp_buf[:p_jp_len])
		p_en := string(p_en_buf[:p_en_len])

		// If Space opened Choose while ENGLISH_BASE_ROUND was in flight, still cache `b` if valid
		// and apply the 95% list-leader decision once while the list remains untouched.
		if entry.sess.comp.mode == .Choose {
			if p_valid && p_gen == res.meta.gen && !entry.sess.comp.secure {
				if res.delivery == .Scores && res.status == .Scores &&
				   res.job != nil && len(res.job.candidates) == 2 &&
				   res.job.candidates[0] == p_jp && res.job.candidates[1] == p_en {
					sc := worker.result_scores(res)
					if len(sc) == 2 {
						if base_diff, base_ok := engine.english_self_lm_diff(sc[0], sc[1]); base_ok {
							english_base_cache_store(st, p_jp, p_en, base_diff)
						}
					}
				}
				lead_ascii := len(en_word) > 0 && p_en == en_word &&
					engine.should_lead_kana_letters_list(p_jp_sc, p_en_sc)
				lead_pair := p_has_pair && len(pair_surf) > 0 &&
					engine.should_prefer_kana_letters(p_jp_sc, p_pair_sc)
				if lead_ascii && lead_pair {
					if d_a, aok := engine.english_self_lm_diff(p_jp_sc, p_en_sc); aok {
						if d_p, pok := engine.english_self_lm_diff(p_jp_sc, p_pair_sc); pok {
							if d_p >= d_a { lead_ascii = false } else { lead_pair = false }
						}
					}
				}
				engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead_ascii, lead_pair)
				if (lead_ascii || lead_pair) && !entry.sess.choose_touched && !entry.sess.kana_list_reordered {
					if engine.session_reorder_kana_letters_first(&entry.sess) {
						buf: [4096]u8
						if text, valid := capture_real_marked(entry, buf[:]); valid {
							mstat, accepted, _ := set_client_marked_combined_ex(st, entry, gc, text)
							if entry.closed || entry.deferred_commit || entry.deferred_deactivate {
								return
							}
							if accepted && mstat != .Refused {
								_ = calm_sync_from_real(st, entry)
							}
							sync_panel_for_session(st, entry, gc, .Char)
							entry.model_revisions += 1
							st.model_results_applied += 1
							engine.session_scrub_buffers(&entry.sess)
						}
					}
				}
				return
			}
			st.model_results_ignored += 1
			return
		}

		prefer_en := false
		prefer_pair := false
		if p_valid && p_gen == res.meta.gen &&
		   res.delivery == .Scores && res.status == .Scores &&
		   !entry.sess.english.visible &&
		   entry.sess.comp.mode == .Edit && entry.sess.comp.live && !entry.sess.comp.escaped && !entry.sess.comp.secure &&
		   res.job != nil && len(res.job.candidates) == 2 &&
		   len(en_word) > 0 && p_en == en_word &&
		   res.job.candidates[0] == p_jp && res.job.candidates[1] == p_en {
			sc := worker.result_scores(res)
			if len(sc) == 2 {
				if base_diff, base_ok := engine.english_self_lm_diff(sc[0], sc[1]); base_ok {
					english_base_cache_store(st, p_jp, p_en, base_diff)
					prefer_en = engine.should_prefer_english(
						p_jp_sc, p_en_sc, cur_left, cur_right, cur_cr,
						has_base = true, base_diff = base_diff,
					)
				}
			}
			lead_ascii := engine.should_lead_kana_letters_list(p_jp_sc, p_en_sc)
			lead_pair := false
			if p_has_pair && len(pair_surf) > 0 {
				prefer_pair = engine.should_prefer_kana_letters(p_jp_sc, p_pair_sc)
				lead_pair = prefer_pair
				if prefer_en && prefer_pair {
					if d_a, aok := engine.english_self_lm_diff(p_jp_sc, p_en_sc); aok {
						if d_p, pok := engine.english_self_lm_diff(p_jp_sc, p_pair_sc); pok {
							if d_p >= d_a { prefer_en = false } else { prefer_pair = false }
						}
					}
				}
				if lead_ascii && lead_pair {
					if d_a, aok := engine.english_self_lm_diff(p_jp_sc, p_en_sc); aok {
						if d_p, pok := engine.english_self_lm_diff(p_jp_sc, p_pair_sc); pok {
							if d_p >= d_a { lead_ascii = false } else { lead_pair = false }
						}
					}
				}
			}
			engine.session_set_kana_list_decision(&entry.sess, res.meta.gen, lead_ascii, lead_pair)
		}
		finish_english_decision(
			st, entry, gc, res, prefer_en, prefer_pair, en_word, pair_surf,
			params, cur_left, cur_right, cur_cr, prev_marked, has_prev,
		)
		return
	}
	if (res.meta.round != 1 && res.meta.round != 2) || res.meta.round != entry.active_round {
		st.model_results_ignored += 1
		return
	}
	entry.active_ticket = 0
	entry.active_round = 0

	params := effective_rank_params(st)
	req_left := res.job.left if res.job != nil else (entry.ctx_left if (st.use_context && entry.has_context) else "")
	req_right := res.job.right if res.job != nil else (entry.ctx_right if (st.use_context && entry.has_context) else "")
	req_ctx_range := res.job.context_range if res.job != nil else (entry.ctx_range if entry.has_context else model.resolve_context_range(st.context_range))
	eff_params := engine.effective_rank_params(params, req_left, req_right, req_ctx_range)
	prev_buf: [1024]u8
	prev_marked, has_prev := capture_real_marked(entry, prev_buf[:])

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
			if !entry.closed && entry.active_ticket == 0 && entry.sess.comp.gen == res.meta.gen &&
			   entry.calm.pause_applied_gen == res.meta.gen && entry_needs_pause_predict(st, entry) {
				_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
			}
		}
		return
	}

	// Round 1 result.
	clear_entry_round2_cands(st, entry)
	if res.delivery != .Scores || res.status != .Scores {
		entry.last_failed_gen = res.meta.gen
		_, _ = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		st.model_results_ignored += 1
		if !entry.closed && entry.active_ticket == 0 && entry.sess.comp.mode == .Choose &&
		   !entry.sess.choose_touched && !entry.sess.kana_list_reordered &&
		   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != res.meta.gen) {
			_ = publish_pause_english_decision(st, entry, res.meta.gen, for_choose = true)
		} else if entry_in_calm_live_edit(entry) {
			_, _ = calm_apply_nonfinal_to_client(st, entry, gc, res.meta.gen, is_fallback = true)
		}
		return
	}

	scores := worker.result_scores(res)
	lp1: [model.MAX_CANDIDATES]i32
	qn1, qok1 := engine.quantize_scores(scores, lp1[:])
	if !qok1 || qn1 == 0 {
		_, _ = engine.session_scores(&entry.sess, res.meta.gen, false, false, nil, nil, params, req_left, req_right, req_ctx_range)
		st.model_results_ignored += 1
		if !entry.closed && entry.active_ticket == 0 && entry.sess.comp.mode == .Choose &&
		   !entry.sess.choose_touched && !entry.sess.kana_list_reordered &&
		   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != res.meta.gen) {
			_ = publish_pause_english_decision(st, entry, res.meta.gen, for_choose = true)
		} else if entry_in_calm_live_edit(entry) {
			_, _ = calm_apply_nonfinal_to_client(st, entry, gc, res.meta.gen, is_fallback = true)
		}
		return
	}

	cands := engine.session_candidates(&entry.sess)
	rd := engine.session_reading(&entry.sess)

	// Deliver any reading-verified, scored generated candidates through `core/compose.add_generated`
	// BEFORE `session_scores` finalizes (or holds) the generation, matching `engine/model_rank.odin`.
	gen_cands := worker.result_generated(res)
	gen_scores := worker.result_generated_scores(res)
	gen_reading_ok := len(rd) > 0 && (res.job == nil || res.job.reading == rd)
	if gen_reading_ok && len(gen_cands) > 0 && len(gen_scores) == len(gen_cands) {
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
							model_rd_buf2: [engine.MAX_MIXED_SURF_BYTES]u8
							model_rd2 := engine.session_model_reading(&entry.sess, model_rd_buf2[:])
							if len(model_rd2) == 0 {
								model_rd2 = rd
							}
							req2, rok2 := engine.build_request(left, right, model_rd2, pref_res.candidates, entry.rank_deadline, surf2[:], req_ctx_range, model.COMPOSITION_RESERVE_TOKENS)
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
									entry.active_round = 2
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
		// Point 6: if Space was pressed while Round 1 was in flight, launch Choose ENGLISH_ROUND
		// now; otherwise if the calm pause already elapsed while Round 1 was in flight, launch
		// the live-pause English/symbol/pair judgement ONCE now.
		if !entry.closed && entry.active_ticket == 0 {
			if entry.sess.comp.mode == .Choose && !entry.sess.choose_touched &&
			   !entry.sess.kana_list_reordered &&
			   (!entry.sess.kana_list_decided || entry.sess.kana_list_gen != res.meta.gen) {
				_ = publish_pause_english_decision(st, entry, res.meta.gen, for_choose = true)
			} else if entry_in_calm_live_edit(entry) && entry.calm.pause_applied_gen == res.meta.gen {
				if !publish_pause_english_decision(st, entry, res.meta.gen, for_choose = false) &&
				   !entry.closed && entry.active_ticket == 0 && entry.sess.comp.gen == res.meta.gen {
					_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
				}
			} else if entry_needs_pause_predict(st, entry) && entry.calm.pause_applied_gen == res.meta.gen &&
			          !entry.closed && entry.active_ticket == 0 && entry.sess.comp.gen == res.meta.gen {
				_ = publish_pause_prediction(st, entry, gc, res.meta.gen)
			}
		}
	}
}

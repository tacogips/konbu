#+build darwin
package imk

import "base:runtime"
import "core:c"
import "core:sync"
import "core:time"
import "konbu:engine"

// Asynchronous, non-reentrant English word-splitting host backed by macOS NSSpellChecker
// (or an injected `engine.Spell_Checker` in tests so unit tests never touch the system checker).
//
// Rules enforced:
// - Zero work on a key press.
// - Prefetches split-eligible English words during the calm pause on a dedicated serial
//   background queue (`konbu_spell_dispatch_bg`), cached in memory per composition (bounded LRU).
// - On Space opening `.Choose`: checks cache first (0 ms); if uncached, waits at most 30 ms
//   on a condition variable WITHOUT re-entering the run loop.
// - If the spell checker takes > 30 ms, Space opens immediately; when the background answer
//   arrives later on the main queue, it is inserted into the open list WITHOUT moving the
//   focused row.
// - Never runs in secure fields, never learns/ignores words, never logs typed text.

SPELL_SPACE_WAIT_MS :: 30
SPELL_CACHE_CAP     :: 64
SPELL_MAX_TARGETS   :: 4
SPELL_INFLIGHT_CAP  :: 16

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_client_free :: proc(ptr: rawptr) ---
	konbu_spell_dispatch_bg :: proc(fn: proc "c" (ctx: rawptr), ctx: rawptr) ---
	konbu_dispatch_main_f :: proc(fn: proc "c" (ctx: rawptr), ctx: rawptr) ---
	konbu_spell_check_english :: proc(utf8: [^]u8, n: c.size_t, out_known: ^bool) -> bool ---
	konbu_spell_guesses_english :: proc(
		utf8: [^]u8,
		n: c.size_t,
		out_guesses: [^][^]u8,
		out_lens: [^]c.size_t,
		max_guesses: c.size_t,
		out_count: ^c.size_t,
	) -> bool ---
}

@(private = "file")
darwin_spell_check_word :: proc(ctx: rawptr, word: string) -> (known: bool, ok: bool) {
	_ = ctx
	if len(word) == 0 {
		return false, false
	}
	k := false
	if !konbu_spell_check_english(raw_data(word), c.size_t(len(word)), &k) {
		return false, false
	}
	return k, true
}

@(private = "file")
darwin_spell_guesses :: proc(
	ctx: rawptr,
	word: string,
	out_bufs: [][]u8,
	out_lens: []int,
) -> (count: int, ok: bool) {
	_ = ctx
	if len(word) == 0 || len(out_bufs) == 0 || len(out_lens) == 0 {
		return 0, false
	}
	cap_n := min(len(out_bufs), min(len(out_lens), engine.ENGLISH_SPLIT_MAX_GUESSES))
	raw_ptrs: [engine.ENGLISH_SPLIT_MAX_GUESSES][^]u8
	raw_lens: [engine.ENGLISH_SPLIT_MAX_GUESSES]c.size_t
	raw_cnt: c.size_t = 0
	if !konbu_spell_guesses_english(
		raw_data(word),
		c.size_t(len(word)),
		raw_data(raw_ptrs[:]),
		raw_data(raw_lens[:]),
		c.size_t(cap_n),
		&raw_cnt,
	) {
		return 0, false
	}
	out_n := 0
	for i in 0 ..< int(raw_cnt) {
		p := raw_ptrs[i]
		l := int(raw_lens[i])
		if p != nil {
			if l > 0 && l <= len(out_bufs[out_n]) {
				copy(out_bufs[out_n][:l], p[:l])
				out_lens[out_n] = l
				out_n += 1
			}
			konbu_client_free(p)
		}
	}
	return out_n, true
}

darwin_system_spell_checker :: proc "contextless" () -> engine.Spell_Checker {
	return engine.Spell_Checker{
		check_word      = darwin_spell_check_word,
		guesses         = darwin_spell_guesses,
		max_check_calls = engine.ENGLISH_SPLIT_MAX_CHECK_CALLS,
	}
}

@(private = "file")
Spell_Cache_Entry :: struct {
	occupied: bool,
	word_buf: [engine.ENGLISH_SPLIT_MAX_LEN]u8,
	word_len: u8,
	res:      engine.English_Split_Result,
	lru_seq:  u64,
}

@(private = "file")
Spell_Inflight :: struct {
	active:     bool,
	word_buf:   [engine.ENGLISH_SPLIT_MAX_LEN]u8,
	word_len:   u8,
	notify_id:  Session_ID,
	notify_gen: u32,
}

@(private = "package")
Spell_Host :: struct {
	allocator:       runtime.Allocator,
	mu:              sync.Mutex,
	cond:            sync.Cond,
	refs:            u32,
	destroyed:       bool,
	st:              ^Session_Table,
	use_system:      bool,
	has_custom:      bool,
	custom_checker:  engine.Spell_Checker,
	space_wait_ms:   int,
	cache:           [SPELL_CACHE_CAP]Spell_Cache_Entry,
	lru_seq:         u64,
	inflight:        [SPELL_INFLIGHT_CAP]Spell_Inflight,
	bg_jobs_started: u64,
	late_applied:    u64,
	cache_hits:      u64,
	timeouts:        u64,
}

@(private = "file")
Spell_Bg_Job :: struct {
	host:     ^Spell_Host,
	word_buf: [engine.ENGLISH_SPLIT_MAX_LEN]u8,
	word_len: u8,
}

@(private = "file")
Spell_Late_Msg :: struct {
	host:       ^Spell_Host,
	session_id: Session_ID,
	gen:        u32,
	res:        engine.English_Split_Result,
}

@(private = "file")
spell_host_retain :: proc(h: ^Spell_Host) -> ^Spell_Host {
	if h == nil do return nil
	sync.atomic_add_explicit(&h.refs, 1, .Acq_Rel)
	return h
}

@(private = "file")
spell_host_release :: proc(h: ^Spell_Host) {
	if h == nil do return
	prev := sync.atomic_sub_explicit(&h.refs, 1, .Acq_Rel)
	if prev == 1 {
		alloc := h.allocator
		free(h, alloc)
	}
}

@(private = "file")
ensure_spell_host :: proc(st: ^Session_Table) -> ^Spell_Host {
	if st == nil || !st.initialized {
		return nil
	}
	if st.spell_host != nil {
		return st.spell_host
	}
	h, err := new(Spell_Host, st.allocator)
	if err != .None {
		return nil
	}
	h.allocator = st.allocator
	sync.atomic_store_explicit(&h.refs, 1, .Release)
	h.st = st
	h.space_wait_ms = SPELL_SPACE_WAIT_MS
	st.spell_host = h
	return h
}

// Enable the real macOS NSSpellChecker backend on `st` (production IMK server / eval only;
// unit tests inject a deterministic provider via `session_table_set_spell_checker`).
session_table_enable_system_spell_checker :: proc(st: ^Session_Table) -> bool {
	h := ensure_spell_host(st)
	if h == nil do return false
	sync.mutex_lock(&h.mu)
	h.use_system = true
	sync.mutex_unlock(&h.mu)
	return true
}

// Inject a test spell checker provider on `st` (disables macOS NSSpellChecker calls and clears cache).
session_table_set_spell_checker :: proc(st: ^Session_Table, checker: engine.Spell_Checker, space_wait_ms := SPELL_SPACE_WAIT_MS) -> bool {
	h := ensure_spell_host(st)
	if h == nil do return false
	sync.mutex_lock(&h.mu)
	h.custom_checker = checker
	h.has_custom = checker.check_word != nil
	h.use_system = false
	h.space_wait_ms = space_wait_ms if space_wait_ms >= 0 else SPELL_SPACE_WAIT_MS
	h.cache = {}
	h.lru_seq = 0
	sync.mutex_unlock(&h.mu)
	return true
}

// Clear in-memory spell cache (called on secure input / privacy clear).
spell_host_clear_cache :: proc(st: ^Session_Table) {
	if st == nil || st.spell_host == nil {
		return
	}
	h := st.spell_host
	sync.mutex_lock(&h.mu)
	h.cache = {}
	h.lru_seq = 0
	sync.mutex_unlock(&h.mu)
}

@(private = "package")
destroy_table_spell_host :: proc(st: ^Session_Table) {
	if st == nil || st.spell_host == nil {
		return
	}
	h := st.spell_host
	st.spell_host = nil
	sync.mutex_lock(&h.mu)
	h.destroyed = true
	h.st = nil
	h.cache = {}
	sync.cond_broadcast(&h.cond)
	sync.mutex_unlock(&h.mu)
	spell_host_release(h)
}

@(private = "file")
spell_cache_find_locked :: proc(h: ^Spell_Host, word: string) -> (engine.English_Split_Result, bool) {
	for &e in h.cache {
		if e.occupied && int(e.word_len) == len(word) && string(e.word_buf[:e.word_len]) == word {
			h.lru_seq += 1
			e.lru_seq = h.lru_seq
			return e.res, true
		}
	}
	return {}, false
}

@(private = "file")
spell_cache_put_locked :: proc(h: ^Spell_Host, word: string, res: engine.English_Split_Result) {
	if len(word) == 0 || len(word) > engine.ENGLISH_SPLIT_MAX_LEN {
		return
	}
	empty_slot := -1
	lru_slot := 0
	min_lru := max(u64)
	for &e, i in h.cache {
		if e.occupied && int(e.word_len) == len(word) && string(e.word_buf[:e.word_len]) == word {
			h.lru_seq += 1
			e.res = res
			e.lru_seq = h.lru_seq
			return
		}
		if !e.occupied {
			if empty_slot < 0 {
				empty_slot = i
			}
		} else if e.lru_seq < min_lru {
			min_lru = e.lru_seq
			lru_slot = i
		}
	}
	victim := empty_slot if empty_slot >= 0 else lru_slot
	h.lru_seq += 1
	e := &h.cache[victim]
	e^ = Spell_Cache_Entry{
		occupied = true,
		res      = res,
		lru_seq  = h.lru_seq,
	}
	e.word_len = u8(copy(e.word_buf[:], transmute([]u8)word))
}

@(private = "file")
spell_apply_late_on_main :: proc "c" (raw_ctx: rawptr) {
	context = runtime.default_context()
	msg := (^Spell_Late_Msg)(raw_ctx)
	if msg == nil do return
	h := msg.host
	alloc := h.allocator if h != nil else context.allocator
	sid := msg.session_id
	gen := msg.gen
	res := msg.res
	free(msg, alloc)
	if h == nil do return
	defer spell_host_release(h)

	sync.mutex_lock(&h.mu)
	dead := h.destroyed
	st := h.st
	sync.mutex_unlock(&h.mu)

	if dead || st == nil || !st.initialized || res.count <= 0 {
		return
	}
	entry, found := session_table_lookup(st, sid)
	if !found || !entry.active || !entry.has_sess || entry.closed || entry.in_flight > 0 {
		return
	}
	if entry.sess.comp.mode != .Choose || entry.sess.comp.secure || entry.sess.comp.gen != gen {
		return
	}
	changed, _ := engine.session_apply_english_splits(&entry.sess, &res, allow_reorder = false)
	if !changed {
		return
	}
	sync.mutex_lock(&h.mu)
	h.late_applied += 1
	sync.mutex_unlock(&h.mu)

	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	if client == nil {
		return
	}
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	if entry.closed || entry.sess.comp.mode != .Choose || entry.sess.comp.gen != gen {
		return
	}
	sync_panel_for_session(st, entry, gc, .Char)
}

@(private = "file")
spell_bg_worker :: proc "c" (raw_ctx: rawptr) {
	context = runtime.default_context()
	job := (^Spell_Bg_Job)(raw_ctx)
	if job == nil do return
	h := job.host
	alloc := h.allocator if h != nil else context.allocator
	word_buf := job.word_buf
	word_len := job.word_len
	free(job, alloc)
	if h == nil do return

	word := string(word_buf[:word_len])

	sync.mutex_lock(&h.mu)
	dead := h.destroyed
	has_custom := h.has_custom
	custom := h.custom_checker
	use_sys := h.use_system
	sync.mutex_unlock(&h.mu)

	if dead {
		spell_host_release(h)
		return
	}

	checker: engine.Spell_Checker
	have_checker := false
	if has_custom {
		checker = custom
		have_checker = true
	} else if use_sys {
		checker = darwin_system_spell_checker()
		have_checker = true
	}

	res := engine.split_english_word(word, &checker) if have_checker else engine.English_Split_Result{}

	notify_id := Session_ID(0)
	notify_gen := u32(0)

	sync.mutex_lock(&h.mu)
	if !h.destroyed {
		if res.checker_ok {
			spell_cache_put_locked(h, word, res)
		}
		for &inf in h.inflight {
			if inf.active && int(inf.word_len) == len(word) && string(inf.word_buf[:inf.word_len]) == word {
				notify_id = inf.notify_id
				notify_gen = inf.notify_gen
				inf = {}
				break
			}
		}
	}
	dead_after := h.destroyed
	sync.cond_broadcast(&h.cond)
	sync.mutex_unlock(&h.mu)

	if !dead_after && notify_id != 0 && res.count > 0 {
		msg, merr := new(Spell_Late_Msg, alloc)
		if merr == .None {
			msg^ = Spell_Late_Msg{
				host       = h, // transfer our ref
				session_id = notify_id,
				gen        = notify_gen,
				res        = res,
			}
			konbu_dispatch_main_f(spell_apply_late_on_main, msg)
			return
		}
	}
	spell_host_release(h)
}

@(private = "file")
spell_enqueue_locked :: proc(
	h: ^Spell_Host,
	word: string,
	notify_id: Session_ID,
	notify_gen: u32,
) -> (already_or_started: bool) {
	if len(word) == 0 || len(word) > engine.ENGLISH_SPLIT_MAX_LEN || h.destroyed {
		return false
	}
	if !h.has_custom && !h.use_system {
		return false
	}
	for &inf in h.inflight {
		if inf.active && int(inf.word_len) == len(word) && string(inf.word_buf[:inf.word_len]) == word {
			if notify_id != 0 {
				inf.notify_id = notify_id
				inf.notify_gen = notify_gen
			}
			return true
		}
	}
	slot := -1
	for &inf, i in h.inflight {
		if !inf.active {
			slot = i
			break
		}
	}
	if slot < 0 {
		return false
	}
	job, jerr := new(Spell_Bg_Job, h.allocator)
	if jerr != .None {
		return false
	}
	job^ = Spell_Bg_Job{
		host = spell_host_retain(h),
	}
	job.word_len = u8(copy(job.word_buf[:], transmute([]u8)word))
	h.inflight[slot] = Spell_Inflight{
		active     = true,
		word_buf   = job.word_buf,
		word_len   = job.word_len,
		notify_id  = notify_id,
		notify_gen = notify_gen,
	}
	h.bg_jobs_started += 1
	konbu_spell_dispatch_bg(spell_bg_worker, job)
	return true
}

// Prefetch English splits ahead of time during the calm pause (strictly off the key path,
// never in secure fields). Returns immediately without blocking.
@(private = "package")
spell_host_prefetch_for_entry :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || st.spell_host == nil || entry == nil || entry.closed || !entry.has_sess {
		return
	}
	if entry.sess.comp.secure || entry.sess.comp.reading == 0 {
		return
	}
	h := st.spell_host
	bufs: [SPELL_MAX_TARGETS][engine.ENGLISH_SPLIT_MAX_LEN]u8
	lens: [SPELL_MAX_TARGETS]int
	n := engine.session_collect_split_targets(&entry.sess, bufs[:], lens[:])
	if n == 0 {
		return
	}
	sync.mutex_lock(&h.mu)
	if !h.destroyed && (h.has_custom || h.use_system) {
		for i in 0 ..< n {
			w := string(bufs[i][:lens[i]])
			if _, cached := spell_cache_find_locked(h, w); cached {
				continue
			}
			_ = spell_enqueue_locked(h, w, 0, 0)
		}
	}
	sync.mutex_unlock(&h.mu)
}

// Look up English splits when Space opens `.Choose` (or moves focus to another segment):
// - Cache hits apply immediately in < 0.01 ms.
// - Cache misses wait on `h.cond` for AT MOST `h.space_wait_ms` (30 ms) total across all
//   targets WITHOUT re-entering the run loop.
// - Any lookup still running after 30 ms keeps its `(session_id, gen)` tag so late results
//   are added on the main queue without moving the focused row.
@(private = "package")
spell_host_apply_for_choose :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
) -> (any_changed: bool, preview_changed: bool) {
	if st == nil || st.spell_host == nil || entry == nil || entry.closed || !entry.has_sess {
		return false, false
	}
	if entry.sess.comp.mode != .Choose || entry.sess.comp.secure {
		return false, false
	}
	h := st.spell_host
	bufs: [SPELL_MAX_TARGETS][engine.ENGLISH_SPLIT_MAX_LEN]u8
	lens: [SPELL_MAX_TARGETS]int
	n := engine.session_collect_split_targets(&entry.sess, bufs[:], lens[:])
	if n == 0 {
		return false, false
	}

	results: [SPELL_MAX_TARGETS]engine.English_Split_Result
	ready: [SPELL_MAX_TARGETS]bool
	need_wait := false

	sync.mutex_lock(&h.mu)
	if !h.destroyed && (h.has_custom || h.use_system) {
		for i in 0 ..< n {
			w := string(bufs[i][:lens[i]])
			if r, cached := spell_cache_find_locked(h, w); cached {
				results[i] = r
				ready[i] = true
				h.cache_hits += 1
			} else {
				if spell_enqueue_locked(h, w, entry.id, entry.sess.comp.gen) {
					need_wait = true
				}
			}
		}
		if need_wait && h.space_wait_ms > 0 {
			deadline := time.tick_add(time.tick_now(), time.Duration(h.space_wait_ms) * time.Millisecond)
			for {
				all_done := true
				for i in 0 ..< n {
					if ready[i] {
						continue
					}
					w := string(bufs[i][:lens[i]])
					if r, cached := spell_cache_find_locked(h, w); cached {
						results[i] = r
						ready[i] = true
					} else {
						// Check if still in-flight (if not in-flight and not cached, checker failed).
						still_running := false
						for &inf in h.inflight {
							if inf.active && int(inf.word_len) == len(w) && string(inf.word_buf[:inf.word_len]) == w {
								still_running = true
								break
							}
						}
						if still_running {
							all_done = false
						}
					}
				}
				if all_done || h.destroyed {
					break
				}
				rem := time.tick_diff(time.tick_now(), deadline)
				if rem <= 0 {
					h.timeouts += 1
					break
				}
				_ = sync.cond_wait_with_timeout(&h.cond, &h.mu, rem)
			}
			// Clear notify tags for any targets we already received synchronously so late callback won't re-post.
			for i in 0 ..< n {
				if !ready[i] do continue
				w := string(bufs[i][:lens[i]])
				for &inf in h.inflight {
					if inf.active && int(inf.word_len) == len(w) && string(inf.word_buf[:inf.word_len]) == w {
						inf.notify_id = 0
						inf.notify_gen = 0
					}
				}
			}
		}
	}
	sync.mutex_unlock(&h.mu)

	for i in 0 ..< n {
		if !ready[i] || results[i].count <= 0 {
			continue
		}
		ch, pch := engine.session_apply_english_splits(&entry.sess, &results[i], allow_reorder = true)
		if ch {
			any_changed = true
		}
		if pch {
			preview_changed = true
		}
	}
	return any_changed, preview_changed
}

package imk

import "base:runtime"
import "core:strings"
import "konbu:core/kana"
import "konbu:engine"

// Single named constant for the typing-pause delay before converting the unfinished
// last segment (and English preview) in live conversion (design 7.2).
CALM_PAUSE_MS :: i64(120)

// Short wait limit for a Ready model result before falling back to a single dictionary
// update of the segments before the last one.
CALM_MODEL_FALLBACK_MS :: i64(80)

// One displayed span in the calm live presentation tiling [0, comp.reading).
// `converted == true` marks a span whose surface differs from its raw kana reading
// and must not fall back to kana when further keys are appended.
Calm_Seg :: struct {
	start:     u16,
	end:       u16,
	surface:   string,
	converted: bool,
}

// Per-session calm presentation state (main thread only, owned by Session_Entry).
// The real conversion always lives in `entry.sess` (`display_segs`, `english`, `settled_segs`);
// `Calm_State` tracks only what is currently shown in live Edit and its pending timers.
Calm_State :: struct {
	segs:                   [dynamic]Calm_Seg,
	shown_english:          bool,
	nonfinal_updated_gen:   u32,
	pause_applied_gen:      u32,
	last_key_ns:            i64,
	fallback_deadline_ns:   i64,
	fallback_gen:           u32,
	pause_deadline_ns:      i64,
	pause_gen:              u32,
	in_pause_update:        bool,
	pause_updates_drawn:    u64,
	fallback_updates_drawn: u64,
}

@(private = "package")
effective_calm_pause_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.calm_pause_ns > 0 {
		return st.calm_pause_ns
	}
	return CALM_PAUSE_MS * 1_000_000
}

@(private = "package")
effective_calm_fallback_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.calm_fallback_ns > 0 {
		return st.calm_fallback_ns
	}
	return CALM_MODEL_FALLBACK_MS * 1_000_000
}

@(private = "package")
free_calm_segs :: proc(list: ^[dynamic]Calm_Seg, allocator: runtime.Allocator) {
	if list == nil {
		return
	}
	for &sg in list^ {
		if len(sg.surface) > 0 {
			delete(sg.surface, allocator)
		}
		sg = {}
	}
	clear(list)
}

@(private = "package")
calm_destroy :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	alloc := st.allocator if st != nil else context.allocator
	free_calm_segs(&entry.calm.segs, alloc)
	delete(entry.calm.segs)
	entry.calm = {}
}

@(private = "package")
calm_cancel_timers :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0
	entry.calm.pause_deadline_ns = 0
	entry.calm.pause_gen = 0
}

@(private = "package")
calm_clear :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	alloc := st.allocator if st != nil else context.allocator
	free_calm_segs(&entry.calm.segs, alloc)
	entry.calm.shown_english = false
	entry.calm.nonfinal_updated_gen = 0
	entry.calm.pause_applied_gen = 0
	entry.calm.last_key_ns = 0
	calm_cancel_timers(entry)
}

@(private = "package")
entry_in_calm_live_edit :: proc(entry: ^Session_Entry) -> bool {
	if entry == nil || entry.closed || !entry.has_sess {
		return false
	}
	s := &entry.sess
	return s.comp.mode == .Edit &&
		s.comp.live &&
		!s.comp.escaped &&
		!s.comp.secure &&
		s.comp.pending_insert == 0
}

@(private = "file")
session_reading_slice :: proc(s: ^engine.Session, start: u16, end: u16) -> string {
	if s == nil || start >= end || end > s.comp.reading {
		return ""
	}
	b0 := int(s.rune_offs[start])
	b1 := int(s.rune_offs[end])
	if b0 < 0 || b1 < b0 || b1 > s.reading_bytes {
		return ""
	}
	return string(s.reading_buf[b0:b1])
}

// Render a Calm_Seg slice plus current pending romaji (or English word if `shown_en`) into `buf`.
@(private = "package")
calm_render_segs :: proc(
	s: ^engine.Session,
	segs: []Calm_Seg,
	shown_en: bool,
	buf: []u8,
) -> (string, bool) {
	if s == nil {
		return "", false
	}
	if shown_en {
		w := engine.english_word(s)
		if len(w) > len(buf) {
			return "", false
		}
		if len(w) > 0 {
			copy(buf[:len(w)], transmute([]u8)w)
		}
		return string(buf[:len(w)]), true
	}
	pos := 0
	for sg in segs {
		if pos + len(sg.surface) > len(buf) {
			return "", false
		}
		if len(sg.surface) > 0 {
			copy(buf[pos:pos + len(sg.surface)], transmute([]u8)sg.surface)
			pos += len(sg.surface)
		}
	}
	plen := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if plen > 0 {
		if pos + plen > len(buf) {
			return "", false
		}
		copy(buf[pos:pos + plen], s.kana_state.pending[:plen])
		pos += plen
	}
	return string(buf[:pos]), true
}

@(private = "package")
calm_render_current :: proc(entry: ^Session_Entry, buf: []u8) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	return calm_render_segs(&entry.sess, entry.calm.segs[:], entry.calm.shown_english, buf)
}

@(private = "package")
calm_segs_tile_reading :: proc(s: ^engine.Session, segs: []Calm_Seg) -> bool {
	if s == nil {
		return false
	}
	if s.comp.reading == 0 {
		return len(segs) == 0
	}
	pos: u16 = 0
	for sg in segs {
		if sg.start != pos || sg.start >= sg.end || sg.end > s.comp.reading {
			return false
		}
		pos = sg.end
	}
	return pos == s.comp.reading
}

// Synchronize `entry.calm` to match `entry.sess`'s real conversion (`display_segs` + `english.visible`).
@(private = "package")
calm_sync_from_real :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || entry == nil || !entry.has_sess {
		return false
	}
	s := &entry.sess
	if s.comp.reading == 0 {
		free_calm_segs(&entry.calm.segs, st.allocator)
		entry.calm.shown_english = false
		return true
	}
	next, derr := make([dynamic]Calm_Seg, 0, max(len(s.display_segs), 1), st.allocator)
	if derr != .None {
		return false
	}
	published := false
	defer if !published {
		free_calm_segs(&next, st.allocator)
		delete(next)
	}
	for sg in s.display_segs {
		sc, serr := strings.clone(sg.surface, st.allocator)
		if serr != .None {
			return false
		}
		conv := sg.surface != sg.reading
		if _, aerr := append(&next, Calm_Seg{
			start     = sg.start,
			end       = sg.end,
			surface   = sc,
			converted = conv,
		}); aerr != .None {
			delete(sc, st.allocator)
			return false
		}
	}
	free_calm_segs(&entry.calm.segs, st.allocator)
	delete(entry.calm.segs)
	entry.calm.segs = next
	entry.calm.shown_english = s.english.visible
	published = true
	return true
}

// Initialize `entry.calm` to a single raw-kana span covering [0, s.comp.reading).
@(private = "package")
calm_init_raw_from_session :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || entry == nil || !entry.has_sess {
		return false
	}
	s := &entry.sess
	free_calm_segs(&entry.calm.segs, st.allocator)
	entry.calm.shown_english = false
	if s.comp.reading == 0 {
		return true
	}
	rd := session_reading_slice(s, 0, s.comp.reading)
	sc, serr := strings.clone(rd, st.allocator)
	if serr != .None {
		return false
	}
	if _, aerr := append(&entry.calm.segs, Calm_Seg{
		start     = 0,
		end       = s.comp.reading,
		surface   = sc,
		converted = false,
	}); aerr != .None {
		delete(sc, st.allocator)
		return false
	}
	return true
}

// Append newly typed raw kana [covered_end, s.comp.reading) without altering any existing shown span.
@(private = "file")
calm_append_raw_tail :: proc(st: ^Session_Table, list: ^[dynamic]Calm_Seg, s: ^engine.Session, start: u16, end: u16) -> bool {
	if start >= end {
		return true
	}
	if len(list^) > 0 && !list^[len(list^) - 1].converted && list^[len(list^) - 1].end == start {
		last := &list^[len(list^) - 1]
		rd := session_reading_slice(s, last.start, end)
		sc, serr := strings.clone(rd, st.allocator)
		if serr != .None {
			return false
		}
		if len(last.surface) > 0 {
			delete(last.surface, st.allocator)
		}
		last.surface = sc
		last.end = end
		return true
	}
	rd := session_reading_slice(s, start, end)
	sc, serr := strings.clone(rd, st.allocator)
	if serr != .None {
		return false
	}
	if _, aerr := append(list, Calm_Seg{
		start     = start,
		end       = end,
		surface   = sc,
		converted = false,
	}); aerr != .None {
		delete(sc, st.allocator)
		return false
	}
	return true
}

// Handle normal kana append on a keystroke: existing shown spans stay untouched, new kana follow.
@(private = "package")
calm_on_append_kana :: proc(st: ^Session_Table, entry: ^Session_Entry, pre_reading: u16) -> bool {
	if st == nil || entry == nil || !entry.has_sess {
		return false
	}
	s := &entry.sess
	if pre_reading == 0 || len(entry.calm.segs) == 0 {
		return calm_init_raw_from_session(st, entry)
	}
	// Verify existing calm segs tiled [0, pre_reading); if not, fall back safely to raw reading.
	cov: u16 = 0
	for sg in entry.calm.segs {
		if sg.start != cov || sg.start >= sg.end || sg.end > pre_reading {
			return calm_init_raw_from_session(st, entry)
		}
		cov = sg.end
	}
	if cov != pre_reading {
		return calm_init_raw_from_session(st, entry)
	}
	return calm_append_raw_tail(st, &entry.calm.segs, s, pre_reading, s.comp.reading)
}

// Shift `entry.calm.segs` down by `cut_n` kana after an automatic long-text prefix commit
// (`out.prefix_committed == true`), preserving every remaining already-shown segment, then
// append any new kana typed on the same keystroke.
@(private = "package")
calm_on_prefix_commit :: proc(st: ^Session_Table, entry: ^Session_Entry, cut_n: u16) -> bool {
	if st == nil || entry == nil || !entry.has_sess {
		return false
	}
	s := &entry.sess
	new_r := s.comp.reading
	if new_r == 0 {
		free_calm_segs(&entry.calm.segs, st.allocator)
		entry.calm.shown_english = false
		return true
	}
	next, derr := make([dynamic]Calm_Seg, 0, len(entry.calm.segs) + 1, st.allocator)
	if derr != .None {
		return false
	}
	published := false
	defer if !published {
		free_calm_segs(&next, st.allocator)
		delete(next)
	}
	cov: u16 = 0
	for sg in entry.calm.segs {
		if sg.end <= cut_n {
			continue
		}
		if sg.start < cut_n {
			// Segment straddled the commit boundary: keep its remaining tail as raw kana.
			tail_end := min(sg.end - cut_n, new_r)
			if tail_end > cov {
				if !calm_append_raw_tail(st, &next, s, cov, tail_end) {
					return false
				}
				cov = tail_end
			}
			continue
		}
		ns := sg.start - cut_n
		ne := sg.end - cut_n
		if ns != cov || ne <= ns || ne > new_r {
			break
		}
		if sg.converted {
			sc, serr := strings.clone(sg.surface, st.allocator)
			if serr != .None {
				return false
			}
			if _, aerr := append(&next, Calm_Seg{
				start     = ns,
				end       = ne,
				surface   = sc,
				converted = true,
			}); aerr != .None {
				delete(sc, st.allocator)
				return false
			}
		} else {
			if !calm_append_raw_tail(st, &next, s, ns, ne) {
				return false
			}
		}
		cov = ne
	}
	if cov < new_r {
		if !calm_append_raw_tail(st, &next, s, cov, new_r) {
			return false
		}
	}
	free_calm_segs(&entry.calm.segs, st.allocator)
	delete(entry.calm.segs)
	entry.calm.segs = next
	entry.calm.shown_english = false
	published = true
	return true
}

// Update the last shown span after an in-place JIS voicing replacement (`゛`/`゜`).
@(private = "package")
calm_on_replace_last_kana :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || entry == nil || !entry.has_sess {
		return false
	}
	s := &entry.sess
	if s.comp.reading == 0 {
		free_calm_segs(&entry.calm.segs, st.allocator)
		entry.calm.shown_english = false
		return true
	}
	if !calm_segs_tile_reading(s, entry.calm.segs[:]) {
		return calm_init_raw_from_session(st, entry)
	}
	last_idx := len(entry.calm.segs) - 1
	last := &entry.calm.segs[last_idx]
	rd := session_reading_slice(s, last.start, last.end)
	sc, serr := strings.clone(rd, st.allocator)
	if serr != .None {
		return false
	}
	if len(last.surface) > 0 {
		delete(last.surface, st.allocator)
	}
	last.surface = sc
	last.converted = false
	entry.calm.shown_english = false
	return true
}

// Handle Backspace erasing 1 kana in live Edit:
// - In shown kana: simply removes the last kana without touching earlier converted segments.
// - In converted text (or when display_segs reverted an unfixed exposed tail segment to raw kana):
//   reverts only that segment to its remaining raw kana so deleting never makes new kanji appear
//   and stays aligned with what Return would commit.
@(private = "package")
calm_on_backspace_kana :: proc(st: ^Session_Table, entry: ^Session_Entry, pre_shown_english: bool) -> bool {
	if st == nil || entry == nil || !entry.has_sess {
		return false
	}
	s := &entry.sess
	new_r := s.comp.reading
	if new_r == 0 {
		free_calm_segs(&entry.calm.segs, st.allocator)
		entry.calm.shown_english = false
		return true
	}
	if pre_shown_english && s.english.visible {
		// Stay in shown English if still a visible English word after BS (e.g. Kana-mode word).
		entry.calm.shown_english = true
	} else {
		entry.calm.shown_english = false
	}
	if len(entry.calm.segs) == 0 {
		return calm_init_raw_from_session(st, entry)
	}
	for len(entry.calm.segs) > 0 && entry.calm.segs[len(entry.calm.segs) - 1].start >= new_r {
		last := &entry.calm.segs[len(entry.calm.segs) - 1]
		if len(last.surface) > 0 {
			delete(last.surface, st.allocator)
		}
		pop(&entry.calm.segs)
	}
	if len(entry.calm.segs) == 0 {
		return calm_init_raw_from_session(st, entry)
	}
	last := &entry.calm.segs[len(entry.calm.segs) - 1]
	if last.end != new_r {
		last.end = new_r
		rd := session_reading_slice(s, last.start, new_r)
		sc, serr := strings.clone(rd, st.allocator)
		if serr != .None {
			return false
		}
		if len(last.surface) > 0 {
			delete(last.surface, st.allocator)
		}
		last.surface = sc
		last.converted = false
	}
	// Whenever the engine reverted the trailing display segment to unfixed raw kana,
	// collapse every overlapping calm span (sg.end > real_last.start) back to raw kana
	// covering [real_last.start, new_r) immediately so displayed text matches Return and
	// never snaps back to kana 200 ms later on pause.
	if len(s.display_segs) > 0 {
		real_last := s.display_segs[len(s.display_segs) - 1]
		if real_last.surface == real_last.reading && !real_last.fixed {
			for len(entry.calm.segs) > 0 && entry.calm.segs[len(entry.calm.segs) - 1].end > real_last.start {
				tail := &entry.calm.segs[len(entry.calm.segs) - 1]
				if len(tail.surface) > 0 {
					delete(tail.surface, st.allocator)
				}
				pop(&entry.calm.segs)
			}
			cov: u16 = 0
			if len(entry.calm.segs) > 0 {
				cov = entry.calm.segs[len(entry.calm.segs) - 1].end
			}
			if cov < new_r {
				if !calm_append_raw_tail(st, &entry.calm.segs, s, cov, new_r) {
					return false
				}
			}
		}
	}
	if !calm_segs_tile_reading(s, entry.calm.segs[:]) {
		return calm_init_raw_from_session(st, entry)
	}
	return true
}

// Build a candidate calm segment list updating only segments BEFORE the last real segment
// (`s.display_segs[:len-1]`). Any segment whose reading span and surface did not change is kept
// verbatim, and any previously converted span inside the last segment stays converted.
// Returns `built = false` when no non-final update applies (e.g. <= 1 segment or English word).
@(private = "package")
calm_prepare_nonfinal :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
) -> (next: [dynamic]Calm_Seg, built: bool, ok: bool) {
	if st == nil || entry == nil || !entry.has_sess || !entry_in_calm_live_edit(entry) {
		return nil, false, true
	}
	s := &entry.sess
	if s.english.visible {
		return nil, false, true
	}
	real := s.display_segs[:]
	m := len(real)
	if m < 2 || s.comp.reading == 0 {
		return nil, false, true
	}
	split := real[m - 2].end
	if split == 0 || split >= s.comp.reading {
		return nil, false, true
	}

	out, derr := make([dynamic]Calm_Seg, 0, m + len(entry.calm.segs), st.allocator)
	if derr != .None {
		return nil, false, false
	}
	published := false
	defer if !published {
		free_calm_segs(&out, st.allocator)
		delete(out)
	}

	// 1. Segments before the last one: take real conversion; unchanged spans stay identical.
	for i in 0 ..< m - 1 {
		rsg := real[i]
		sc, serr := strings.clone(rsg.surface, st.allocator)
		if serr != .None {
			return nil, false, false
		}
		conv := rsg.surface != rsg.reading
		if _, aerr := append(&out, Calm_Seg{
			start     = rsg.start,
			end       = rsg.end,
			surface   = sc,
			converted = conv,
		}); aerr != .None {
			delete(sc, st.allocator)
			return nil, false, false
		}
	}

	// 2. Last, still growing segment [split, s.comp.reading):
	// Preserve any intact shown segments inside [split, reading) (so previously converted spans
	// never fall back to kana), and keep any unaligned/raw remainder as raw kana.
	cov := split
	for ssg in entry.calm.segs {
		if ssg.end <= split {
			continue
		}
		if ssg.start >= split && ssg.start == cov && ssg.end <= s.comp.reading {
			if ssg.converted {
				sc, serr := strings.clone(ssg.surface, st.allocator)
				if serr != .None {
					return nil, false, false
				}
				if _, aerr := append(&out, Calm_Seg{
					start     = ssg.start,
					end       = ssg.end,
					surface   = sc,
					converted = true,
				}); aerr != .None {
					delete(sc, st.allocator)
					return nil, false, false
				}
			} else {
				if !calm_append_raw_tail(st, &out, s, ssg.start, ssg.end) {
					return nil, false, false
				}
			}
			cov = ssg.end
		} else if ssg.start < split && ssg.end > split {
			tail_end := min(ssg.end, s.comp.reading)
			if tail_end > cov {
				if !calm_append_raw_tail(st, &out, s, cov, tail_end) {
					return nil, false, false
				}
				cov = tail_end
			}
		}
	}
	if cov < s.comp.reading {
		if !calm_append_raw_tail(st, &out, s, cov, s.comp.reading) {
			return nil, false, false
		}
	}
	if !calm_segs_tile_reading(s, out[:]) {
		return nil, false, true
	}
	published = true
	return out, true, true
}

// Install a prepared Calm_Seg list into `entry.calm`, freeing the previous list.
@(private = "package")
calm_commit_segs :: proc(st: ^Session_Table, entry: ^Session_Entry, next: ^[dynamic]Calm_Seg, shown_en := false) {
	free_calm_segs(&entry.calm.segs, st.allocator)
	delete(entry.calm.segs)
	entry.calm.segs = next^
	next^ = nil
	entry.calm.shown_english = shown_en
}

// True iff the current calm visible text differs from the real conversion's marked text.
@(private = "package")
calm_differs_from_real :: proc(entry: ^Session_Entry) -> bool {
	if entry == nil || !entry.has_sess || !entry_in_calm_live_edit(entry) {
		return false
	}
	if entry.sess.comp.reading == 0 {
		return false
	}
	real_buf: [2048]u8
	real_txt, rok := capture_real_marked(entry, real_buf[:])
	if !rok {
		return false
	}
	calm_buf: [2048]u8
	calm_txt, cok := calm_render_current(entry, calm_buf[:])
	if !cok {
		return true
	}
	return calm_txt != real_txt
}

// Arm or disarm `entry`'s pause timer based on whether anything is still waiting
// (either calm text differs from real conversion, a model request is in flight for gen,
// or word prediction is eligible for this generation).
@(private = "package")
calm_sync_entry_pause :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil {
		return
	}
	in_live := entry_in_calm_live_edit(entry)
	want_pred := entry_needs_pause_predict(st, entry)
	if (!in_live && !want_pred) || entry.mark_state == .None || (entry.sess.comp.reading == 0 && !want_pred) {
		calm_cancel_timers(entry)
		sync_calm_timer(st)
		return
	}
	gen := entry.sess.comp.gen
	need_pause := false
	if in_live {
		empty_pair_buf: [16]u8
		_, want_empty_pair := engine.session_auto_empty_pair(&entry.sess, empty_pair_buf[:])
		need_pause = (entry.calm.pause_applied_gen != gen) &&
			(entry.active_ticket != 0 || calm_differs_from_real(entry) || entry_needs_pause_english(st, entry) || (want_empty_pair && !entry.sess.english.visible) || want_pred)
	} else {
		need_pause = (entry.calm.pause_applied_gen != gen) && want_pred
	}
	if need_pause {
		base_ns := entry.calm.last_key_ns
		if base_ns == 0 {
			base_ns = current_time_ns(st)
			entry.calm.last_key_ns = base_ns
		}
		entry.calm.pause_deadline_ns = base_ns + effective_calm_pause_ns(st)
		entry.calm.pause_gen = gen
	} else {
		entry.calm.pause_deadline_ns = 0
		entry.calm.pause_gen = 0
	}
	sync_calm_timer(st)
}

// Arm the short dictionary-fallback timer while a Ready model request is in flight.
@(private = "package")
calm_arm_fallback :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || !entry_in_calm_live_edit(entry) || entry.mark_state == .None {
		return
	}
	gen := entry.sess.comp.gen
	if entry.calm.nonfinal_updated_gen == gen || entry.calm.pause_applied_gen == gen {
		return
	}
	base_ns := entry.calm.last_key_ns
	if base_ns == 0 {
		base_ns = current_time_ns(st)
		entry.calm.last_key_ns = base_ns
	}
	entry.calm.fallback_deadline_ns = base_ns + effective_calm_fallback_ns(st)
	entry.calm.fallback_gen = gen
	sync_calm_timer(st)
}

// Scan all live sessions for the earliest pending calm deadline (fallback or pause) and
// arm or disarm the single main-queue calm timer. No timer is left armed when nothing waits.
@(private = "package")
sync_calm_timer :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	now := current_time_ns(st)
	has_pending := false
	min_rem: i64 = 0
	for _, entry in st.entries {
		if entry == nil || entry.closed || !entry.active {
			continue
		}
		if entry.calm.fallback_deadline_ns > 0 {
			rem := entry.calm.fallback_deadline_ns - now
			if rem < 0 do rem = 0
			if !has_pending || rem < min_rem {
				min_rem = rem
				has_pending = true
			}
		}
		if entry.calm.pause_deadline_ns > 0 {
			rem := entry.calm.pause_deadline_ns - now
			if rem < 0 do rem = 0
			if !has_pending || rem < min_rem {
				min_rem = rem
				has_pending = true
			}
		}
	}
	if !has_pending {
		st.calm_timer_armed = false
		if st.on_schedule_calm != nil {
			st.on_schedule_calm(st, 0)
		}
		return
	}
	st.calm_timer_armed = true
	if st.on_schedule_calm != nil {
		st.on_schedule_calm(st, max(min_rem, i64(1)))
	}
}

// Apply the full real conversion to the client when an accepted model result or English
// decision arrives for `gen` after the typing pause for `gen` has already elapsed, so the
// text displayed at rest always agrees with what Return would commit.
@(private = "package")
calm_apply_post_pause_to_client :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	gen: u32,
) -> (applied_ok: bool, drew: bool) {
	if st == nil || entry == nil || entry.closed || gc == nil || client_aborted(gc) {
		return false, false
	}
	if !entry_in_calm_live_edit(entry) || entry.mark_state == .None || entry.sess.comp.gen != gen {
		return false, false
	}
	if entry.deferred_commit || entry.deferred_deactivate {
		return false, false
	}

	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0
	entry.calm.pause_deadline_ns = 0
	entry.calm.pause_gen = 0

	real_buf: [2048]u8
	real_txt, rok := capture_real_marked(entry, real_buf[:])
	if !rok || len(real_txt) == 0 {
		calm_sync_entry_pause(st, entry)
		return false, false
	}

	prev_buf: [2048]u8
	prev_txt, has_prev := calm_render_current(entry, prev_buf[:])
	if has_prev && real_txt == prev_txt {
		_ = calm_sync_from_real(st, entry)
		calm_sync_entry_pause(st, entry)
		return true, false
	}

	mstat, accepted, called := set_client_marked_combined_ex(st, entry, gc, real_txt)
	if entry.closed {
		return false, false
	}
	if !accepted || mstat == .Refused {
		calm_sync_entry_pause(st, entry)
		return false, false
	}
	_ = calm_sync_from_real(st, entry)
	calm_sync_entry_pause(st, entry)
	return true, called
}

// Apply a single non-final update from `entry.sess.display_segs` on the client (called when
// the Ready model finishes, when the model fails/times out, or when the short fallback expires).
// Draws only when the visible text differs and commits `entry.calm.segs` only if the client accepts.
@(private = "package")
calm_apply_nonfinal_to_client :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	gen: u32,
	is_fallback: bool,
) -> (applied_ok: bool, drew: bool) {
	if st == nil || entry == nil || entry.closed || gc == nil || client_aborted(gc) {
		return false, false
	}
	if !entry_in_calm_live_edit(entry) || entry.mark_state == .None || entry.sess.comp.gen != gen {
		return false, false
	}
	if entry.deferred_commit || entry.deferred_deactivate {
		return false, false
	}

	// Cancel fallback timer since this generation's non-final decision is happening now.
	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0

	if entry.calm.pause_applied_gen == gen {
		if !is_fallback {
			return calm_apply_post_pause_to_client(st, entry, gc, gen)
		}
		calm_sync_entry_pause(st, entry)
		return true, false
	}
	if entry.calm.nonfinal_updated_gen == gen {
		calm_sync_entry_pause(st, entry)
		return true, false
	}
	entry.calm.nonfinal_updated_gen = gen

	next, built, pok := calm_prepare_nonfinal(st, entry)
	if !pok {
		calm_sync_entry_pause(st, entry)
		return false, false
	}
	if !built {
		calm_sync_entry_pause(st, entry)
		return true, false
	}
	defer if next != nil {
		free_calm_segs(&next, st.allocator)
		delete(next)
	}

	prev_buf: [2048]u8
	prev_txt, has_prev := calm_render_current(entry, prev_buf[:])
	next_buf: [2048]u8
	next_txt, has_next := calm_render_segs(&entry.sess, next[:], false, next_buf[:])
	if !has_next || len(next_txt) == 0 {
		calm_sync_entry_pause(st, entry)
		return false, false
	}

	if has_prev && next_txt == prev_txt {
		// Surface did not change: keep seg boundaries aligned without calling client.
		calm_commit_segs(st, entry, &next, false)
		calm_sync_entry_pause(st, entry)
		return true, false
	}

	mstat, accepted, called := set_client_marked_combined_ex(st, entry, gc, next_txt)
	if entry.closed {
		return false, false
	}
	if !accepted || mstat == .Refused {
		// Client refused the update: keep prior calm display aligned with client.
		calm_sync_entry_pause(st, entry)
		return false, false
	}
	calm_commit_segs(st, entry, &next, false)
	if called && is_fallback {
		entry.calm.fallback_updates_drawn += 1
	}
	calm_sync_entry_pause(st, entry)
	return true, called
}

// Apply the pause update (converting the last segment and/or showing an English preview)
// if and only if the session is still alive, active, non-secure, in live Edit at `gen`,
// and the real conversion differs from what is currently shown.
@(private = "file")
calm_fire_pause_entry :: proc(st: ^Session_Table, entry: ^Session_Entry, gc: ^Client, gen: u32) {
	if st == nil || entry == nil || entry.closed || gc == nil || client_aborted(gc) {
		return
	}
	in_live := entry_in_calm_live_edit(entry)
	in_classic_predict := !in_live && entry_needs_pause_predict(st, entry)
	if (!in_live && !in_classic_predict) || entry.mark_state == .None || entry.sess.comp.gen != gen {
		calm_cancel_timers(entry)
		return
	}
	if entry.deferred_commit || entry.deferred_deactivate {
		calm_cancel_timers(entry)
		return
	}
	entry.calm.fallback_deadline_ns = 0
	entry.calm.fallback_gen = 0
	entry.calm.pause_deadline_ns = 0
	entry.calm.pause_gen = 0
	entry.calm.pause_applied_gen = gen
	entry.calm.nonfinal_updated_gen = gen

	if in_live {
		// General empty-pair rule: when a matched empty pair (`ょを` -> `()`, `゛゜` -> `[]`, etc.)
		// leaves no valid Japanese reading of the whole, switch to the pair on calm pause.
		if !entry.sess.english.visible {
			empty_pair_buf: [16]u8
			if pair_surf, pok := engine.session_auto_empty_pair(&entry.sess, empty_pair_buf[:]); pok {
				_ = engine.session_set_pair_preview(&entry.sess, pair_surf)
			}
		}

		real_buf: [2048]u8
		real_txt, rok := capture_real_marked(entry, real_buf[:])
		if !rok || len(real_txt) == 0 {
			return
		}
		prev_buf: [2048]u8
		prev_txt, has_prev := calm_render_current(entry, prev_buf[:])
		if has_prev && real_txt == prev_txt {
			_ = calm_sync_from_real(st, entry)
		} else {
			entry.calm.in_pause_update = true
			mstat, accepted, called := set_client_marked_combined_ex(st, entry, gc, real_txt)
			if entry.closed {
				return
			}
			entry.calm.in_pause_update = false
			if accepted && mstat != .Refused {
				_ = calm_sync_from_real(st, entry)
				if called {
					entry.calm.pause_updates_drawn += 1
				}
				engine.session_scrub_buffers(&entry.sess)
			}
		}

		// Point 6: launch the additional English/symbol/pair judgement at most once per pause
		// (when Round 1 has already finished; if Round 1 is still in flight, its result handler
		// will launch it once because `pause_applied_gen == gen`).
		if !entry.closed && entry.active_ticket == 0 && entry.sess.comp.gen == gen {
			_ = publish_pause_english_decision(st, entry, gen, for_choose = false)
		}
	}

	// TASK point 6: launch at most ONE word prediction request per calm pause once no
	// conversion / English / mixed request is in flight for `gen`.
	if !entry.closed && entry.active_ticket == 0 && entry.sess.comp.gen == gen {
		_ = publish_pause_prediction(st, entry, gc, gen)
	}
}

// Immediately trigger any armed calm pause for `id` without waiting wall-clock CALM_PAUSE_MS
// (used by deterministic evaluations and unit tests).
session_fire_pause_now :: proc(st: ^Session_Table, id: Session_ID) {
	if st == nil || !st.initialized {
		return
	}
	entry, found := session_table_lookup(st, id)
	if !found || !entry.active || !entry.has_sess || entry.closed || entry.in_flight > 0 {
		return
	}
	gen := entry.sess.comp.gen
	if (!entry_in_calm_live_edit(entry) && !entry_needs_pause_predict(st, entry)) || entry.mark_state == .None {
		return
	}
	if entry.sess.comp.reading == 0 && !entry_needs_pause_predict(st, entry) {
		return
	}
	if entry.calm.pause_applied_gen == gen {
		return
	}
	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	if client == nil {
		return
	}
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	if !enter_secure_if_needed_entry(st, entry, gc) && !entry.closed {
		calm_fire_pause_entry(st, entry, gc, gen)
	}
	finish_entry_callback(st, entry, gc)
	sync_calm_timer(st)
}

// Poll and fire all due calm timers (dictionary fallback and typing pause) across live sessions.
// Safe to call from both the main-queue dispatch timer and synthetic-clock tests.
// Never fires on a closed, removed, inactive, or secure session.
session_calm_timer_poll :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	Due_Item :: struct {
		id:       Session_ID,
		gen:      u32,
		is_pause: bool,
	}
	due: [16]Due_Item
	due_n := 0
	now := current_time_ns(st)
	for id, entry in st.entries {
		if entry == nil || entry.closed || !entry.active || entry.in_flight > 0 {
			continue
		}
		if entry.calm.pause_deadline_ns > 0 && now >= entry.calm.pause_deadline_ns {
			if due_n < len(due) {
				due[due_n] = Due_Item{id = id, gen = entry.calm.pause_gen, is_pause = true}
				due_n += 1
			}
			continue
		}
		if entry.calm.fallback_deadline_ns > 0 && now >= entry.calm.fallback_deadline_ns {
			if due_n < len(due) {
				due[due_n] = Due_Item{id = id, gen = entry.calm.fallback_gen, is_pause = false}
				due_n += 1
			}
		}
	}

	for i in 0 ..< due_n {
		item := due[i]
		entry, found := session_table_lookup(st, item.id)
		if !found || !entry.active || !entry.has_sess || entry.closed || entry.in_flight > 0 {
			continue
		}
		c_val: Client
		client := resolve_session_client(st, entry, &c_val)
		if client == nil {
			calm_cancel_timers(entry)
			continue
		}
		begin_entry_callback(entry)
		gc_buf: Client
		gc := guarded_client(entry, client, &gc_buf)
		if !enter_secure_if_needed_entry(st, entry, gc) && !entry.closed {
			if item.is_pause {
				if entry.calm.pause_deadline_ns > 0 && entry.calm.pause_gen == item.gen && entry.sess.comp.gen == item.gen {
					calm_fire_pause_entry(st, entry, gc, item.gen)
				}
			} else {
				if entry.calm.fallback_deadline_ns > 0 && entry.calm.fallback_gen == item.gen && entry.sess.comp.gen == item.gen {
					_, _ = calm_apply_nonfinal_to_client(st, entry, gc, item.gen, is_fallback = true)
				}
			}
		}
		finish_entry_callback(st, entry, gc)
	}
	sync_calm_timer(st)
}

// Flush any calm-deferred display to the real conversion before an unhandled function/passthrough
// keyDown reaches the client application (design 7.2, point 4).
@(private = "package")
session_flush_calm_for_passthrough :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) {
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess || entry.in_flight > 0 {
		return
	}
	if !entry_in_calm_live_edit(entry) || entry.mark_state == .None || entry.sess.comp.reading == 0 {
		if entry.predict_display != .None || entry.sess.predict.visible {
			begin_entry_callback(entry)
			gc_buf: Client
			gc := guarded_client(entry, client, &gc_buf)
			strip_ghost_text_from_client(st, entry, gc)
			finish_entry_callback(st, entry, gc)
		}
		calm_cancel_timers(entry)
		sync_calm_timer(st)
		return
	}
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return
	}
	strip_ghost_text_from_client(st, entry, gc)
	if entry.closed {
		return
	}
	calm_cancel_timers(entry)
	if calm_differs_from_real(entry) {
		real_buf: [2048]u8
		if real_txt, rok := capture_real_marked(entry, real_buf[:]); rok && len(real_txt) > 0 {
			mstat, accepted, _ := set_client_marked_combined_ex(st, entry, gc, real_txt)
			if !entry.closed && accepted && mstat != .Refused {
				_ = calm_sync_from_real(st, entry)
			}
		}
	}
	if !entry.closed {
		sync_calm_timer(st)
	}
}

Session_Host_Invariant_Kind :: enum u8 {
	None = 0,
	Engine_Invariant,
	Calm_Tiling_Mismatch,
	Calm_Seg_Empty,
	Calm_English_Missing,
	Predict_Ghost_Invalid,
	Predict_Panel_Invalid,
}

Session_Host_Invariant_Error :: struct {
	kind:       Session_Host_Invariant_Kind,
	engine_err: engine.Session_Invariant_Error,
}

// Check both the engine-level session invariant, the host calm-display tiling invariant,
// and the word-prediction ghost/panel display invariant.
session_entry_check_invariant :: proc(entry: ^Session_Entry) -> (ok: bool, err: Session_Host_Invariant_Error) {
	if entry == nil || !entry.has_sess {
		return true, {}
	}
	eng_ok, eng_err := engine.session_check_invariant(&entry.sess)
	if !eng_ok {
		return false, Session_Host_Invariant_Error{
			kind       = .Engine_Invariant,
			engine_err = eng_err,
		}
	}
	if entry.closed || !entry.active || entry.sess.comp.mode != .Edit || entry.sess.comp.secure {
		if entry.predict_display != .None || entry.predict_ghost_len_u16 != 0 || entry.sess.predict.visible {
			return false, Session_Host_Invariant_Error{kind = .Predict_Ghost_Invalid}
		}
	} else {
		switch entry.predict_display {
		case .None:
			if entry.predict_ghost_len_u16 != 0 || entry.sess.predict.visible {
				return false, Session_Host_Invariant_Error{kind = .Predict_Ghost_Invalid}
			}
		case .Inline_Ghost:
			if !entry.sess.predict.visible || entry.sess.predict.gen != entry.sess.comp.gen ||
			   entry.mark_state != .Active || entry.predict_ghost_len_u16 == 0 || !entry.has_last_marked {
				return false, Session_Host_Invariant_Error{kind = .Predict_Ghost_Invalid}
			}
			last_u16, u_ok := utf16_len_of_utf8(strings.to_string(entry.last_marked_text))
			if !u_ok || entry.last_marked_sel.length != 0 ||
			   entry.last_marked_sel.location + entry.predict_ghost_len_u16 != u64(last_u16) {
				return false, Session_Host_Invariant_Error{kind = .Predict_Ghost_Invalid}
			}
		case .Panel_Fallback:
			if !entry.sess.predict.visible || entry.sess.predict.gen != entry.sess.comp.gen ||
			   entry.predict_ghost_len_u16 != 0 {
				return false, Session_Host_Invariant_Error{kind = .Predict_Panel_Invalid}
			}
		}
	}
	if entry_in_calm_live_edit(entry) && entry.sess.comp.reading > 0 {
		if entry.calm.shown_english {
			if entry.sess.english.count == 0 {
				return false, Session_Host_Invariant_Error{kind = .Calm_English_Missing}
			}
		} else if len(entry.calm.segs) > 0 {
			if !calm_segs_tile_reading(&entry.sess, entry.calm.segs[:]) {
				return false, Session_Host_Invariant_Error{kind = .Calm_Tiling_Mismatch}
			}
			for sg in entry.calm.segs {
				if len(sg.surface) == 0 {
					return false, Session_Host_Invariant_Error{kind = .Calm_Seg_Empty}
				}
			}
		}
	}
	return true, {}
}

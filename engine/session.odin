package engine

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:core/segs"
import "konbu:core/text"
import "konbu:dictfile"

Key_Kind :: enum u8 {
	Char,
	Backspace,
	Enter,
	Space,
	Escape,
	Left,
	Right,
	Up,
	Down,
	Page_Up,
	Page_Down,
	Commit,
	Undo,
	Pass_Mod,
	Take_Prediction,
}

Key_Mod :: enum u8 {
	Shift,
	Control,
	Command,
	Option,
}

Key_Mods :: bit_set[Key_Mod; u8]

Punctuation :: enum u8 {
	Kuten_Touten, // 、。
	Comma_Period, // ，．
	Kuten_Period, // 、．
	Comma_Touten, // ，。
	Ascii_Comma_Touten, // ,。
	Ascii_Comma_Period, // ,．
	Kuten_Ascii_Period, // 、.
	Comma_Ascii_Period, // ，.
	Ascii_Comma_Ascii_Period, // ,.
}

Key :: struct {
	kind: Key_Kind,
	r:    rune,
	mods: Key_Mods,
	latin: u8, // original ASCII letter before JIS translation, or zero
	jis_kana: bool, // physical JIS key, including voicing and punctuation keys
}

CAND_PAGE_SIZE :: 9

@(private = "package")
Scored_Candidate :: struct {
	cand:           Candidate_Output,
	score:          i64,
	mix_plain:      i64,
	lp500:          i32,
	orig_order:     u32,
	generated:      bool,
	admissible_now: bool,
}

Session_Segment :: struct {
	start:           u16,
	end:             u16,
	reading:         string,
	surface:         string,
	first_lid:       u16,
	last_rid:        u16,
	has_proper_noun: bool,
	fixed:           bool,
	search_mark:     bool, // the bracket search substituted this key's text with an ASCII mark
	model_covered:   bool,
	is_typed_ascii:  bool,
	no_model_choice: bool,
	unchanged_count: u8,
}

// Result of a single session transition.
// String fields are borrowed from reusable buffers inside `Session` and remain valid
// until the next `session_*` call on the same session.
Step_Output :: struct {
	inserted:                string,
	inserted_reading:        string,
	marked:                  string,
	reading:                 string,
	pending:                 string,
	effect:                  compose.Effect,
	mode:                    compose.Mode,
	gen:                     u32,
	pass:                    bool,
	started_new_composition: bool,
	prefix_committed:        bool,
	auto_space:              bool,
	erased_kana:             u16,
	erased_pending:          u8,
	restored_kana:           u16,
	path_ok_failures:        u32,
}

Session :: struct {
	english:             English_Word,
	typed:               Typed_Keys,
	decided_mixed:       [MAX_DECIDED_MIXED]Mixed_Span,
	decided_mixed_count: int,
	mixed_span_preview:  bool,
	mixed_preview_buf:   [MAX_MIXED_SURF_BYTES]u8,
	mixed_preview_len:   int,
	english_lookup:      proc(word: string) -> bool,
	kana_mode:           bool,
	eng:                 ^Engine,
	allocator:           runtime.Allocator,

	// Romaji rules compiled from `eng.dict.romaji` (or built-in fallback when unloaded; satisfies Kana.ValidRules).
	kana_rules:          []kana.Rule,
	kana_pool:           []u8,
	kana_pool_owned:     bool,

	// Verified core state machines.
	comp:                compose.Compose,
	kana_state:          kana.State,

	// Active composition reading (UTF-8, rune count == compose.reading <= 64).
	reading_buf:         [int(compose.MAX_READING) * 4]u8,
	reading_bytes:       int,
	rune_offs:           [int(compose.MAX_READING) + 1]u32,

	// Active displayed segments, previous converted segments, and settled prefix segments (LT1).
	display_segs:        [dynamic]Session_Segment,
	prev_segs:           [dynamic]Session_Segment,
	settled_segs:        [dynamic]Session_Segment,
	constraints:         [dynamic]Constraint,

	// Last dictionary conversion candidates, held/pending model candidate, and ordered admissible
	// scored candidates for the current generation (LT11).
	last_cands:          []Candidate_Output,
	pending_model_cand:  Candidate_Output,
	pending_model_score: i64,
	has_pending_model:   bool,
	scored_cands:        [dynamic]Scored_Candidate,
	scored_cands_gen:    u32,
	scored_has_context:  bool,
	scores_invalid_gen:  u32,

	// Segment-aligned settled prefix boundary (always <= comp.settled and aligned to intact settled segments).
	settled_end:         u16,

	// Candidate list state (frozen while compose.mode == .Choose).
	word_navigation:          bool,
	words:                    Word_Lists,
	focused_seg:              int,
	seg_cands:                []Seg_Candidate,
	focused_cand:             int,
	cand_scroll:              int,
	seg_cands_gen:            u64,
	whole_comp_preview:       bool,
	kana_list_decided:        bool,
	kana_list_lead:           bool,
	pair_list_lead:           bool,
	kana_list_gen:            u32,
	kana_list_reordered:      bool,
	choose_touched:           bool,
	left_brackets:            Bracket_Stack, // open bracket kinds on the current line before composition (zero text stored)
	pre_list_valid:           bool,
	pre_list_seg_idx:         int,
	pre_list_surface:         string,
	pre_list_first_lid:       u16,
	pre_list_last_rid:        u16,
	pre_list_has_proper_noun: bool,
	pre_list_is_typed_ascii:  bool,

	// Mode flags & boundary tracking.
	model_off:              bool,
	staged_commits:         bool,
	space_after_english:    bool,
	right_blocks_space:     bool,
	punctuation:            Punctuation,
	bos_rid:                u16,
	last_lattice_epoch:     u64,
	raw_last_seg:           bool,
	last_path_ok_fails:     u32,
	step_started_new_comp:  bool,
	step_prefix_committed:  bool,
	step_auto_space:        bool,
	step_trim_cut:              u16,
	invariant_commit_fallbacks: u64,

	// User dictionary snapshot (non-owning; lifetime managed by host) and active prediction state.
	user_dict:                 ^User_Dict,
	predict:                   Session_Predict,

	// Own-choice store pointer (nil when off or secure) and per-session notes/batches (design-docs/own-choices.md §5, §6, §7).
	choice_store:              ^Choice_Store,
	choice:                    Session_Choice_State,

	// Saved staged commit awaiting client confirmation (synchronized with comp.pending_insert).
	pending_commit_reading:       strings.Builder,
	pending_commit_surface:       strings.Builder,
	pending_commit_keys:          Typed_Keys,
	pending_commit_auto_space:    bool,
	pending_commit_left_brackets: Bracket_Stack,

	// Saved last confirmed Enter commit (for one-shot undo: Control + Backspace).
	last_commit_reading:          strings.Builder,
	last_commit_surface:          strings.Builder,
	last_commit_keys:             Typed_Keys,
	last_commit_auto_space:       bool,
	last_commit_left_brackets:    Bracket_Stack,
	adjacent_kana_joiners:        bit_set[Kana_Joiner],

	// Reusable output builders (borrowed by Step_Output).
	out_inserted:        strings.Builder,
	out_inserted_read:   strings.Builder,
	out_marked:          strings.Builder,
	out_pending:         strings.Builder,
}

@(private = "package")
free_session_seg :: proc(sg: ^Session_Segment, allocator: runtime.Allocator) {
	if sg.reading != "" do delete(sg.reading, allocator)
	if sg.surface != "" do delete(sg.surface, allocator)
	sg^ = Session_Segment{}
}

@(private = "package")
clear_session_segs :: proc(list: ^[dynamic]Session_Segment, allocator: runtime.Allocator) {
	for &sg in list^ {
		free_session_seg(&sg, allocator)
	}
	clear(list)
}

@(private = "package")
clear_constraints :: proc(list: ^[dynamic]Constraint, allocator: runtime.Allocator) {
	for &c in list^ {
		if c.value != "" do delete(c.value, allocator)
	}
	clear(list)
}

@(private = "package")
clear_last_cands :: proc(s: ^Session) {
	for &c in s.last_cands {
		free_candidate_output(&c, s.allocator)
	}
	if s.last_cands != nil {
		delete(s.last_cands, s.allocator)
		s.last_cands = nil
	}
}

@(private = "package")
clear_pending_model :: proc(s: ^Session) {
	if s.has_pending_model {
		free_candidate_output(&s.pending_model_cand, s.allocator)
		s.has_pending_model = false
	}
	s.pending_model_score = 0
}

@(private = "package")
clear_scored_cands :: proc(s: ^Session) {
	for &sc in s.scored_cands {
		free_candidate_output(&sc.cand, s.allocator)
	}
	clear(&s.scored_cands)
	s.scored_cands_gen = 0
	s.scored_has_context = false
}

@(private = "package")
clear_pre_list_snapshot :: proc(s: ^Session) {
	if s.pre_list_surface != "" {
		delete(s.pre_list_surface, s.allocator)
		s.pre_list_surface = ""
	}
	s.pre_list_valid = false
	s.pre_list_seg_idx = -1
	s.pre_list_first_lid = 0
	s.pre_list_last_rid = 0
	s.pre_list_has_proper_noun = false
	s.pre_list_is_typed_ascii = false
}

@(private = "package")
clear_seg_cands :: proc(s: ^Session) {
	for list in s.words.other {
		if list != nil do free_seg_candidates(list, s.allocator)
	}
	s.words = {}
	clear_current_list(s)
}

@(private = "package")
clear_current_list :: proc(s: ^Session) {
	if s.seg_cands != nil {
		free_seg_candidates(s.seg_cands, s.allocator)
		s.seg_cands = nil
	}
	s.focused_cand = 0
	s.cand_scroll = 0
	s.whole_comp_preview = false
	s.mixed_span_preview = false
	s.mixed_preview_len = 0
	clear_pre_list_snapshot(s)
}

@(private = "package")
max_cand_scroll :: proc(n: int) -> int {
	return max(0, n - CAND_PAGE_SIZE)
}

@(private = "package")
sync_cand_scroll_to_focus :: proc(s: ^Session) {
	n := len(s.seg_cands)
	if n <= CAND_PAGE_SIZE {
		s.cand_scroll = 0
		return
	}
	if s.focused_cand < s.cand_scroll {
		s.cand_scroll = s.focused_cand
	} else if s.focused_cand >= s.cand_scroll + CAND_PAGE_SIZE {
		s.cand_scroll = s.focused_cand - CAND_PAGE_SIZE + 1
	}
	s.cand_scroll = clamp(s.cand_scroll, 0, max_cand_scroll(n))
}

@(private = "package")
focused_reading_pos :: proc(s: ^Session) -> (pos: u16, has_pos: bool) {
	if s.focused_seg >= 0 && s.focused_seg < len(s.display_segs) {
		return s.display_segs[s.focused_seg].start, true
	}
	return 0, false
}

@(private = "package")
resolve_focused_seg :: proc(s: ^Session, pos: u16, has_pos: bool) {
	if len(s.display_segs) == 0 {
		s.focused_seg = 0
		return
	}
	if !has_pos {
		if s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
			s.focused_seg = 0
		}
		return
	}
	for sg, i in s.display_segs {
		if sg.start <= pos && pos < sg.end {
			s.focused_seg = i
			return
		}
	}
	if pos >= s.comp.reading {
		s.focused_seg = len(s.display_segs) - 1
	} else {
		s.focused_seg = 0
	}
}

@(private = "package")
clone_candidate_output :: proc(src: Candidate_Output, allocator: runtime.Allocator) -> (Candidate_Output, runtime.Allocator_Error) {
	out := Candidate_Output{
		cost            = src.cost,
		path            = src.path,
		path_len        = src.path_len,
		has_proper_noun = src.has_proper_noun,
	}
	ok := false
	defer if !ok {
		free_candidate_output(&out, allocator)
	}
	if src.surface != "" {
		sc, err := strings.clone(src.surface, allocator)
		if err != .None do return Candidate_Output{}, err
		out.surface = sc
	}
	if len(src.segs) > 0 {
		arr, err := make([]Segment_Output, len(src.segs), allocator)
		if err != .None do return Candidate_Output{}, err
		out.segs = arr
		surf_pos := 0
		for i in 0 ..< len(src.segs) {
			rc, rerr := strings.clone(src.segs[i].reading, allocator)
			if rerr != .None do return Candidate_Output{}, rerr
			seg_surf := ""
			want_surf := src.segs[i].surface
			if len(want_surf) > 0 && len(out.surface) > 0 {
				if surf_pos + len(want_surf) <= len(out.surface) &&
				   out.surface[surf_pos:surf_pos + len(want_surf)] == want_surf {
					seg_surf = out.surface[surf_pos:surf_pos + len(want_surf)]
					surf_pos += len(want_surf)
				} else if idx := strings.index(out.surface[surf_pos:], want_surf); idx >= 0 {
					seg_surf = out.surface[surf_pos + idx:surf_pos + idx + len(want_surf)]
					surf_pos += idx + len(want_surf)
				} else if idx2 := strings.index(out.surface, want_surf); idx2 >= 0 {
					seg_surf = out.surface[idx2:idx2 + len(want_surf)]
				}
			}
			out.segs[i] = Segment_Output{
				start           = src.segs[i].start,
				end             = src.segs[i].end,
				reading         = rc,
				surface         = seg_surf,
				first_lid       = src.segs[i].first_lid,
				last_rid        = src.segs[i].last_rid,
				has_proper_noun = src.segs[i].has_proper_noun,
			}
		}
	}
	ok = true
	return out, .None
}

@(private = "package")
clone_session_seg :: proc(src: Session_Segment, allocator: runtime.Allocator) -> (Session_Segment, runtime.Allocator_Error) {
	rc, rerr := strings.clone(src.reading, allocator)
	if rerr != .None do return Session_Segment{}, rerr
	sc, serr := strings.clone(src.surface, allocator)
	if serr != .None {
		delete(rc, allocator)
		return Session_Segment{}, serr
	}
	out := src
	out.reading = rc
	out.surface = sc
	return out, .None
}

// Compile `dictfile.Romaji_View` into `[]kana.Rule` establishing `Kana.ValidRules` (design 5.1, 5.4).
compile_kana_rules :: proc(rv: dictfile.Romaji_View, allocator := context.allocator) -> ([]kana.Rule, runtime.Allocator_Error) {
	if len(rv.entries) == 0 {
		return nil, .None
	}
	limit := min(len(rv.entries), int(kana.MAX_RULES))
	dyn, derr := make([dynamic]kana.Rule, 0, limit, allocator)
	if derr != .None {
		return nil, derr
	}
	ok := false
	defer if !ok {
		delete(dyn)
	}
	for i in 0 ..< limit {
		e := rv.entries[i]
		if e.in_len == 0 || e.in_len > kana.MAX_PENDING || e.carry_len > kana.MAX_PENDING {
			continue
		}
		in_s := int(e.in_off)
		in_e := in_s + int(e.in_len)
		out_s := int(e.out_off)
		out_e := out_s + int(e.out_len)
		car_s := int(e.carry_off)
		car_e := car_s + int(e.carry_len)
		if in_e > len(rv.str_bytes) || out_e > len(rv.str_bytes) || car_e > len(rv.str_bytes) {
			continue
		}
		r := kana.Rule{
			in_len    = e.in_len,
			out_off   = u32(e.out_off),
			out_len   = e.out_len,
			carry_len = e.carry_len,
		}
		for k in 0 ..< int(e.in_len) {
			r.input[k] = rv.str_bytes[in_s + k]
		}
		for k in 0 ..< int(e.carry_len) {
			r.carry[k] = rv.str_bytes[car_s + k]
		}
		if _, aerr := append(&dyn, r); aerr != .None {
			return nil, aerr
		}
	}
	if len(dyn) == 0 {
		delete(dyn)
		ok = true
		return nil, .None
	}
	out, merr := make([]kana.Rule, len(dyn), allocator)
	if merr != .None {
		return nil, merr
	}
	copy(out, dyn[:])
	delete(dyn)
	ok = true
	return out, .None
}

MAX_KANA_EMIT_BYTES :: dictfile.MAX_KANA_EMIT_BYTES
#assert(dictfile.MAX_ROMAJI_RULES == int(kana.MAX_RULES))
#assert(dictfile.MAX_ROMAJI_IN_BYTES == int(kana.MAX_PENDING))
#assert(dictfile.MAX_ROMAJI_CARRY_BYTES == int(kana.MAX_PENDING))
#assert(MAX_KANA_EMIT_BYTES == 2 * dictfile.MAX_ROMAJI_OUT_BYTES + len(kana.Emit{}.raw))

// Unpack one `kana.Emit` into UTF-8 bytes in `out_buf[pos..]`.
// Returns `(new_pos, false)` without truncation if the emit is out of bounds or does not fit.
@(private = "package")
append_kana_emit :: proc(em: kana.Emit, rules: []kana.Rule, pool: []u8, out_buf: []u8, pos: int) -> (int, bool) {
	p := pos
	switch em.kind {
	case .None:
		return p, true
	case .Rule:
		if int(em.rule) >= len(rules) {
			return p, false
		}
		r := rules[em.rule]
		s := int(r.out_off)
		e := s + int(r.out_len)
		if e > len(pool) || p + int(r.out_len) > len(out_buf) {
			return p, false
		}
		copy(out_buf[p:p + int(r.out_len)], pool[s:e])
		return p + int(r.out_len), true
	case .Small_Tsu:
		tsu := "っ"
		if p + len(tsu) > len(out_buf) {
			return p, false
		}
		copy(out_buf[p:p + len(tsu)], transmute([]u8)tsu)
		return p + len(tsu), true
	case .Syllabic_N:
		nn := "ん"
		if p + len(nn) > len(out_buf) {
			return p, false
		}
		copy(out_buf[p:p + len(nn)], transmute([]u8)nn)
		return p + len(nn), true
	case .Raw:
		n := int(em.raw_len)
		if n > len(em.raw) || p + n > len(out_buf) {
			return p, false
		}
		raw := em.raw
		copy(out_buf[p:p + n], raw[:n])
		return p + n, true
	}
	return p, false
}

// Feed one ASCII byte into `core/kana.step` and unpack emitted UTF-8 into `out_buf`.
// Leaves `state^` unchanged and returns `ok = false` if any emit cannot be unpacked.
kana_feed_byte :: proc(rules: []kana.Rule, pool: []u8, state: ^kana.State, b: u8, out_buf: []u8) -> (out_len: int, rune_count: int, ok: bool) {
	sr := kana.step(state^, b, rules)
	p := 0
	p, ok = append_kana_emit(sr.first, rules, pool, out_buf, p)
	if !ok do return 0, 0, false
	p, ok = append_kana_emit(sr.second, rules, pool, out_buf, p)
	if !ok do return 0, 0, false
	p, ok = append_kana_emit(sr.third, rules, pool, out_buf, p)
	if !ok do return 0, 0, false
	state^ = sr.next
	return p, utf8.rune_count_in_string(string(out_buf[:p])), true
}

// Flush pending romaji bytes via `core/kana.flush` and unpack emitted UTF-8 into `out_buf`.
// Leaves `state^` unchanged and returns `ok = false` if any emit cannot be unpacked.
kana_flush_state :: proc(rules: []kana.Rule, pool: []u8, state: ^kana.State, out_buf: []u8) -> (out_len: int, rune_count: int, ok: bool) {
	sr := kana.flush(state^, rules)
	p := 0
	p, ok = append_kana_emit(sr.first, rules, pool, out_buf, p)
	if !ok do return 0, 0, false
	p, ok = append_kana_emit(sr.second, rules, pool, out_buf, p)
	if !ok do return 0, 0, false
	p, ok = append_kana_emit(sr.third, rules, pool, out_buf, p)
	if !ok do return 0, 0, false
	state^ = sr.next
	return p, utf8.rune_count_in_string(string(out_buf[:p])), true
}

// Initialize a headless typing session over a borrowed `Engine`.
// Default settings: `live = true` (R4), `model_off = true`, `staged_commits = false`
// (headless callers auto-confirm commits; IMK hosts pass `staged_commits = true` and call `session_commit_done`).
session_init :: proc(
	eng: ^Engine,
	live: bool = true,
	model_off: bool = true,
	allocator := context.allocator,
	staged_commits: bool = false,
) -> (Session, runtime.Allocator_Error) {
	s := Session{
		eng            = eng,
		allocator      = allocator,
		comp           = compose.Compose{live = live},
		model_off      = model_off,
		staged_commits = staged_commits,
	}
	ok := false
	defer if !ok {
		session_destroy(&s)
	}

	if len(eng.dict.romaji.entries) > 0 {
		rules, rerr := compile_kana_rules(eng.dict.romaji, allocator)
		if rerr != .None do return Session{}, rerr
		s.kana_rules = rules
		s.kana_pool = eng.dict.romaji.str_bytes
		s.kana_pool_owned = false
	} else {
		rules, pool, rerr := compile_fallback_kana_rules(allocator)
		if rerr != .None do return Session{}, rerr
		s.kana_rules = rules
		s.kana_pool = pool
		s.kana_pool_owned = true
	}

	ds, derr := make([dynamic]Session_Segment, 0, 16, allocator)
	if derr != .None do return Session{}, derr
	s.display_segs = ds

	ps, perr := make([dynamic]Session_Segment, 0, 16, allocator)
	if perr != .None do return Session{}, perr
	s.prev_segs = ps

	ss, sserr := make([dynamic]Session_Segment, 0, 16, allocator)
	if sserr != .None do return Session{}, sserr
	s.settled_segs = ss

	cs, cerr := make([dynamic]Constraint, 0, 16, allocator)
	if cerr != .None do return Session{}, cerr
	s.constraints = cs

	sc_dyn, scerr := make([dynamic]Scored_Candidate, 0, 0, allocator)
	if scerr != .None do return Session{}, scerr
	s.scored_cands = sc_dyn
	s.pre_list_seg_idx = -1

	if _, err := strings.builder_init_len_cap(&s.pending_commit_reading, 0, 64, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.pending_commit_surface, 0, 128, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.last_commit_reading, 0, 64, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.last_commit_surface, 0, 128, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.out_inserted, 0, 128, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.out_inserted_read, 0, 64, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.out_marked, 0, 128, allocator); err != .None do return Session{}, err
	if _, err := strings.builder_init_len_cap(&s.out_pending, 0, 8, allocator); err != .None do return Session{}, err

	ok = true
	return s, .None
}

session_destroy :: proc(s: ^Session) {
	if s == nil do return
	if s.kana_rules != nil do delete(s.kana_rules, s.allocator)
	if s.kana_pool_owned && s.kana_pool != nil do delete(s.kana_pool, s.allocator)
	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	clear_session_segs(&s.prev_segs, s.allocator)
	delete(s.prev_segs)
	clear_session_segs(&s.settled_segs, s.allocator)
	delete(s.settled_segs)
	clear_constraints(&s.constraints, s.allocator)
	delete(s.constraints)
	clear_last_cands(s)
	clear_pending_model(s)
	clear_scored_cands(s)
	delete(s.scored_cands)
	clear_seg_cands(s)
	session_predict_clear(s)
	strings.builder_destroy(&s.pending_commit_reading)
	strings.builder_destroy(&s.pending_commit_surface)
	strings.builder_destroy(&s.last_commit_reading)
	strings.builder_destroy(&s.last_commit_surface)
	strings.builder_destroy(&s.out_inserted)
	strings.builder_destroy(&s.out_inserted_read)
	strings.builder_destroy(&s.out_marked)
	strings.builder_destroy(&s.out_pending)
	s^ = Session{}
}

session_reset :: proc(s: ^Session) {
	s.english = {}
	s.typed = {}
	decided_mixed_clear(s)
	s.pending_commit_keys = {}
	s.pending_commit_auto_space = false
	s.pending_commit_left_brackets = {}
	s.last_commit_keys = {}
	s.last_commit_auto_space = false
	s.last_commit_left_brackets = {}
	s.adjacent_kana_joiners = {}
	s.whole_comp_preview = false
	s.kana_list_decided = false
	s.kana_list_lead = false
	s.pair_list_lead = false
	s.kana_list_gen = 0
	s.kana_list_reordered = false
	s.choose_touched = false
	s.left_brackets = {}
	s.right_blocks_space = false
	s.step_auto_space = false
	live := s.comp.live
	secure := s.comp.secure
	next_g := s.comp.gen
	if next_g > 0 {
		next_g = 1 if next_g == compose.MAX_GEN else next_g + 1
	}
	s.comp = compose.Compose{live = live, secure = secure, gen = next_g}
	s.kana_state = kana.State{}
	s.reading_bytes = 0
	s.rune_offs[0] = 0
	clear_session_segs(&s.display_segs, s.allocator)
	clear_session_segs(&s.prev_segs, s.allocator)
	clear_session_segs(&s.settled_segs, s.allocator)
	clear_constraints(&s.constraints, s.allocator)
	clear_last_cands(s)
	clear_pending_model(s)
	clear_scored_cands(s)
	clear_seg_cands(s)
	own_choice_drop_notes(s)
	session_predict_clear(s)
	own_choice_drop_all(s)
	s.settled_end = 0
	s.scores_invalid_gen = 0
	s.focused_seg = 0
	s.bos_rid = 0
	s.raw_last_seg = false
	s.last_path_ok_fails = 0
	s.step_started_new_comp = false
	s.step_prefix_committed = false
	strings.builder_reset(&s.pending_commit_reading)
	strings.builder_reset(&s.pending_commit_surface)
	strings.builder_reset(&s.last_commit_reading)
	strings.builder_reset(&s.last_commit_surface)
	strings.builder_reset(&s.out_inserted)
	strings.builder_reset(&s.out_inserted_read)
	strings.builder_reset(&s.out_marked)
	strings.builder_reset(&s.out_pending)
	reset(s.eng)
}

// Clear cross-composition linguistic state (BOS connection ID and lattice cache) when focus
// moves to another field, while preserving controller identity, settings, and generation freshness (LP7).
session_clear_field_context :: proc(s: ^Session) {
	if s == nil do return
	s.adjacent_kana_joiners = {}
	s.bos_rid = 0
	s.left_brackets = {}
	s.right_blocks_space = false
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		reset(s.eng)
	}
}

// Scrub transient text from reusable output and inactive composition/undo buffers (LL4 & LL5).
session_scrub_buffers :: proc(s: ^Session) {
	if s == nil do return
	strings.builder_reset(&s.out_inserted)
	strings.builder_reset(&s.out_inserted_read)
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		strings.builder_reset(&s.out_marked)
		strings.builder_reset(&s.out_pending)
		s.english = {}
		s.typed = {}
		decided_mixed_clear(s)
		s.whole_comp_preview = false
		s.reading_buf = {}
		s.reading_bytes = 0
		s.rune_offs[0] = 0
	}
	if s.comp.undo == 0 && !s.comp.undoing {
		strings.builder_reset(&s.last_commit_reading)
		strings.builder_reset(&s.last_commit_surface)
		s.last_commit_keys = {}
		s.last_commit_auto_space = false
	}
	if s.comp.pending_insert == 0 {
		strings.builder_reset(&s.pending_commit_reading)
		strings.builder_reset(&s.pending_commit_surface)
		s.pending_commit_keys = {}
		s.pending_commit_auto_space = false
	}
}

session_display_segs :: proc(s: ^Session) -> []Session_Segment {
	return s.display_segs[:]
}

session_candidates :: proc(s: ^Session) -> []Candidate_Output {
	return s.last_cands
}

session_seg_candidates :: proc(s: ^Session) -> ([]Seg_Candidate, int) {
	return s.seg_cands, s.focused_cand
}

// Current visible candidate window `[first_visible, first_visible + visible_count)` while in `.Choose` (LP15).
session_cand_viewport :: proc(s: ^Session) -> (first_visible: int, visible_count: int) {
	if s == nil || s.comp.mode != .Choose || len(s.seg_cands) == 0 {
		return 0, 0
	}
	n := len(s.seg_cands)
	first := clamp(s.cand_scroll, 0, max_cand_scroll(n))
	vis := min(CAND_PAGE_SIZE, n - first)
	return first, vis
}

// Map visible digit 1..=9 to its candidate index using the sliding viewport (LP15).
session_digit_candidate :: proc(s: ^Session, digit: int) -> (cand_idx: int, ok: bool) {
	first, vis := session_cand_viewport(s)
	if digit < 1 || digit > vis {
		return -1, false
	}
	return first + (digit - 1), true
}

// Synchronize the engine's candidate viewport scroll position with external wheel scrolling (LP15).
session_set_cand_scroll :: proc(s: ^Session, first_visible: int) {
	if s == nil || s.comp.mode != .Choose || len(s.seg_cands) == 0 {
		return
	}
	s.cand_scroll = clamp(first_visible, 0, max_cand_scroll(len(s.seg_cands)))
}

// Borrowed view of the uncommitted staged commit owned by `s`.
// Valid until `session_commit_done` or the next commit-staging transition on `s`.
session_pending_commit :: proc(s: ^Session) -> (surface: string, reading: string, kana_count: u16) {
	if s == nil || s.comp.pending_insert == 0 {
		return "", "", 0
	}
	return strings.to_string(s.pending_commit_surface), strings.to_string(s.pending_commit_reading), s.comp.pending_insert
}

// Report the client outcome for a staged commit through `core/compose.commit_done`.
session_commit_done :: proc(s: ^Session, status: compose.Commit_Result) -> compose.Effect {
	if s == nil {
		return compose.Effect{}
	}
	had_pending := s.comp.pending_insert > 0
	eff := compose.commit_done(&s.comp, status)
	if eff.pass || !had_pending {
		return eff
	}
	switch status {
	case .Confirmed:
		if s.comp.mode == .Empty && s.kana_mode {
			s.adjacent_kana_joiners = commit_kana_joiners(strings.to_string(s.pending_commit_reading))
		}
		if s.comp.undo > 0 {
			psurf := strings.to_string(s.pending_commit_surface)
			pread := strings.to_string(s.pending_commit_reading)
			if reserve(&s.last_commit_surface.buf, len(psurf)) == .None &&
				reserve(&s.last_commit_reading.buf, len(pread)) == .None {
				strings.builder_reset(&s.last_commit_surface)
				strings.builder_reset(&s.last_commit_reading)
				_ = append_builder_exact(&s.last_commit_surface, psurf)
				_ = append_builder_exact(&s.last_commit_reading, pread)
				s.last_commit_keys = s.pending_commit_keys
				s.last_commit_auto_space = s.pending_commit_auto_space
				s.last_commit_left_brackets = s.pending_commit_left_brackets
			} else {
				strings.builder_reset(&s.last_commit_surface)
				strings.builder_reset(&s.last_commit_reading)
				s.last_commit_keys = {}
				s.last_commit_auto_space = false
				s.last_commit_left_brackets = {}
				s.comp.undo = 0
			}
		} else {
			strings.builder_reset(&s.last_commit_surface)
			strings.builder_reset(&s.last_commit_reading)
			s.last_commit_keys = {}
			s.last_commit_auto_space = false
			s.last_commit_left_brackets = {}
		}
		strings.builder_reset(&s.pending_commit_surface)
		strings.builder_reset(&s.pending_commit_reading)
		s.pending_commit_keys = {}
		s.pending_commit_auto_space = false
		s.pending_commit_left_brackets = {}
	case .Failed:
		s.adjacent_kana_joiners = {}
		// Keep pending_commit_surface and pending_commit_reading intact for retry; undo is not offered.
		s.left_brackets = s.pending_commit_left_brackets
		strings.builder_reset(&s.last_commit_surface)
		strings.builder_reset(&s.last_commit_reading)
		s.last_commit_keys = {}
		s.last_commit_auto_space = false
		s.last_commit_left_brackets = {}
	case .Unknown:
		s.adjacent_kana_joiners = {}
		strings.builder_reset(&s.pending_commit_surface)
		strings.builder_reset(&s.pending_commit_reading)
		s.pending_commit_keys = {}
		s.pending_commit_auto_space = false
		s.pending_commit_left_brackets = {}
		strings.builder_reset(&s.last_commit_surface)
		strings.builder_reset(&s.last_commit_reading)
		s.last_commit_keys = {}
		s.last_commit_auto_space = false
		s.last_commit_left_brackets = {}
	}
	own_choice_on_commit_done(s, status)
	return eff
}

@(private = "package")
active_reading :: proc(s: ^Session) -> string {
	return string(s.reading_buf[:s.reading_bytes])
}

@(private = "package")
append_reading_utf8 :: proc(s: ^Session, utf8_bytes: []u8, prev_runes: int) -> bool {
	if s.reading_bytes + len(utf8_bytes) > len(s.reading_buf) {
		return false
	}
	n_cur := prev_runes
	copy(s.reading_buf[s.reading_bytes:], utf8_bytes)
	pos := s.reading_bytes
	end := pos + len(utf8_bytes)
	s.rune_offs[n_cur] = u32(pos)
	for pos < end {
		if n_cur >= int(compose.MAX_READING) {
			return false
		}
		_, w := utf8.decode_rune(s.reading_buf[pos:end])
		if w <= 0 do return false
		pos += w
		n_cur += 1
		s.rune_offs[n_cur] = u32(pos)
	}
	s.reading_bytes = end
	return true
}

@(private = "package")
rebuild_rune_offs :: proc(s: ^Session) -> u16 {
	n, ok := split_runes(active_reading(s), s.rune_offs[:], int(compose.MAX_READING))
	if !ok do return 0
	return u16(n)
}

@(private = "package")
display_segs_surface_bytes :: proc(segs_slice: []Session_Segment) -> int {
	total := 0
	for sg in segs_slice {
		total += len(sg.surface)
	}
	return total
}

// Pre-allocate a single raw-kana Session_Segment and reserve display_segs/out_marked/out_pending
// capacity BEFORE mutating or committing session state (LT1, LT2).
@(private = "package")
prepare_raw_kana_seg :: proc(
	s: ^Session,
	rd: string,
	n_runes: u16,
	extra_pending_bytes := 0,
) -> (seg: Session_Segment, err: runtime.Allocator_Error) {
	if rerr := reserve(&s.display_segs, 1); rerr != .None {
		return Session_Segment{}, rerr
	}
	if merr := reserve(&s.out_marked.buf, len(rd) + extra_pending_bytes); merr != .None {
		return Session_Segment{}, merr
	}
	if extra_pending_bytes > 0 {
		if perr := reserve(&s.out_pending.buf, extra_pending_bytes); perr != .None {
			return Session_Segment{}, perr
		}
	}
	rc, rerr := strings.clone(rd, s.allocator)
	if rerr != .None do return Session_Segment{}, rerr
	sc, serr := strings.clone(rd, s.allocator)
	if serr != .None {
		delete(rc, s.allocator)
		return Session_Segment{}, serr
	}
	return Session_Segment{
		start   = 0,
		end     = n_runes,
		reading = rc,
		surface = sc,
	}, .None
}

// Install a pre-allocated raw-kana segment into s.display_segs without allocating.
@(private = "package")
install_prepared_raw_seg :: proc(s: ^Session, seg: Session_Segment) {
	clear_session_segs(&s.display_segs, s.allocator)
	_, _ = append(&s.display_segs, seg)
}

@(private = "package")
set_raw_kana_display :: proc(s: ^Session) -> runtime.Allocator_Error {
	if s.comp.reading == 0 {
		clear_session_segs(&s.display_segs, s.allocator)
		return .None
	}
	rd := active_reading(s)
	seg, err := prepare_raw_kana_seg(s, rd, s.comp.reading, int(min(s.kana_state.pending_len, kana.MAX_PENDING)))
	if err != .None do return err
	install_prepared_raw_seg(s, seg)
	return .None
}

@(private = "package")
upsert_constraint :: proc(s: ^Session, start: u16, end: u16, value: string, lid: u16 = 0, rid: u16 = 0, has_proper_noun: bool = false) -> runtime.Allocator_Error {
	// Reserve and clone before changing any existing user selection.
	if rerr := reserve(&s.constraints, len(s.constraints)+1); rerr != .None do return rerr
	val_clone := ""
	if value != "" {
		vc, verr := strings.clone(value, s.allocator)
		if verr != .None do return verr
		val_clone = vc
	}
	// Remove any existing constraints overlapping [start, end).
	i := 0
	for i < len(s.constraints) {
		c := s.constraints[i]
		if c.start < end && start < c.end {
			if c.value != "" do delete(c.value, s.allocator)
			ordered_remove(&s.constraints, i)
		} else {
			i += 1
		}
	}
	if _, aerr := append(&s.constraints, Constraint{
		start           = start,
		end             = end,
		value           = val_clone,
		lid             = lid,
		rid             = rid,
		has_proper_noun = has_proper_noun,
	}); aerr != .None {
		if val_clone != "" do delete(val_clone, s.allocator)
		return aerr
	}
	return .None
}

@(private = "package")
clone_segs_slice :: proc(segs_slice: []Session_Segment, allocator: runtime.Allocator) -> ([dynamic]Session_Segment, runtime.Allocator_Error) {
	next_prev, derr := make([dynamic]Session_Segment, 0, len(segs_slice), allocator)
	if derr != .None do return nil, derr
	ok := false
	defer if !ok {
		clear_session_segs(&next_prev, allocator)
		delete(next_prev)
	}
	for sg in segs_slice {
		cl, err := clone_session_seg(sg, allocator)
		if err != .None do return nil, err
		if _, aerr := append(&next_prev, cl); aerr != .None {
			free_session_seg(&cl, allocator)
			return nil, aerr
		}
	}
	ok = true
	return next_prev, .None
}

@(private = "package")
sync_prev_segs_from_display :: proc(s: ^Session) -> runtime.Allocator_Error {
	next_prev, err := clone_segs_slice(s.display_segs[:], s.allocator)
	if err != .None do return err
	clear_session_segs(&s.prev_segs, s.allocator)
	delete(s.prev_segs)
	s.prev_segs = next_prev
	return .None
}

@(private = "package")
Prepared_Conversion :: struct {
	cands:         []Candidate_Output,
	display_segs:  [dynamic]Session_Segment,
	lattice_epoch: u64,
	path_ok_fails: u32,
	fpos:          u16,
	has_fpos:      bool,
}

@(private = "package")
free_prepared_conversion :: proc(p: ^Prepared_Conversion, allocator: runtime.Allocator) {
	if p == nil {
		return
	}
	for &c in p.cands {
		free_candidate_output(&c, allocator)
	}
	if p.cands != nil {
		delete(p.cands, allocator)
		p.cands = nil
	}
	clear_session_segs(&p.display_segs, allocator)
	delete(p.display_segs)
	p^ = {}
}

// Transactional conversion preparation: allocates new candidates and display segments
// and reserves `s.out_marked.buf` without mutating `s.last_cands` or `s.display_segs`.
// On any allocation failure, `s`'s prior candidates and display remain completely intact.
@(private = "package")
prepare_conversion :: proc(s: ^Session, apply_keep: bool) -> (Prepared_Conversion, Error) {
	rd := active_reading(s)
	cs_buf: [segs.MAX_SEGMENTS]Constraint
	eff_cs := effective_session_constraints(s, cs_buf[:])
	res, cerr := convert(s.eng, rd, eff_cs, s.bos_rid, MAX_CANDIDATES, false, s.allocator)
	if cerr != .None {
		return {}, cerr
	}
	published := false
	defer if !published {
		free_convert_result(&res, s.allocator)
	}

	fpos, has_fpos := focused_reading_pos(s)
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))

	build_raw_fallback :: proc(s: ^Session, rd: string, pend_n: int) -> ([dynamic]Session_Segment, Error) {
		seg, perr := prepare_raw_kana_seg(s, rd, s.comp.reading, pend_n)
		if perr != .None {
			return nil, .Out_Of_Memory
		}
		disp, derr := make([dynamic]Session_Segment, 0, 1, s.allocator)
		if derr != .None {
			free_session_seg(&seg, s.allocator)
			return nil, .Out_Of_Memory
		}
		if _, aerr := append(&disp, seg); aerr != .None {
			free_session_seg(&seg, s.allocator)
			delete(disp)
			return nil, .Out_Of_Memory
		}
		return disp, .None
	}

	if len(res.candidates) == 0 || len(res.candidates[0].segs) == 0 {
		disp, rerr := build_raw_fallback(s, rd, pend_n)
		if rerr != .None {
			return {}, rerr
		}
		out := Prepared_Conversion{
			cands         = res.candidates,
			display_segs  = disp,
			lattice_epoch = s.eng.lattice_epoch,
			path_ok_fails = res.path_ok_failures,
			fpos          = fpos,
			has_fpos      = has_fpos,
		}
		res.candidates = nil
		published = true
		return out, .None
	}

	pick := own_choice_pick_no_model(s, res.candidates)
	base := res.candidates[0]
	top := res.candidates[pick]
	m := len(top.segs)

	new_core: [segs.MAX_SEGMENTS]segs.Segment
	prev_core: [segs.MAX_SEGMENTS]segs.Segment
	m_clamped := min(m, int(segs.MAX_SEGMENTS))
	for i in 0 ..< m_clamped {
		new_core[i] = segs.Segment{start = top.segs[i].start, end = top.segs[i].end}
	}
	pm_clamped := min(len(s.prev_segs), int(segs.MAX_SEGMENTS))
	for i in 0 ..< pm_clamped {
		prev_core[i] = segs.Segment{start = s.prev_segs[i].start, end = s.prev_segs[i].end}
	}

	next_disp, derr := make([dynamic]Session_Segment, 0, m_clamped, s.allocator)
	if derr != .None {
		return {}, .Out_Of_Memory
	}
	disp_ok := false
	defer if !disp_ok {
		clear_session_segs(&next_disp, s.allocator)
		delete(next_disp)
	}

	for i in 0 ..< m_clamped {
		tsg := top.segs[i]
		surf := tsg.surface
		first_lid := tsg.first_lid
		last_rid := tsg.last_rid
		has_proper_noun := tsg.has_proper_noun
		unchanged: u8 = 0
		model_cov := false
		is_typed_ascii := false
		search_mark := false
		from_no_model_choice := false
		if pick != 0 {
			same_as_base := false
			for bsg in base.segs {
				if bsg.start == tsg.start && bsg.end == tsg.end && bsg.surface == tsg.surface {
					same_as_base = true
					break
				}
			}
			from_no_model_choice = !same_as_base
		}
		fixed := tsg.end <= s.settled_end
		for c in s.constraints {
			if c.value != "" && c.start == tsg.start && c.end == tsg.end {
				fixed = true
				break
			}
		}
		is_decided_mixed := false
		for mi in 0 ..< min(s.decided_mixed_count, MAX_DECIDED_MIXED) {
			sp := s.decided_mixed[mi]
			if sp.start == tsg.start && sp.end == tsg.end && mixed_span_surface(&sp) == surf {
				is_decided_mixed = true
				break
			}
		}

		if apply_keep && pm_clamped > 0 {
			kr := segs.keep_surface(new_core[:m_clamped], u32(m_clamped), prev_core[:pm_clamped], u32(pm_clamped), u32(i))
			if kr.keep && int(kr.prev_idx) < pm_clamped {
				prev_sg := s.prev_segs[kr.prev_idx]
				allow_keep := (!is_decided_mixed || prev_sg.surface == surf) &&
					((!prev_sg.no_model_choice && !from_no_model_choice) || prev_sg.surface == surf)
				if allow_keep {
					surf = prev_sg.surface
					first_lid = prev_sg.first_lid
					last_rid = prev_sg.last_rid
					has_proper_noun = prev_sg.has_proper_noun
					model_cov = prev_sg.model_covered
					is_typed_ascii = prev_sg.is_typed_ascii
					search_mark = prev_sg.search_mark && prev_sg.reading == tsg.reading
					fixed = fixed || prev_sg.fixed
					unchanged = prev_sg.unchanged_count + 1 if prev_sg.unchanged_count < 255 else 255
				}
			}
		}

		rc, rerr := strings.clone(tsg.reading, s.allocator)
		if rerr != .None do return {}, .Out_Of_Memory
		sc, serr := strings.clone(surf, s.allocator)
		if serr != .None {
			delete(rc, s.allocator)
			return {}, .Out_Of_Memory
		}
		if _, aerr := append(&next_disp, Session_Segment{
			start           = tsg.start,
			end             = tsg.end,
			reading         = rc,
			surface         = sc,
			first_lid       = first_lid,
			last_rid        = last_rid,
			has_proper_noun = has_proper_noun,
			fixed           = fixed,
			search_mark     = search_mark,
			model_covered   = model_cov,
			is_typed_ascii  = is_typed_ascii,
			no_model_choice = from_no_model_choice,
			unchanged_count = unchanged,
		}); aerr != .None {
			delete(rc, s.allocator)
			delete(sc, s.allocator)
			return {}, .Out_Of_Memory
		}
	}

	preserve_fitting_closing_brackets_in_segs(s, next_disp[:])

	if !display_segs_valid(s, next_disp[:]) {
		disp, rerr := build_raw_fallback(s, rd, pend_n)
		if rerr != .None {
			return {}, rerr
		}
		out := Prepared_Conversion{
			cands         = res.candidates,
			display_segs  = disp,
			lattice_epoch = s.eng.lattice_epoch,
			path_ok_fails = res.path_ok_failures,
			fpos          = fpos,
			has_fpos      = has_fpos,
		}
		res.candidates = nil
		published = true
		return out, .None
	}

	if rerr := reserve(&s.out_marked.buf, display_segs_surface_bytes(next_disp[:]) + pend_n); rerr != .None {
		return {}, .Out_Of_Memory
	}

	out := Prepared_Conversion{
		cands         = res.candidates,
		display_segs  = next_disp,
		lattice_epoch = s.eng.lattice_epoch,
		path_ok_fails = res.path_ok_failures,
		fpos          = fpos,
		has_fpos      = has_fpos,
	}
	res.candidates = nil
	disp_ok = true
	published = true
	return out, .None
}

@(private = "package")
commit_prepared_conversion :: proc(s: ^Session, p: ^Prepared_Conversion) {
	s.last_lattice_epoch = p.lattice_epoch
	s.last_path_ok_fails += p.path_ok_fails
	clear_last_cands(s)
	s.last_cands = p.cands
	p.cands = nil
	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	s.display_segs = p.display_segs
	p.display_segs = nil
	resolve_focused_seg(s, p.fpos, p.has_fpos)
}

@(private = "package")
run_conversion :: proc(s: ^Session, apply_keep: bool) -> Error {
	if s.comp.reading == 0 {
		clear_session_segs(&s.display_segs, s.allocator)
		clear_last_cands(s)
		return .None
	}
	prep, cerr := prepare_conversion(s, apply_keep)
	if cerr != .None {
		return cerr
	}
	commit_prepared_conversion(s, &prep)
	return .None
}

// Verify that a segment slice covers `[0, want_end)` contiguously and reconstructs
// the exact active reading slice for `[0, want_end)` (LT1).
@(private = "package")
segs_cover_prefix :: proc(s: ^Session, segs_slice: []Session_Segment, want_end: u16) -> (count: int, ok: bool) {
	if want_end == 0 {
		return 0, true
	}
	if want_end > s.comp.reading || len(segs_slice) == 0 {
		return 0, false
	}
	rd := active_reading(s)
	pos: u16 = 0
	for sg, i in segs_slice {
		if sg.start != pos || sg.start >= sg.end || sg.end > want_end {
			return 0, false
		}
		b0 := int(s.rune_offs[sg.start])
		b1 := int(s.rune_offs[sg.end])
		if b1 > len(rd) || sg.reading != rd[b0:b1] {
			return 0, false
		}
		pos = sg.end
		if pos == want_end {
			return i + 1, true
		}
	}
	return 0, false
}

// Verify that `segs_slice` contiguously covers `[0, s.comp.reading)` with exact reading reconstruction (LT1).
@(private = "package")
display_segs_valid :: proc(s: ^Session, segs_slice: []Session_Segment) -> bool {
	if s.comp.reading == 0 {
		return len(segs_slice) == 0
	}
	cnt, ok := segs_cover_prefix(s, segs_slice, s.comp.reading)
	return ok && cnt == len(segs_slice)
}

// Settling only activates once the composition passes `segs.CAP_KEEP_TAIL` (24 kana)
// so short texts keep their entire beginning open to context and model revisions.
@(private = "package")
can_settle_reading :: proc(comp: compose.Compose, seg_count: int) -> bool {
	return comp.mode == .Edit && comp.live && !comp.escaped && seg_count > 0 && segs.can_settle_reading(comp.reading)
}

// Run verified `core/segs.settle` and `core/compose.settle` during live Edit (design 7.2).
@(private = "package")
try_settle :: proc(s: ^Session) -> Error {
	if !can_settle_reading(s.comp, len(s.display_segs)) {
		return .None
	}
	m := min(len(s.display_segs), int(segs.MAX_SEGMENTS))
	core_arr: [segs.MAX_SEGMENTS]segs.Segment
	unchanged_mask: u64 = 0
	model_cov_mask: u64 = 0
	for i in 0 ..< m {
		sg := s.display_segs[i]
		core_arr[i] = segs.Segment{start = sg.start, end = sg.end}
		if sg.unchanged_count >= 1 {
			unchanged_mask |= (u64(1) << u64(i))
		}
		if sg.model_covered {
			model_cov_mask |= (u64(1) << u64(i))
		}
	}
	new_settled := segs.settle(
		core_arr[:m],
		u32(m),
		s.comp.reading,
		s.settled_end,
		unchanged_mask,
		model_cov_mask,
		s.model_off,
	)
	if new_settled > s.settled_end {
		next_settled, serr := make([dynamic]Session_Segment, 0, len(s.display_segs), s.allocator)
		if serr != .None {
			return .Out_Of_Memory
		}
		published := false
		defer if !published {
			clear_session_segs(&next_settled, s.allocator)
			delete(next_settled)
		}
		for sg in s.display_segs {
			if sg.end <= new_settled {
				cl, cerr := clone_session_seg(sg, s.allocator)
				if cerr != .None do return .Out_Of_Memory
				cl.fixed = true
				if _, aerr := append(&next_settled, cl); aerr != .None {
					free_session_seg(&cl, s.allocator)
					return .Out_Of_Memory
				}
			}
		}
		next_constraints, cerr := make([dynamic]Constraint, 0, len(s.constraints) + len(next_settled), s.allocator)
		if cerr != .None {
			return .Out_Of_Memory
		}
		defer if !published {
			clear_constraints(&next_constraints, s.allocator)
			delete(next_constraints)
		}
		for c in s.constraints {
			if c.start < new_settled {
				continue
			}
			vc := ""
			if c.value != "" {
				var_c, verr := strings.clone(c.value, s.allocator)
				if verr != .None do return .Out_Of_Memory
				vc = var_c
			}
			if _, aerr := append(&next_constraints, Constraint{
				start           = c.start,
				end             = c.end,
				value           = vc,
				lid             = c.lid,
				rid             = c.rid,
				has_proper_noun = c.has_proper_noun,
			}); aerr != .None {
				if vc != "" do delete(vc, s.allocator)
				return .Out_Of_Memory
			}
		}
		for sg in next_settled {
			vc := ""
			if sg.surface != "" {
				var_c, verr := strings.clone(sg.surface, s.allocator)
				if verr != .None do return .Out_Of_Memory
				vc = var_c
			}
			if _, aerr := append(&next_constraints, Constraint{
				start           = sg.start,
				end             = sg.end,
				value           = vc,
				lid             = sg.first_lid,
				rid             = sg.last_rid,
				has_proper_noun = sg.has_proper_noun,
			}); aerr != .None {
				if vc != "" do delete(vc, s.allocator)
				return .Out_Of_Memory
			}
		}
		s.settled_end = new_settled
		decided_mixed_on_settle(s, new_settled)
		_ = compose.settle(&s.comp, new_settled)
		clear_session_segs(&s.settled_segs, s.allocator)
		delete(s.settled_segs)
		s.settled_segs = next_settled
		clear_constraints(&s.constraints, s.allocator)
		delete(s.constraints)
		s.constraints = next_constraints
		published = true
		for &sg in s.display_segs {
			if sg.end <= s.settled_end {
				sg.fixed = true
			}
		}
	}
	return .None
}

// True iff `s.eng`'s cached lattice and A* heap still match `s`'s current candidates
// for `(reading, s.bos_rid)` (i.e., neither `segment_candidates` nor another session has
// overwritten the shared `Engine` since `s` ran `convert`).
session_lattice_matches :: proc(s: ^Session, reading: string) -> bool {
	if s == nil || s.eng == nil || s.last_lattice_epoch == 0 {
		return false
	}
	e := s.eng
	if !e.has_lattice || !e.last_reachable || e.last_heap_size == 0 {
		return false
	}
	if e.lattice_epoch != s.last_lattice_epoch {
		return false
	}
	if int(e.prev_reading_len) != len(reading) || string(e.prev_reading_buf[:e.prev_reading_len]) != reading {
		return false
	}
	expected_bos := s.bos_rid
	if u32(expected_bos) >= e.dict.pos_count {
		expected_bos = 0
	}
	return e.prev_bos_rid == expected_bos
}

// Populate `s.last_cands` in classic Edit when `compose` requests model scoring before Space.
@(private = "package")
populate_classic_cands :: proc(s: ^Session) {
	rd := active_reading(s)
	res, cerr := convert(s.eng, rd, s.constraints[:], s.bos_rid, MAX_CANDIDATES, false, s.allocator)
	if cerr == .None {
		s.last_lattice_epoch = s.eng.lattice_epoch
		s.last_path_ok_fails += res.path_ok_failures
		clear_last_cands(s)
		s.last_cands = res.candidates
		res.candidates = nil
	}
}

@(private = "package")
clear_active_composition_buffers :: proc(s: ^Session) {
	s.english = {}
	s.typed = {}
	decided_mixed_clear(s)
	s.whole_comp_preview = false
	s.kana_list_decided = false
	s.kana_list_lead = false
	s.pair_list_lead = false
	s.kana_list_gen = 0
	s.kana_list_reordered = false
	s.choose_touched = false
	s.reading_bytes = 0
	s.rune_offs[0] = 0
	clear_session_segs(&s.display_segs, s.allocator)
	clear_session_segs(&s.prev_segs, s.allocator)
	clear_session_segs(&s.settled_segs, s.allocator)
	clear_constraints(&s.constraints, s.allocator)
	clear_last_cands(s)
	clear_pending_model(s)
	clear_scored_cands(s)
	clear_seg_cands(s)
	own_choice_drop_notes(s)
	session_predict_clear(s)
	s.settled_end = 0
	s.scores_invalid_gen = 0
	s.focused_seg = 0
	s.raw_last_seg = false
	s.last_lattice_epoch = 0
	reset(s.eng)
}

// Set the punctuation pair used by Japanese keyboard input.
session_set_punctuation :: proc(s: ^Session, p: Punctuation) {
	if s == nil {
		return
	}
	s.punctuation = p
}

// Enable or disable automatic half-width space after commits ending with typed English.
session_set_space_after_english :: proc(s: ^Session, on: bool) {
	if s == nil {
		return
	}
	s.space_after_english = on
}

// Record whether the text immediately after the cursor already starts with a space or
// closing punctuation (zero text stored in engine).
session_set_right_blocks_space :: proc(s: ^Session, blocked: bool) {
	if s == nil {
		return
	}
	s.right_blocks_space = blocked
}

@(private)
punctuation_pair :: proc "contextless" (style: Punctuation) -> (rune, rune) {
	switch style {
	case .Kuten_Touten: return '、', '。'
	case .Comma_Period: return '，', '．'
	case .Kuten_Period: return '、', '．'
	case .Comma_Touten: return '，', '。'
	case .Ascii_Comma_Touten: return ',', '。'
	case .Ascii_Comma_Period: return ',', '．'
	case .Kuten_Ascii_Period: return '、', '.'
	case .Comma_Ascii_Period: return '，', '.'
	case .Ascii_Comma_Ascii_Period: return ',', '.'
	}
	return '、', '。'
}

// A Japanese mark occupies three bytes. The replacement is at most three,
// so compaction never overwrites unread bytes and the rune count is stable.
@(private = "package")
apply_punctuation_to_emit :: proc(p: Punctuation, buf: []u8) -> int {
	if p == .Kuten_Touten || len(buf) < 3 do return len(buf)
	comma, period := punctuation_pair(p)
	read, written := 0, 0
	for read < len(buf) {
		r, width := utf8.decode_rune(buf[read:])
		if r == '、' || r == '。' {
			bytes, n := utf8.encode_rune(comma if r == '、' else period)
			copy(buf[written:written+n], bytes[:n])
			written += n
		} else {
			for j in 0 ..< max(1,width) {
				buf[written] = buf[read+j]
				written += 1
			}
		}
		read += max(1,width)
	}
	return written
}

@(private = "package")
ends_with_sentence_end :: proc(s: ^Session) -> bool {
	if s.comp.reading == 0 || s.reading_bytes == 0 {
		return false
	}
	last_off := s.rune_offs[s.comp.reading - 1]
	if text.sentence_end(s.reading_buf[:s.reading_bytes], last_off) > 0 {
		return true
	}
	_, period := punctuation_pair(s.punctuation)
	last, _ := utf8.decode_rune(s.reading_buf[last_off:s.reading_bytes])
	return last == period
}


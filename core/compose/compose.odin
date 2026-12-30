package compose

// Composition and live-conversion state machine (design 7.1, 7.2, 7.3).
// Every transition updates `Compose` and returns an `Effect` telling the shell
// how many kana to insert or keep, and which UI/model actions to take.

MAX_READING   :: u16(64)
MAX_GEN       :: u32(0xFFFF_FFFF)
MAX_GEN_CANDS :: u8(5)

Mode :: enum u8 {
	Empty,
	Edit,
	Convert,
	Choose,
}

Commit_Result :: enum u8 {
	Confirmed, // insertion succeeded (or post-exception check confirmed the text is in the document)
	Failed,    // insertion failed before mutating the document; commit stays pending and retryable
	Unknown,   // insertion outcome indeterminate (or client switched); never retry blindly, no undo
}

Compose :: struct {
	mode:           Mode,
	live:           bool,
	secure:         bool,
	reading:        u16,  // kana in current composition (0..=64)
	settled:        u16,  // settled prefix of reading (0..=reading)
	gen:            u32,  // advances on every edit
	refined:        u32,  // generation whose model result is final, or 0
	held:           bool, // round 1 of this generation is kept, round 2 is running
	has_result:     bool, // a usable model result exists for this generation
	escaped:        bool, // live mode: first Escape showed raw kana; second clears
	undo:           u16,  // kana of the last confirmed Enter commit that can still be restored, or 0
	undoing:        bool, // two-step undo_begin / undo_done in progress
	pending_insert: u16,  // kana staged for insertion, awaiting client confirmation (0..=64)
	pending_undo:   bool, // true iff pending_insert came from Enter and may enable undo on confirm
	gen_cands:      u8,   // reading-verified generated candidates that joined the list for gen (0..=MAX_GEN_CANDS)
}

Effect :: struct {
	insert:     u16,
	keep:       u16,
	convert:    bool,
	request:    bool,
	second:     bool,
	apply:      bool,
	accepted:   bool, // true iff scores() / undo_begin() / undo_done() accepted the transition
	cancel:     bool,
	close_list: bool,
	pass:       bool,
	show_raw:   bool, // true when shell must display raw kana (entering classic Edit)
}

// Type `n` kana into the composition.
// In Convert/Choose, or when exceeding MAX_READING, commits the current composition first
// (refusing only if a previous commit is still unconfirmed).
@(raven_checked)
type_kana :: proc(s: ^Compose, n: u16) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if n == 0 || n > MAX_READING {
		return Effect{keep = s.reading}
	}
	commit_first := s.mode == .Convert || s.mode == .Choose || n > MAX_READING - s.reading
	if commit_first && s.pending_insert > 0 {
		return Effect{keep = s.reading}
	}
	eff := Effect{}
	s.undo = 0
	s.undoing = false
	s.pending_undo = false
	if commit_first {
		eff.insert = s.reading
		eff.close_list = s.mode == .Choose
		eff.cancel = true
		s.pending_insert = s.reading
		s.reading = n
		s.settled = 0
	} else {
		eff.cancel = s.reading > 0
		s.reading += n
	}
	s.mode = .Edit
	s.escaped = false
	if s.gen == MAX_GEN {
		s.gen = 1
	} else {
		s.gen += 1
	}
	s.refined = 0
	s.held = false
	s.has_result = false
	s.gen_cands = 0
	eff.keep = s.reading
	eff.convert = s.live && s.reading >= 2
	eff.request = s.reading >= 2
	return eff
}

// Erase one kana from the end of the composition. Passes through when empty or secure.
@(raven_checked)
erase :: proc(s: ^Compose) -> Effect {
	if s.secure || s.mode == .Empty {
		return Effect{pass = true}
	}
	eff := Effect{
		close_list = s.mode == .Choose,
		cancel     = true,
	}
	s.reading -= 1
	if s.settled > s.reading {
		s.settled = s.reading
	}
	s.escaped = false
	s.held = false
	s.has_result = false
	s.gen_cands = 0
	if s.reading == 0 {
		s.mode = .Empty
		s.refined = s.gen
	} else {
		s.mode = .Edit
		if s.gen == MAX_GEN {
			s.gen = 1
		} else {
			s.gen += 1
		}
		s.refined = 0
		eff.keep = s.reading
		eff.convert = s.live && s.reading >= 2
	}
	return eff
}

// Stage a commit of the current composition; undo becomes available only after commit_done(.Confirmed).
@(raven_checked)
enter :: proc(s: ^Compose) -> Effect {
	if s.secure || s.mode == .Empty {
		return Effect{pass = true}
	}
	if s.pending_insert > 0 {
		return Effect{keep = s.reading}
	}
	eff := Effect{
		insert     = s.reading,
		close_list = s.mode == .Choose,
		cancel     = true,
	}
	s.pending_insert = s.reading
	s.pending_undo = true
	s.reading = 0
	s.settled = 0
	s.mode = .Empty
	s.refined = s.gen
	s.held = false
	s.has_result = false
	s.escaped = false
	s.gen_cands = 0
	return eff
}

// Space key:
// - Live Edit -> Choose (finalizes held round 1 first)
// - Classic Edit -> Convert (uses arrived model result or finalizes held round 1)
// - Classic Convert -> Choose (finalizes held round 1 first)
// - Choose -> stays in Choose (shell advances focused candidate)
@(raven_checked)
space :: proc(s: ^Compose) -> Effect {
	if s.secure || s.mode == .Empty {
		return Effect{pass = true}
	}
	eff := Effect{keep = s.reading}
	if s.mode == .Edit {
		s.escaped = false
		if s.live {
			if s.held {
				s.refined = s.gen
				s.held = false
				eff.apply = true
				eff.cancel = true
			}
			s.mode = .Choose
			eff.convert = true
			return eff
		}
		eff.convert = true
		if s.held {
			s.refined = s.gen
			s.held = false
			eff.apply = true
			eff.cancel = true
		} else if s.refined == s.gen && s.has_result {
			eff.apply = true
		}
		s.mode = .Convert
		return eff
	}
	if s.mode == .Convert {
		if s.held {
			s.refined = s.gen
			s.held = false
			eff.apply = true
			eff.cancel = true
		}
		s.mode = .Choose
		return eff
	}
	return eff
}

// Confirm a candidate from the open candidate list and return to Edit (live) or Convert (classic).
@(raven_checked)
choose :: proc(s: ^Compose) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode != .Choose {
		return Effect{keep = s.reading}
	}
	if s.live {
		s.mode = .Edit
	} else {
		s.mode = .Convert
	}
	s.refined = s.gen
	return Effect{
		keep       = s.reading,
		cancel     = true,
		close_list = true,
	}
}

// Escape key:
// - Choose -> close list
// - Convert -> return to Edit (kana) with settled reset
// - Live Edit (first Escape) -> show raw kana with settled reset
// - Classic Edit or second live Escape -> clear composition
@(raven_checked)
escape :: proc(s: ^Compose) -> Effect {
	if s.secure || s.mode == .Empty {
		return Effect{pass = true}
	}
	if s.mode == .Choose {
		if s.live {
			s.mode = .Edit
		} else {
			s.mode = .Convert
		}
		return Effect{
			keep       = s.reading,
			close_list = true,
		}
	}
	if s.mode == .Convert {
		s.mode = .Edit
		s.settled = 0
		s.refined = s.gen
		s.held = false
		s.has_result = false
		s.escaped = true
		s.gen_cands = 0
		return Effect{
			keep   = s.reading,
			cancel = true,
		}
	}
	if s.live && !s.escaped {
		s.escaped = true
		s.settled = 0
		s.refined = s.gen
		s.held = false
		s.has_result = false
		s.gen_cands = 0
		return Effect{
			keep   = s.reading,
			cancel = true,
		}
	}
	s.reading = 0
	s.settled = 0
	s.mode = .Empty
	s.refined = s.gen
	s.held = false
	s.has_result = false
	s.escaped = false
	s.gen_cands = 0
	return Effect{cancel = true}
}

// Stage a commit and close composition on deactivation, mode change, or commitComposition:.
// Clears any saved undo state (including undo eligibility of an already-pending commit).
@(raven_checked)
finish :: proc(s: ^Compose) -> Effect {
	s.undo = 0
	s.undoing = false
	s.pending_undo = false
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode == .Empty || s.pending_insert > 0 {
		return Effect{keep = s.reading}
	}
	eff := Effect{
		insert     = s.reading,
		close_list = s.mode == .Choose,
		cancel     = true,
	}
	s.pending_insert = s.reading
	s.reading = 0
	s.settled = 0
	s.mode = .Empty
	s.refined = s.gen
	s.held = false
	s.has_result = false
	s.escaped = false
	s.gen_cands = 0
	return eff
}

// Advance the settled prefix boundary monotonically during live Edit.
@(raven_checked)
settle :: proc(s: ^Compose, boundary: u16) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode != .Edit || !s.live || s.escaped {
		return Effect{keep = s.reading}
	}
	if boundary > s.settled && boundary <= s.reading {
		s.settled = boundary
	}
	return Effect{keep = s.reading}
}

// Stage a commit of a leading `boundary` kana from the composition (cap at 40/48 kana, design 7.3).
@(raven_checked)
trim :: proc(s: ^Compose, boundary: u16) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode != .Edit || s.pending_insert > 0 || boundary == 0 || boundary > s.reading {
		return Effect{keep = s.reading}
	}
	eff := Effect{
		insert = boundary,
		cancel = true,
	}
	s.pending_insert = boundary
	s.pending_undo = false
	s.reading -= boundary
	if s.settled > boundary {
		s.settled -= boundary
	} else {
		s.settled = 0
	}
	s.held = false
	s.has_result = false
	s.escaped = false
	s.gen_cands = 0
	if s.reading == 0 {
		s.mode = .Empty
		s.refined = s.gen
	} else {
		if s.gen == MAX_GEN {
			s.gen = 1
		} else {
			s.gen += 1
		}
		s.refined = 0
		eff.keep = s.reading
		eff.convert = s.live && s.reading >= 2
		eff.request = s.reading >= 2
	}
	return eff
}

// Report the client outcome for a staged commit (`pending_insert > 0`).
// - Confirmed: clears pending_insert and offers undo iff this was an Enter commit with no later edit.
// - Failed: pre-mutation failure; keeps pending_insert intact for retry and offers no undo.
// - Unknown: indeterminate outcome or client switch; clears pending_insert without retry or undo.
@(raven_checked)
commit_done :: proc(s: ^Compose, status: Commit_Result) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.pending_insert == 0 {
		return Effect{keep = s.reading}
	}
	if status == .Failed {
		return Effect{keep = s.reading}
	}
	if status == .Confirmed && s.pending_undo {
		s.undo = s.pending_insert
	}
	s.pending_insert = 0
	s.pending_undo = false
	return Effect{keep = s.reading}
}

// Deliver a model scoring result for generation `gen`.
// Round 1 with `ok && again` holds round 1 and requests round 2 (`second = true`).
// Otherwise finalizes `gen`, applying the result (or held round 1) unless in classic Edit.
@(raven_checked)
scores :: proc(s: ^Compose, gen: u32, ok: bool, again: bool) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode == .Empty || s.mode == .Choose || gen == 0 || gen != s.gen || s.refined == s.gen {
		return Effect{keep = s.reading}
	}
	if !s.held && ok && again {
		s.held = true
		s.has_result = true
		return Effect{
			keep     = s.reading,
			second   = true,
			accepted = true,
		}
	}
	have_res := ok || s.held
	s.refined = s.gen
	s.held = false
	s.has_result = have_res
	show_now := have_res && !(s.mode == .Edit && !s.live)
	return Effect{
		keep     = s.reading,
		apply    = show_now,
		accepted = true,
	}
}

// Record `count` reading-verified generated candidates joining the candidate list for generation `gen`.
// Rejected in secure mode, Empty, Choose (list frozen), stale/finalized generations, out-of-range counts,
// or if generated candidates already joined this generation.
@(raven_checked)
add_generated :: proc(s: ^Compose, gen: u32, count: u8) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode == .Empty || s.mode == .Choose || gen == 0 || gen != s.gen || s.refined == s.gen {
		return Effect{keep = s.reading}
	}
	if count == 0 || count > MAX_GEN_CANDS || s.gen_cands > 0 {
		return Effect{keep = s.reading}
	}
	s.gen_cands = count
	return Effect{
		keep     = s.reading,
		accepted = true,
	}
}

// Record a pending-romaji edit (appending or erasing a pending byte without emitting kana).
// When composing, advances `gen` and drops held/cached model results so results from before
// the edit become stale (design 7.1, LT5).
@(raven_checked)
pending_edit :: proc(s: ^Compose) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode == .Empty {
		return Effect{}
	}
	if s.gen == MAX_GEN {
		s.gen = 1
	} else {
		s.gen += 1
	}
	s.refined = 0
	s.held = false
	s.has_result = false
	s.gen_cands = 0
	return Effect{
		keep   = s.reading,
		cancel = true,
	}
}

// Replace the last editable kana in place (e.g. applying JIS voicing ゛/゜ to the previous kana)
// without changing `reading` or losing text. Refuses outside Edit, when empty, or when the last
// kana is already settled.
@(raven_checked)
replace_last :: proc(s: ^Compose) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode != .Edit || s.settled >= s.reading {
		return Effect{keep = s.reading}
	}
	s.escaped = false
	if s.gen == MAX_GEN {
		s.gen = 1
	} else {
		s.gen += 1
	}
	s.refined = 0
	s.held = false
	s.has_result = false
	s.gen_cands = 0
	return Effect{
		keep     = s.reading,
		convert  = s.live && s.reading >= 2,
		request  = s.reading >= 2,
		accepted = true,
		cancel   = true,
	}
}

// Begin one-shot undo (Control + Backspace after a commit).
// Returns accepted = true and keep = s.undo iff undo entered `undoing`.
@(raven_checked)
undo_begin :: proc(s: ^Compose) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode != .Empty || s.undo == 0 || s.undoing {
		return Effect{keep = s.reading}
	}
	s.undoing = true
	return Effect{
		keep     = s.undo,
		accepted = true,
	}
}

// Complete one-shot undo with whether the client accepted the replacement and read-back matched.
// Returns accepted = true iff an outstanding undo_begin was completed and restored the composition.
@(raven_checked)
undo_done :: proc(s: ^Compose, ok: bool) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if !s.undoing {
		return Effect{keep = s.reading}
	}
	restored := s.undo
	s.undo = 0
	s.undoing = false
	if !ok {
		return Effect{}
	}
	s.mode = .Edit
	s.reading = restored
	if s.gen == MAX_GEN {
		s.gen = 1
	} else {
		s.gen += 1
	}
	s.refined = 0
	return Effect{
		keep     = s.reading,
		convert  = s.live && s.reading >= 2,
		request  = s.reading >= 2,
		accepted = true,
	}
}

// Enter or leave macOS secure input mode. Entering clears any unconfirmed pending commit without
// retrying under secure input, and otherwise flushes an open composition once.
@(raven_checked)
set_secure :: proc(s: ^Compose, on: bool) -> Effect {
	if on {
		eff := Effect{pass = true}
		if s.reading > 0 {
			if s.pending_insert == 0 {
				eff.insert = s.reading
			}
			eff.close_list = s.mode == .Choose
			eff.cancel = true
			s.reading = 0
			s.settled = 0
			s.mode = .Empty
			s.refined = s.gen
			s.held = false
			s.has_result = false
			s.escaped = false
			s.gen_cands = 0
		}
		s.undo = 0
		s.undoing = false
		s.pending_insert = 0
		s.pending_undo = false
		s.secure = true
		return eff
	}
	s.secure = false
	return Effect{keep = s.reading}
}

// Switch between live conversion (`on = true`) and classic conversion (`on = false`).
@(raven_checked)
set_live :: proc(s: ^Compose, on: bool) -> Effect {
	if s.secure {
		s.live = on
		return Effect{pass = true}
	}
	if s.live == on {
		return Effect{keep = s.reading}
	}
	s.live = on
	if s.mode == .Empty {
		return Effect{}
	}
	if on {
		if s.mode == .Convert {
			s.mode = .Edit
			return Effect{
				keep    = s.reading,
				convert = s.reading >= 2,
			}
		}
		if s.mode == .Edit && !s.escaped {
			return Effect{
				keep    = s.reading,
				convert = s.reading >= 2,
				apply   = s.refined == s.gen && s.has_result,
			}
		}
	} else if s.mode == .Edit {
		return Effect{
			keep     = s.reading,
			show_raw = true,
		}
	}
	return Effect{keep = s.reading}
}

// Invalidate saved undo state when a new input begins (such as a pending romaji byte)
// before any kana is emitted (LP4).
@(raven_checked)
cancel_undo :: proc(s: ^Compose) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	s.undo = 0
	s.undoing = false
	s.pending_undo = false
	return Effect{keep = s.reading}
}

// Discard an active composition whose initial mark was definitively refused by the client (LP2).
// Refuses to drop a staged pending commit (`pending_insert > 0`).
@(raven_checked)
abort_mark :: proc(s: ^Compose) -> Effect {
	if s.secure {
		return Effect{pass = true}
	}
	if s.mode == .Empty || s.pending_insert > 0 {
		return Effect{keep = s.reading}
	}
	eff := Effect{
		close_list = s.mode == .Choose,
		cancel     = true,
	}
	s.reading = 0
	s.settled = 0
	s.mode = .Empty
	s.refined = s.gen
	s.held = false
	s.has_result = false
	s.escaped = false
	s.gen_cands = 0
	return eff
}

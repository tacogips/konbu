package fix

// Correction flow state machine (design 10.3).
// Manages batching of sentence checks, findings navigation, verified
// single/bulk replacement, and revert.

MAX_FINDINGS         :: u8(32)
MAX_BATCHES_PER_PART :: u8(32)
MAX_PARTS            :: u16(2000)
MAX_SESSION          :: u32(0xFFFF_FFFF)

Phase :: enum u8 {
	Idle,
	Checking,
	Showing,
	Applying,
}

Next :: enum u8 {
	Ignore,
	Publish,
	Finished,
}

Dir :: enum u8 {
	Prev,
	Next,
}

Apply_Mode :: enum u8 {
	None,
	One,
	All_Eligible,
	Revert,
}

Step :: enum u8 {
	None,
	Verify,
	Replace,
	Done,
	Failed,
}

Fix :: struct {
	phase:           Phase,
	count:           u8,
	cursor:          u8,
	target:          u8,
	eligible:        u32,
	applied:         u32,
	skipped:         u32,
	pending:         u32,        // eligible findings not yet applied or skipped
	session:         u32,
	batch:           u16,        // number of the batch whose result is awaited (0 when not checking)
	part:            u16,        // sentences done
	parts:           u16,        // sentences in total
	missed:          u16,        // batches without a result
	in_part:         u8,         // batches completed in the current sentence (0..<32 while checking)
	apply_mode:      Apply_Mode, // active apply/revert kind while phase == .Applying
	ready:           bool,       // true only after verified(true) for current target
	target_eligible: bool,       // cached has_bit(eligible, target) while phase == .Applying
}

// Compute 2^idx for 0 <= idx < 32 using constant multipliers.
@(private)
@(raven_checked)
bit_of :: proc(idx: u8) -> u32 {
	v := u32(1)
	k := idx
	if k >= 16 {
		v *= 65536
		k -= 16
	}
	if k >= 8 {
		v *= 256
		k -= 8
	}
	if k >= 4 {
		v *= 16
		k -= 4
	}
	if k >= 2 {
		v *= 4
		k -= 2
	}
	if k >= 1 {
		v *= 2
	}
	return v
}

// Return whether bit `idx` (0 <= idx < 32) is set in `mask`.
@(private)
@(raven_checked)
has_bit :: proc(mask: u32, idx: u8) -> bool {
	m := mask
	k := idx
	if k >= 16 {
		m /= 65536
		k -= 16
	}
	if k >= 8 {
		m /= 256
		k -= 8
	}
	if k >= 4 {
		m /= 16
		k -= 4
	}
	if k >= 2 {
		m /= 4
		k -= 2
	}
	if k >= 1 {
		m /= 2
	}
	return (m % 2) != 0
}

// Keep only the low `count` bits of `mask` (0 <= count <= 32).
@(private)
@(raven_checked)
mask_low :: proc(mask: u32, count: u8) -> u32 {
	if count >= MAX_FINDINGS {
		return mask
	}
	hi := mask
	k := count
	if k >= 16 {
		hi /= 65536
		k -= 16
	}
	if k >= 8 {
		hi /= 256
		k -= 8
	}
	if k >= 4 {
		hi /= 16
		k -= 4
	}
	if k >= 2 {
		hi /= 4
		k -= 2
	}
	if k >= 1 {
		hi /= 2
	}
	k = count
	if k >= 16 {
		hi *= 65536
		k -= 16
	}
	if k >= 8 {
		hi *= 256
		k -= 8
	}
	if k >= 4 {
		hi *= 16
		k -= 4
	}
	if k >= 2 {
		hi *= 4
		k -= 2
	}
	if k >= 1 {
		hi *= 2
	}
	return mask - hi
}

// Return the lowest set bit index in `mask` (0..<32), or MAX_FINDINGS if mask == 0.
@(private)
@(raven_checked)
first_bit :: proc(mask: u32) -> u8 {
	if mask == 0 {
		return MAX_FINDINGS
	}
	m := mask
	idx := u8(0)
	if m % 65536 == 0 {
		idx += 16
		m /= 65536
	}
	if m % 256 == 0 {
		idx += 8
		m /= 256
	}
	if m % 16 == 0 {
		idx += 4
		m /= 16
	}
	if m % 4 == 0 {
		idx += 2
		m /= 4
	}
	if m % 2 == 0 {
		idx += 1
	}
	return idx
}

// Start a new check over `parts` sentences. Valid only from Idle with 1 <= parts <= MAX_PARTS.
// Returns true when the check started and the shell should publish batch 1 for `s.session`.
@(raven_checked)
begin :: proc(s: ^Fix, parts: u16) -> bool {
	if s.phase != .Idle || parts == 0 || parts > MAX_PARTS {
		return false
	}
	if s.session == MAX_SESSION {
		s.session = 1
	} else {
		s.session += 1
	}
	s.phase = .Checking
	s.count = 0
	s.cursor = 0
	s.target = 0
	s.eligible = 0
	s.applied = 0
	s.skipped = 0
	s.pending = 0
	s.batch = 1
	s.part = 0
	s.parts = parts
	s.missed = 0
	s.in_part = 0
	s.apply_mode = .None
	s.ready = false
	s.target_eligible = false
	return true
}

// Deliver a batch result for `(session, batch)`.
// Stale sessions or out-of-order batches are ignored.
// Enforces at most MAX_BATCHES_PER_PART (32) batches per sentence.
@(raven_checked)
batch_done :: proc(s: ^Fix, session: u32, batch: u16, ok: bool, last_of_part: bool) -> Next {
	if s.phase != .Checking || session == 0 || session != s.session || batch == 0 || batch != s.batch {
		return .Ignore
	}
	if !ok {
		s.missed += 1
	}
	s.in_part += 1
	if last_of_part || s.in_part >= MAX_BATCHES_PER_PART {
		s.part += 1
		s.in_part = 0
		if s.part >= s.parts {
			s.phase = .Showing
			s.batch = 0
			return .Finished
		}
	}
	s.batch += 1
	return .Publish
}

// Stop checking early (15 s budget reached, model went Off, or model changed).
// Transitions to Showing so the shell can call `found` with accumulated findings.
@(raven_checked)
cut :: proc(s: ^Fix) -> bool {
	if s.phase != .Checking {
		return false
	}
	s.phase = .Showing
	s.batch = 0
	return true
}

// Record the collected findings after Checking finishes or is cut.
// If count == 0, transitions to Idle; otherwise populates count and eligible mask in Showing.
@(raven_checked)
found :: proc(s: ^Fix, count: u8, eligible: u32) -> bool {
	if s.phase != .Showing || s.count != 0 || count > MAX_FINDINGS {
		return false
	}
	if count == 0 {
		s.phase = .Idle
		return true
	}
	s.count = count
	s.cursor = 0
	s.target = 0
	s.eligible = mask_low(eligible, count)
	s.pending = s.eligible
	s.applied = 0
	s.skipped = 0
	s.target_eligible = false
	return true
}

// Move the panel cursor to the previous or next finding while Showing.
@(raven_checked)
move :: proc(s: ^Fix, dir: Dir) -> bool {
	if s.phase != .Showing || s.count == 0 {
		return false
	}
	old := s.cursor
	switch dir {
	case .Prev:
		if s.cursor == 0 {
			s.cursor = s.count - 1
		} else {
			s.cursor -= 1
		}
	case .Next:
		if s.cursor + 1 >= s.count {
			s.cursor = 0
		} else {
			s.cursor += 1
		}
	}
	return s.cursor != old
}

// Start applying the currently focused finding (with user-selected alternative).
// Always asks the shell to verify read-back first.
@(raven_checked)
apply_one :: proc(s: ^Fix) -> Step {
	if s.phase != .Showing || s.count == 0 {
		return .None
	}
	if has_bit(s.applied + s.skipped, s.cursor) {
		return .None
	}
	s.phase = .Applying
	s.target = s.cursor
	s.apply_mode = .One
	s.ready = false
	s.target_eligible = has_bit(s.eligible, s.cursor)
	return .Verify
}

// Start applying all eligible findings that have not yet been applied or skipped.
// Always asks the shell to verify the first pending eligible finding first.
@(raven_checked)
apply_all_eligible :: proc(s: ^Fix) -> Step {
	if s.phase != .Showing || s.count == 0 {
		return .None
	}
	idx := first_bit(s.pending)
	if idx >= s.count {
		return .None
	}
	s.phase = .Applying
	s.target = idx
	s.apply_mode = .All_Eligible
	s.ready = false
	s.target_eligible = true
	return .Verify
}

// Deliver the pre-replacement read-back verification result for `s.target`.
// Only `ok == true` permits a subsequent `replaced` call for this target.
@(raven_checked)
verified :: proc(s: ^Fix, ok: bool) -> Step {
	if s.phase != .Applying || s.ready {
		return .None
	}
	if ok {
		s.ready = true
		return .Replace
	}
	if s.apply_mode != .Revert {
		bit := bit_of(s.target)
		s.skipped += bit
		if s.target_eligible {
			s.pending -= bit
		}
	}
	s.phase = .Showing
	s.apply_mode = .None
	s.ready = false
	s.target_eligible = false
	return .Failed
}

// Deliver the replacement and post-read-back result for `s.target`.
// Requires `verified(true)` to have succeeded for this target in the same step.
@(raven_checked)
replaced :: proc(s: ^Fix, ok: bool) -> Step {
	if s.phase != .Applying || !s.ready || s.apply_mode == .None {
		return .None
	}
	s.ready = false
	bit := bit_of(s.target)
	if !ok {
		if s.apply_mode != .Revert {
			s.skipped += bit
			if s.target_eligible {
				s.pending -= bit
			}
		}
		s.phase = .Showing
		s.apply_mode = .None
		s.target_eligible = false
		return .Failed
	}
	if s.apply_mode == .One {
		s.applied += bit
		if s.target_eligible {
			s.pending -= bit
		}
		s.phase = .Showing
		s.apply_mode = .None
		s.target_eligible = false
		return .Done
	}
	next_mask := u32(0)
	if s.apply_mode == .All_Eligible {
		s.applied += bit
		s.pending -= bit
		next_mask = s.pending
	} else {
		s.applied -= bit
		if s.target_eligible {
			s.pending += bit
		}
		next_mask = s.applied
	}
	next := first_bit(next_mask)
	if next < s.count {
		s.target = next
		if s.apply_mode == .Revert {
			s.target_eligible = has_bit(s.eligible, next)
		} else {
			s.target_eligible = true
		}
		return .Verify
	}
	s.phase = .Showing
	s.apply_mode = .None
	s.target_eligible = false
	return .Done
}

// Start reverting all currently applied findings, with read-back before each restore.
@(raven_checked)
revert :: proc(s: ^Fix) -> Step {
	if s.phase != .Showing || s.count == 0 {
		return .None
	}
	idx := first_bit(s.applied)
	if idx >= s.count {
		return .None
	}
	s.phase = .Applying
	s.target = idx
	s.apply_mode = .Revert
	s.ready = false
	s.target_eligible = has_bit(s.eligible, idx)
	return .Verify
}

// End the correction flow (Escape, typed key, focus change, or selection change).
// Preserves `session` so late batches from the ended check remain stale.
// Returns true if a check batch was in flight and should be cancelled.
@(raven_checked)
end :: proc(s: ^Fix) -> bool {
	was_checking := s.phase == .Checking
	s.phase = .Idle
	s.count = 0
	s.cursor = 0
	s.target = 0
	s.eligible = 0
	s.applied = 0
	s.skipped = 0
	s.pending = 0
	s.batch = 0
	s.part = 0
	s.parts = 0
	s.missed = 0
	s.in_part = 0
	s.apply_mode = .None
	s.ready = false
	s.target_eligible = false
	return was_checking
}

#+test
package fix

import "core:testing"

@(test)
test_check_batches_and_part_cap :: proc(t: ^testing.T) {
	s: Fix
	testing.expect_value(t, begin(&s, 0), false)
	testing.expect_value(t, begin(&s, MAX_PARTS + 1), false)
	testing.expect_value(t, begin(&s, 2), true)
	testing.expect_value(t, s.phase, Phase.Checking)
	testing.expect_value(t, s.session, u32(1))
	testing.expect_value(t, s.batch, u16(1))
	testing.expect_value(t, begin(&s, 1), false)

	// Stale session or out-of-order batch is ignored.
	testing.expect_value(t, batch_done(&s, 0, 1, true, false), Next.Ignore)
	testing.expect_value(t, batch_done(&s, 2, 1, true, false), Next.Ignore)
	testing.expect_value(t, batch_done(&s, 1, 2, true, false), Next.Ignore)
	testing.expect_value(t, s.batch, u16(1))
	testing.expect_value(t, s.missed, u16(0))

	// First part hits the 32-batch cap even with last_of_part == false.
	for i := u16(1); i <= u16(MAX_BATCHES_PER_PART); i += 1 {
		ok := (i % 5) != 0
		res := batch_done(&s, 1, i, ok, false)
		testing.expect_value(t, res, Next.Publish)
	}
	testing.expect_value(t, s.part, u16(1))
	testing.expect_value(t, s.in_part, u8(0))
	testing.expect_value(t, s.batch, u16(33))
	testing.expect_value(t, s.missed, u16(6))

	// Second part finishes on last_of_part == true.
	testing.expect_value(t, batch_done(&s, 1, 33, false, true), Next.Finished)
	testing.expect_value(t, s.phase, Phase.Showing)
	testing.expect_value(t, s.batch, u16(0))
	testing.expect_value(t, s.part, u16(2))
	testing.expect_value(t, s.missed, u16(7))

	// Further batches after finish are ignored.
	testing.expect_value(t, batch_done(&s, 1, 34, true, true), Next.Ignore)
}

@(test)
test_cut_and_session_wrap :: proc(t: ^testing.T) {
	s := Fix{session = MAX_SESSION}
	testing.expect_value(t, cut(&s), false)
	testing.expect_value(t, begin(&s, MAX_PARTS), true)
	testing.expect_value(t, s.session, u32(1))

	testing.expect_value(t, batch_done(&s, 1, 1, true, true), Next.Publish)
	testing.expect_value(t, cut(&s), true)
	testing.expect_value(t, s.phase, Phase.Showing)
	testing.expect_value(t, s.batch, u16(0))
	testing.expect_value(t, s.part, u16(1))
	testing.expect_value(t, s.parts, MAX_PARTS)

	// Zero findings returns to Idle.
	testing.expect_value(t, found(&s, 0, 0xFFFF_FFFF), true)
	testing.expect_value(t, s.phase, Phase.Idle)
}

@(test)
test_apply_one_all_eligible_and_revert :: proc(t: ^testing.T) {
	s: Fix
	testing.expect_value(t, begin(&s, 1), true)
	testing.expect_value(t, batch_done(&s, 1, 1, true, true), Next.Finished)

	// Mask bits above count are cleared by found.
	testing.expect_value(t, found(&s, MAX_FINDINGS + 1, 0xFFFF_FFFF), false)
	testing.expect_value(t, found(&s, 4, 0xFFFF_FFF5), true) // low 4 bits of 0x5 = {0, 2}
	testing.expect_value(t, s.eligible, u32(5))
	testing.expect_value(t, s.pending, u32(5))

	// Navigation wraps around.
	testing.expect_value(t, move(&s, .Prev), true)
	testing.expect_value(t, s.cursor, u8(3))
	testing.expect_value(t, move(&s, .Next), true)
	testing.expect_value(t, s.cursor, u8(0))
	testing.expect_value(t, move(&s, .Next), true)
	testing.expect_value(t, s.cursor, u8(1))

	// Apply non-eligible finding 1 via apply_one: must verify before replace.
	testing.expect_value(t, replaced(&s, true), Step.None)
	testing.expect_value(t, apply_one(&s), Step.Verify)
	testing.expect_value(t, s.target, u8(1))
	testing.expect_value(t, replaced(&s, true), Step.None) // not verified yet
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, verified(&s, true), Step.None) // already verified
	testing.expect_value(t, replaced(&s, true), Step.Done)
	testing.expect_value(t, s.applied, u32(2))
	testing.expect_value(t, s.pending, u32(5))
	// Cannot re-apply already applied finding.
	testing.expect_value(t, apply_one(&s), Step.None)

	// Apply all eligible touches only {0, 2} in order.
	testing.expect_value(t, apply_all_eligible(&s), Step.Verify)
	testing.expect_value(t, s.target, u8(0))
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, replaced(&s, true), Step.Verify)
	testing.expect_value(t, s.target, u8(2))
	testing.expect_value(t, verified(&s, false), Step.Failed)
	testing.expect_value(t, s.phase, Phase.Showing)
	testing.expect_value(t, s.applied, u32(3))  // {0, 1}
	testing.expect_value(t, s.skipped, u32(4))  // {2}
	testing.expect_value(t, s.pending, u32(0))
	testing.expect_value(t, apply_all_eligible(&s), Step.None)

	// Revert restores {0, 1} in order; bit 0 returns to pending, bit 1 does not.
	testing.expect_value(t, revert(&s), Step.Verify)
	testing.expect_value(t, s.target, u8(0))
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, replaced(&s, true), Step.Verify)
	testing.expect_value(t, s.target, u8(1))
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, replaced(&s, true), Step.Done)
	testing.expect_value(t, s.applied, u32(0))
	testing.expect_value(t, s.skipped, u32(4))
	testing.expect_value(t, s.pending, u32(1)) // bit 0 restored; bit 2 stays skipped
}

@(test)
test_high_bits_and_end_preserves_session :: proc(t: ^testing.T) {
	s: Fix
	testing.expect_value(t, begin(&s, 1), true)
	testing.expect_value(t, batch_done(&s, 1, 1, true, true), Next.Finished)
	testing.expect_value(t, found(&s, 32, 0x8001_0000), true) // bits 16 and 31
	testing.expect_value(t, s.eligible, u32(0x8001_0000))

	testing.expect_value(t, apply_all_eligible(&s), Step.Verify)
	testing.expect_value(t, s.target, u8(16))
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, replaced(&s, true), Step.Verify)
	testing.expect_value(t, s.target, u8(31))
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, replaced(&s, false), Step.Failed)
	testing.expect_value(t, s.applied, u32(0x0001_0000))
	testing.expect_value(t, s.skipped, u32(0x8000_0000))
	testing.expect_value(t, s.pending, u32(0))

	// Empty pending mask at count == MAX_FINDINGS (32) returns .None.
	testing.expect_value(t, apply_all_eligible(&s), Step.None)

	// Failed revert does not mark applied finding as skipped.
	testing.expect_value(t, revert(&s), Step.Verify)
	testing.expect_value(t, verified(&s, false), Step.Failed)
	testing.expect_value(t, s.applied, u32(0x0001_0000))
	testing.expect_value(t, s.skipped, u32(0x8000_0000))

	// Successful revert clears applied to 0; empty applied mask at count == 32 returns .None.
	testing.expect_value(t, revert(&s), Step.Verify)
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, replaced(&s, true), Step.Done)
	testing.expect_value(t, s.applied, u32(0))
	testing.expect_value(t, s.pending, u32(0x0001_0000))
	testing.expect_value(t, revert(&s), Step.None)

	// End cancels and prevents further replacements while keeping session monotonic.
	testing.expect_value(t, end(&s), false)
	testing.expect_value(t, s.phase, Phase.Idle)
	testing.expect_value(t, s.session, u32(1))
	testing.expect_value(t, apply_one(&s), Step.None)
	testing.expect_value(t, revert(&s), Step.None)

	// New check gets session 2; late batch from session 1 is ignored.
	testing.expect_value(t, begin(&s, 1), true)
	testing.expect_value(t, s.session, u32(2))
	testing.expect_value(t, batch_done(&s, 1, 1, true, true), Next.Ignore)
	testing.expect_value(t, end(&s), true)
}

@(test)
test_phase_guards_single_finding_and_end_during_apply :: proc(t: ^testing.T) {
	s: Fix
	testing.expect_value(t, begin(&s, 2), true)

	// Apply-phase transitions are no-ops during Checking.
	testing.expect_value(t, move(&s, .Next), false)
	testing.expect_value(t, apply_one(&s), Step.None)
	testing.expect_value(t, apply_all_eligible(&s), Step.None)
	testing.expect_value(t, verified(&s, true), Step.None)
	testing.expect_value(t, replaced(&s, true), Step.None)
	testing.expect_value(t, revert(&s), Step.None)

	// Cut to Showing(count == 0): apply transitions are still no-ops until found().
	testing.expect_value(t, cut(&s), true)
	testing.expect_value(t, move(&s, .Prev), false)
	testing.expect_value(t, apply_one(&s), Step.None)
	testing.expect_value(t, apply_all_eligible(&s), Step.None)
	testing.expect_value(t, revert(&s), Step.None)

	// Single non-eligible finding: move returns false, apply_all_eligible returns None.
	testing.expect_value(t, found(&s, 1, 0), true)
	testing.expect_value(t, move(&s, .Prev), false)
	testing.expect_value(t, move(&s, .Next), false)
	testing.expect_value(t, s.cursor, u8(0))
	testing.expect_value(t, apply_all_eligible(&s), Step.None)

	// Check-phase transitions are no-ops during Applying; end resets cleanly.
	testing.expect_value(t, apply_one(&s), Step.Verify)
	testing.expect_value(t, verified(&s, true), Step.Replace)
	testing.expect_value(t, begin(&s, 1), false)
	testing.expect_value(t, batch_done(&s, 1, 1, true, true), Next.Ignore)
	testing.expect_value(t, cut(&s), false)
	testing.expect_value(t, found(&s, 1, 1), false)
	testing.expect_value(t, end(&s), false)
	testing.expect_value(t, s.phase, Phase.Idle)
	testing.expect_value(t, s.ready, false)
	testing.expect_value(t, s.apply_mode, Apply_Mode.None)
	testing.expect_value(t, s.session, u32(1))
	testing.expect_value(t, replaced(&s, true), Step.None)
}

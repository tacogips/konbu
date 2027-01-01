package choice

import "raven:spec"

// Bounds established by design-docs/own-choices.md §2, §4, §5.
MAX_ITEMS     :: u32(32)
MAX_ENTRIES   :: u32(2048)
MAX_WEIGHT    :: u32(16)
WEIGHT_STEP   :: u32(4)
MAX_CLOCK     :: u32(268435455) // 2^28 - 1
MAX_STAMP     :: u32(16777215)  // 2^24 - 1
MAX_AGE_SHIFT :: u32(5)

// Integer scale: 1 nat = 5,000 units of rank.mix (gap), 500 units of lp500/cost (shift).
GAP_NAME        :: i64(30000) // 6 nats
GAP_FEWER_KANJI :: i64(30000) // 6 nats
GAP_MORE_KANJI  :: i64(15000) // 3 nats
GAP_OTHER       :: i64(30000) // 6 nats
GAP_OTHER_CTX   :: i64(5000)  // 1 nat
SHIFT_NARROW    :: i64(500)   // 1 nat
SHIFT_WIDE      :: i64(2000)  // 4 nats

NOMODEL_COST_LIMIT :: i64(1500)

// Difference kind between candidate X and baseline B (design-docs/own-choices.md §1).
KIND_NAME        :: u8(0) // each span is a proper noun in both
KIND_FEWER_KANJI :: u8(1) // in each span K(X) is a subsequence of K(B)
KIND_MORE_KANJI  :: u8(2) // in each span K(X) or K(B) is a subsequence of the other
KIND_OTHER       :: u8(3) // everything else

// One candidate input to the pure own-choice preference rule.
// For model ranking, `gap` is in 5,000/nat units and `shift` is in 500/nat units.
// For no-model ranking, `gap` holds `cost(X) - cost(B)`.
Item :: struct {
	eligible: bool,
	kind:     u8,
	gap:      i64,
	shift:    i64,
	gain:     i64,
}

// Maximum allowed gap for `kind` under document-context and list-ordering flags (design-docs/own-choices.md §1, §8).
@(raven_checked)
gap_limit :: proc(kind: u8, has_context: bool, for_list: bool) -> i64 {
	if kind == KIND_NAME {
		return GAP_NAME
	}
	if kind == KIND_FEWER_KANJI {
		return GAP_FEWER_KANJI
	}
	if kind == KIND_MORE_KANJI {
		return GAP_MORE_KANJI
	}
	if has_context && !for_list {
		return GAP_OTHER_CTX
	}
	return GAP_OTHER
}

// Maximum allowed shift for `kind` and isolated-word flag (design-docs/own-choices.md §1).
@(raven_checked)
shift_limit :: proc(kind: u8, alone: bool) -> i64 {
	if alone || kind == KIND_NAME {
		return SHIFT_WIDE
	}
	return SHIFT_NARROW
}

// True iff `item` qualifies to replace or rank above B under the model rule (design-docs/own-choices.md §1, §8).
@(raven_checked)
qualifies :: proc(item: Item, has_context: bool, alone: bool, for_list: bool) -> bool {
	if !item.eligible || item.gain <= 0 {
		return false
	}
	if item.gap > gap_limit(item.kind, has_context, for_list) {
		return false
	}
	if item.shift > shift_limit(item.kind, alone) {
		return false
	}
	return true
}

// Select the winning candidate index among `items` relative to baseline `base_idx`.
// Returns `base_idx` when no candidate qualifies or `len(items) > MAX_ITEMS`.
// Maximizes `gain`, then minimizes `gap`, then chooses the lower index.
@(raven_checked)
pick :: proc(items: []Item, base_idx: u32, has_context: bool, alone: bool) -> u32 {
	n := u32(len(items))
	if n == 0 || n > MAX_ITEMS || base_idx >= n {
		return base_idx
	}
	best_idx := base_idx
	best_gain: i64 = 0
	best_gap: i64 = 0
	found := false
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		if i != base_idx {
			it := items[i]
			if qualifies(it, has_context, alone, false) {
				if !found || it.gain > best_gain || (it.gain == best_gain && it.gap < best_gap) {
					best_idx = i
					best_gain = it.gain
					best_gap = it.gap
					found = true
				}
			}
		}
		i += 1
	}
	return best_idx
}

// True iff `item` qualifies under the dictionary-only (no-model) rule (design-docs/own-choices.md §1, §8).
// `item.gap` holds `cost(X) - cost(B)`.
@(raven_checked)
qualifies_no_model :: proc(item: Item, one_seg: bool, for_list: bool) -> bool {
	if !item.eligible || item.gain <= 0 {
		return false
	}
	if item.gap > NOMODEL_COST_LIMIT {
		return false
	}
	if !for_list && !one_seg && item.kind != KIND_NAME && item.kind != KIND_FEWER_KANJI && item.kind != KIND_MORE_KANJI {
		return false
	}
	return true
}

// Select the winning candidate index without a model (design-docs/own-choices.md §1).
// Returns `base_idx` when no candidate qualifies or `len(items) > MAX_ITEMS`.
@(raven_checked)
pick_no_model :: proc(items: []Item, base_idx: u32, one_seg: bool) -> u32 {
	n := u32(len(items))
	if n == 0 || n > MAX_ITEMS || base_idx >= n {
		return base_idx
	}
	best_idx := base_idx
	best_gain: i64 = 0
	best_cost: i64 = 0
	found := false
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		if i != base_idx {
			it := items[i]
			if qualifies_no_model(it, one_seg, false) {
				if !found || it.gain > best_gain || (it.gain == best_gain && it.gap < best_cost) {
					best_idx = i
					best_gain = it.gain
					best_cost = it.gap
					found = true
				}
			}
		}
		i += 1
	}
	return best_idx
}

// Boost weight on a hand choice: min(16, w + 4). Result is always in 4..16.
@(raven_checked)
boost_weight :: proc(w: u32) -> u32 {
	if w >= MAX_WEIGHT {
		return MAX_WEIGHT
	}
	nw := w + WEIGHT_STEP
	if nw > MAX_WEIGHT {
		return MAX_WEIGHT
	}
	return nw
}

// Decay rival weight on a hand choice: w / 2. Result 0 removes the entry.
@(raven_checked)
decay_weight :: proc(w: u32) -> u32 {
	c := w
	if c > MAX_WEIGHT {
		c = MAX_WEIGHT
	}
	return c >> 1
}

// Advance the monotonic choice clock, saturating at MAX_CLOCK = 2^28 - 1.
@(raven_checked)
advance_clock :: proc(clock: u32) -> u32 {
	if clock >= MAX_CLOCK {
		return MAX_CLOCK
	}
	return clock + 1
}

// Convert a choice clock to its 24-bit stamp (clock >> 4, strictly < 2^24).
@(raven_checked)
clock_stamp :: proc(clock: u32) -> u32 {
	c := clock
	if c > MAX_CLOCK {
		c = MAX_CLOCK
	}
	return c >> 4
}

// Pack weight (high 8 bits, clamped to 16) and 24-bit stamp (low 24 bits) into u32.
@(raven_checked)
pack_meta :: proc(weight: u32, stamp: u32) -> u32 {
	w := weight
	if w > MAX_WEIGHT {
		w = MAX_WEIGHT
	}
	st := stamp
	if st > MAX_STAMP {
		st = MAX_STAMP
	}
	return (w << 24) | st
}

// Unpack weight from packed entry metadata.
@(raven_checked)
unpack_weight :: proc(meta: u32) -> u32 {
	return meta >> 24
}

// Unpack 24-bit stamp from packed entry metadata.
@(raven_checked)
unpack_stamp :: proc(meta: u32) -> u32 {
	return meta & 0xFFFFFF // MAX_STAMP: the 24 bits below the weight
}

// Aged weight for eviction: w >> min((now_stamp - stamp) >> 8, 5).
// Because stamp = clock >> 4, dividing stamp age by 256 (>> 8) divides choice age by 4,096.
@(raven_checked)
aged_weight :: proc(weight: u32, stamp: u32, now_clock: u32) -> u32 {
	w := weight
	if w > MAX_WEIGHT {
		w = MAX_WEIGHT
	}
	now_st := clock_stamp(now_clock)
	age_st: u32 = 0
	if stamp < now_st {
		age_st = now_st - stamp
	}
	sh := age_st >> 8
	if sh > MAX_AGE_SHIFT {
		sh = MAX_AGE_SHIFT
	}
	return w >> sh
}

// Select the entry index to evict among `count` entries (1 <= count <= MAX_ENTRIES).
// Minimizes (aged_weight, stamp, fingerprint) lexicographically.
@(raven_checked)
evict_pick :: proc(fps: []u64, metas: []u32, count: u32, now_clock: u32) -> u32 {
	if count == 0 || count > u32(len(fps)) || count > u32(len(metas)) {
		return 0
	}
	best_idx: u32 = 0
	m0 := metas[0]
	best_aw := aged_weight(unpack_weight(m0), unpack_stamp(m0), now_clock)
	best_st := unpack_stamp(m0)
	best_fp := fps[0]
	i: u32 = 1
	for i < count {
		spec.decreases(count - i)
		m := metas[i]
		st := unpack_stamp(m)
		aw := aged_weight(unpack_weight(m), st, now_clock)
		fp := fps[i]
		better := false
		if aw < best_aw {
			better = true
		} else if aw == best_aw {
			if st < best_st {
				better = true
			} else if st == best_st && fp < best_fp {
				better = true
			}
		}
		if better {
			best_idx = i
			best_aw = aw
			best_st = st
			best_fp = fp
		}
		i += 1
	}
	return best_idx
}

// Resulting entry count after inserting one word into a store of `count` entries.
// Always stays <= MAX_ENTRIES (2,048).
@(raven_checked)
next_count :: proc(count: u32, existed: bool) -> u32 {
	c := count
	if c > MAX_ENTRIES {
		c = MAX_ENTRIES
	}
	if existed || c >= MAX_ENTRIES {
		return c
	}
	return c + 1
}

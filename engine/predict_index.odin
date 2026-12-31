package engine

import "base:runtime"
import "core:bytes"
import "core:unicode/utf8"
import "konbu:core/kana"
import "konbu:dictfile"

// Reading-prefix index for bounded-work word prediction over a borrowed `dictfile.View`.
// Precomputes top-K lowest-cost strict completions for 1-kana and 2-kana prefixes in a single
// sequential pass over the dictionary, and uses O(log B) prefix iteration with a strict key scan
// cap for 3+-kana and non-hiragana prefixes.

PREDICT_KANA_ALPHABET           :: 87 // encoded hiragana bytes 1..86 (ぁ..ゖ) + 87 (ー)
PREDICT_PREFIX1_CAP             :: 64 // top-64 lowest-cost strict completions per 1-kana prefix
PREDICT_PREFIX2_CAP             :: 32 // top-32 lowest-cost strict completions per 2-kana prefix
PREDICT_SCAN_MAX_KEYS           :: u32(1024)
PREDICT_SCAN_MAX_TOKENS_PER_KEY :: u32(8)

Predict_Index_Entry :: struct {
	key_idx:    u32,
	value_idx:  u32,
	cost:       u16,
	lid:        u16,
	rid:        u16,
	next_kana:  u8, // encoded byte immediately after bucket prefix (0 if >87 or escape)
	flags:      u8, // bit 0: proper noun
}

PREDICT_ENTRY_FLAG_PROPER_NOUN :: u8(1)

Predict_Index :: struct {
	dict:               dictfile.View,
	allocator:          runtime.Allocator,
	proper_noun_mask:   u64,
	suggest_only_mask:  u64,
	isolated_word_mask: u64,

	// Compact flat CSR storage for 1-kana buckets (size 87) and 2-kana buckets (size 87*87 = 7569).
	p1_offsets:         [PREDICT_KANA_ALPHABET + 1]u32,
	p1_entries:         []Predict_Index_Entry,

	p2_offsets:         [PREDICT_KANA_ALPHABET * PREDICT_KANA_ALPHABET + 1]u32,
	p2_entries:         []Predict_Index_Entry,

	// Compiled romaji rules (optional, from `v.romaji` or fallback) for pending-romaji prefix filtering.
	romaji_rules:       []kana.Rule,
	romaji_pool:        []u8,
	romaji_pool_owned:  bool,
}

@(private = "file")
insert_bucket_entry :: proc(
	bucket: []Predict_Index_Entry,
	count: ^int,
	cap: int,
	item: Predict_Index_Entry,
) {
	n := count^
	// Deduplicate by `value_idx`: keep the lowest cost (tie-break by smaller key_idx).
	for i in 0 ..< n {
		if bucket[i].value_idx == item.value_idx {
			if item.cost < bucket[i].cost || (item.cost == bucket[i].cost && item.key_idx < bucket[i].key_idx) {
				bucket[i] = item
				// Re-bubble upward.
				for j := i; j > 0 && (bucket[j].cost < bucket[j - 1].cost ||
				    (bucket[j].cost == bucket[j - 1].cost && bucket[j].key_idx < bucket[j - 1].key_idx)); j -= 1 {
					bucket[j], bucket[j - 1] = bucket[j - 1], bucket[j]
				}
			}
			return
		}
	}
	if n >= cap {
		last := bucket[cap - 1]
		if item.cost > last.cost || (item.cost == last.cost && item.key_idx >= last.key_idx) {
			return
		}
	}
	pos := n
	if pos >= cap {
		pos = cap - 1
	} else {
		count^ = n + 1
	}
	for pos > 0 && (item.cost < bucket[pos - 1].cost ||
	    (item.cost == bucket[pos - 1].cost && item.key_idx < bucket[pos - 1].key_idx)) {
		bucket[pos] = bucket[pos - 1]
		pos -= 1
	}
	bucket[pos] = item
}

@(private = "file")
pos_masks_from_view :: proc(v: dictfile.View) -> (proper: u64, suggest_only: u64, isolated: u64) {
	for i in 0 ..< len(v.pos_rules.entries) {
		name, ok := dictfile.pos_rule_name(v.pos_rules, i)
		if !ok {
			continue
		}
		bit := u64(1) << u64(i)
		switch name {
		case "FirstName", "LastName", "UniqueNoun":
			proper |= bit
		case "SuggestOnlyWord":
			suggest_only |= bit
		case "IsolatedWord":
			isolated |= bit
		}
	}
	return
}

// Build a reading-prefix index over `v`. The caller keeps `v` alive until `predict_index_destroy`.
predict_index_init :: proc(v: dictfile.View, allocator := context.allocator) -> (Predict_Index, runtime.Allocator_Error) {
	idx := Predict_Index{
		dict      = v,
		allocator = allocator,
	}
	published := false
	defer if !published {
		predict_index_destroy(&idx)
	}

	idx.proper_noun_mask, idx.suggest_only_mask, idx.isolated_word_mask = pos_masks_from_view(v)

	// Compile romaji rules for pending-consonant filtering during Romaji typing.
	if len(v.romaji.entries) > 0 {
		rules, rerr := compile_kana_rules(v.romaji, allocator)
		if rerr != .None {
			return Predict_Index{}, rerr
		}
		idx.romaji_rules = rules
		idx.romaji_pool = v.romaji.str_bytes
		idx.romaji_pool_owned = false
	} else {
		rules, pool, ferr := compile_fallback_kana_rules(allocator)
		if ferr != .None {
			return Predict_Index{}, ferr
		}
		idx.romaji_rules = rules
		idx.romaji_pool = pool
		idx.romaji_pool_owned = true
	}

	if !dict_loaded(v) {
		published = true
		return idx, .None
	}

	// Temporary scratch buckets during single-pass dictionary scan.
	N1 :: PREDICT_KANA_ALPHABET
	N2 :: PREDICT_KANA_ALPHABET * PREDICT_KANA_ALPHABET

	b1_buf, e1 := make([]Predict_Index_Entry, N1 * PREDICT_PREFIX1_CAP, allocator)
	if e1 != .None { return Predict_Index{}, e1 }
	defer delete(b1_buf, allocator)
	b1_cnt, e1c := make([]int, N1, allocator)
	if e1c != .None { return Predict_Index{}, e1c }
	defer delete(b1_cnt, allocator)

	b2_buf, e2 := make([]Predict_Index_Entry, N2 * PREDICT_PREFIX2_CAP, allocator)
	if e2 != .None { return Predict_Index{}, e2 }
	defer delete(b2_buf, allocator)
	b2_cnt, e2c := make([]int, N2, allocator)
	if e2c != .None { return Predict_Index{}, e2c }
	defer delete(b2_cnt, allocator)

	skip_mask := idx.suggest_only_mask | idx.isolated_word_mask
	tok_total := dictfile.token_count(v)

	it := dictfile.key_prefix_iter(v, nil)
	for {
		ki, enc_key, sp, ok := dictfile.key_prefix_next(&it)
		if !ok {
			break
		}
		if len(enc_key) < 2 {
			continue
		}
		b0 := enc_key[0]
		if b0 < 1 || b0 > PREDICT_KANA_ALPHABET {
			continue
		}
		if sp.start > tok_total || sp.count > tok_total - sp.start {
			continue
		}
		b1 := enc_key[1]
		has_p2 := len(enc_key) >= 3 && b1 >= 1 && b1 <= PREDICT_KANA_ALPHABET
		p1_idx := int(b0 - 1)
		p2_idx := p1_idx * PREDICT_KANA_ALPHABET + int(b1 - 1) if has_p2 else -1

		p1_slice := b1_buf[p1_idx * PREDICT_PREFIX1_CAP : (p1_idx + 1) * PREDICT_PREFIX1_CAP]
		p1_worst := p1_slice[PREDICT_PREFIX1_CAP - 1].cost if b1_cnt[p1_idx] >= PREDICT_PREFIX1_CAP else max(u16)

		p2_worst := max(u16)
		p2_slice: []Predict_Index_Entry
		if has_p2 {
			p2_slice = b2_buf[p2_idx * PREDICT_PREFIX2_CAP : (p2_idx + 1) * PREDICT_PREFIX2_CAP]
			if b2_cnt[p2_idx] >= PREDICT_PREFIX2_CAP {
				p2_worst = p2_slice[PREDICT_PREFIX2_CAP - 1].cost
			}
		}

		next1 := b1 if (b1 >= 1 && b1 <= PREDICT_KANA_ALPHABET) else u8(0)
		next2 := u8(0)
		if has_p2 && enc_key[2] >= 1 && enc_key[2] <= PREDICT_KANA_ALPHABET {
			next2 = enc_key[2]
		}

		tok_lim := min(sp.count, PREDICT_SCAN_MAX_TOKENS_PER_KEY)
		for ti_off in u32(0) ..< tok_lim {
			tok, tok_ok := dictfile.token_at(v, sp.start + ti_off)
			if !tok_ok {
				break
			}
			// Fast rejection before checking POS classes when neither bucket can accept this cost.
			if tok.cost > p1_worst && (!has_p2 || tok.cost > p2_worst) {
				continue
			}
			if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
				continue
			}
			flags: u8 = 0
			if int(tok.lid) < len(v.pos_classes) {
				cls := v.pos_classes[tok.lid]
				if (cls & skip_mask) != 0 {
					continue
				}
				if (cls & idx.proper_noun_mask) != 0 {
					flags |= PREDICT_ENTRY_FLAG_PROPER_NOUN
				}
			}

			if tok.cost <= p1_worst {
				insert_bucket_entry(p1_slice, &b1_cnt[p1_idx], PREDICT_PREFIX1_CAP, Predict_Index_Entry{
					key_idx   = ki,
					value_idx = tok.value_idx,
					cost      = tok.cost,
					lid       = tok.lid,
					rid       = tok.rid,
					next_kana = next1,
					flags     = flags,
				})
				if b1_cnt[p1_idx] >= PREDICT_PREFIX1_CAP {
					p1_worst = p1_slice[PREDICT_PREFIX1_CAP - 1].cost
				}
			}
			if has_p2 && tok.cost <= p2_worst {
				insert_bucket_entry(p2_slice, &b2_cnt[p2_idx], PREDICT_PREFIX2_CAP, Predict_Index_Entry{
					key_idx   = ki,
					value_idx = tok.value_idx,
					cost      = tok.cost,
					lid       = tok.lid,
					rid       = tok.rid,
					next_kana = next2,
					flags     = flags,
				})
				if b2_cnt[p2_idx] >= PREDICT_PREFIX2_CAP {
					p2_worst = p2_slice[PREDICT_PREFIX2_CAP - 1].cost
				}
			}
		}
	}

	// Compact populated 1-kana and 2-kana buckets into tight CSR arrays.
	tot1 := 0
	for i in 0 ..< N1 {
		idx.p1_offsets[i] = u32(tot1)
		tot1 += b1_cnt[i]
	}
	idx.p1_offsets[N1] = u32(tot1)
	if tot1 > 0 {
		p1, err := make([]Predict_Index_Entry, tot1, allocator)
		if err != .None { return Predict_Index{}, err }
		idx.p1_entries = p1
		for i in 0 ..< N1 {
			c := b1_cnt[i]
			if c > 0 {
				dst_off := int(idx.p1_offsets[i])
				src_off := i * PREDICT_PREFIX1_CAP
				copy(idx.p1_entries[dst_off : dst_off + c], b1_buf[src_off : src_off + c])
			}
		}
	}

	tot2 := 0
	for i in 0 ..< N2 {
		idx.p2_offsets[i] = u32(tot2)
		tot2 += b2_cnt[i]
	}
	idx.p2_offsets[N2] = u32(tot2)
	if tot2 > 0 {
		p2, err := make([]Predict_Index_Entry, tot2, allocator)
		if err != .None { return Predict_Index{}, err }
		idx.p2_entries = p2
		for i in 0 ..< N2 {
			c := b2_cnt[i]
			if c > 0 {
				dst_off := int(idx.p2_offsets[i])
				src_off := i * PREDICT_PREFIX2_CAP
				copy(idx.p2_entries[dst_off : dst_off + c], b2_buf[src_off : src_off + c])
			}
		}
	}

	published = true
	return idx, .None
}

predict_index_destroy :: proc(idx: ^Predict_Index) {
	if idx == nil {
		return
	}
	a := idx.allocator
	if idx.p1_entries != nil {
		delete(idx.p1_entries, a)
		idx.p1_entries = nil
	}
	if idx.p2_entries != nil {
		delete(idx.p2_entries, a)
		idx.p2_entries = nil
	}
	if idx.romaji_rules != nil {
		delete(idx.romaji_rules, a)
		idx.romaji_rules = nil
	}
	if idx.romaji_pool_owned && idx.romaji_pool != nil {
		delete(idx.romaji_pool, a)
		idx.romaji_pool = nil
	}
	idx^ = Predict_Index{}
}

// Compute the bitmask of encoded hiragana bytes (1..87) that can start the kana output
// of any romaji rule whose input begins with `pending_romaji` (ASCII lowercase).
// Returns true iff at least one hiragana byte matched.
pending_romaji_next_kana_mask :: proc(
	idx: ^Predict_Index,
	pending_romaji: string,
	out_mask: ^[PREDICT_KANA_ALPHABET + 1]bool,
) -> bool {
	out_mask^ = {}
	if idx == nil || len(pending_romaji) == 0 || len(idx.romaji_rules) == 0 {
		return false
	}
	plen := len(pending_romaji)
	if plen > int(kana.MAX_PENDING) {
		return false
	}
	pbuf: [kana.MAX_PENDING]u8
	for i in 0 ..< plen {
		b := pending_romaji[i]
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		}
		pbuf[i] = b
	}
	any := false
	for r in idx.romaji_rules {
		if int(r.in_len) < plen {
			continue
		}
		match := true
		for i in 0 ..< plen {
			if r.input[i] != pbuf[i] {
				match = false
				break
			}
		}
		if !match {
			continue
		}
		if u64(r.out_off) + u64(r.out_len) > u64(len(idx.romaji_pool)) {
			continue
		}
		out_str := string(idx.romaji_pool[r.out_off : r.out_off + u32(r.out_len)])
		first_r, w := utf8.decode_rune_in_string(out_str)
		if w <= 0 {
			continue
		}
		enc_b: u8 = 0
		if first_r >= 0x3041 && first_r <= 0x3096 {
			enc_b = u8(first_r - 0x3041 + 1)
		} else if first_r == 0x30FC {
			enc_b = 87
		}
		if enc_b >= 1 && enc_b <= PREDICT_KANA_ALPHABET {
			out_mask[enc_b] = true
			any = true
		}
	}
	return any
}

// Query up to `len(out)` lowest-cost dictionary strict completions whose reading begins with
// `reading_prefix` (and optionally whose next kana satisfies `pending_mask` when `has_pending`).
// Strictly bounded work per call: O(1) for 1-kana and 2-kana prefixes, and at most
// `PREDICT_SCAN_MAX_KEYS` keys scanned for 3+-kana or non-hiragana prefixes.
predict_index_lookup :: proc(
	idx: ^Predict_Index,
	reading_prefix: string,
	pending_mask: ^[PREDICT_KANA_ALPHABET + 1]bool,
	has_pending: bool,
	out: []Predict_Index_Entry,
) -> (count: int, keys_scanned: u32) {
	if idx == nil || len(reading_prefix) == 0 || len(out) == 0 || !dict_loaded(idx.dict) {
		return 0, 0
	}
	enc_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	en, eok := dictfile.encode_key(reading_prefix, enc_buf[:])
	if !eok || en == 0 {
		return 0, 0
	}
	enc_pref := enc_buf[:en]

	// Fast path 1: 1-kana hiragana prefix (precomputed top-64 bucket).
	if en == 1 && enc_pref[0] >= 1 && enc_pref[0] <= PREDICT_KANA_ALPHABET {
		b0 := int(enc_pref[0] - 1)
		s := idx.p1_offsets[b0]
		e := idx.p1_offsets[b0 + 1]
		for i := s; i < e && count < len(out); i += 1 {
			ent := idx.p1_entries[i]
			if has_pending && (ent.next_kana == 0 || !pending_mask[ent.next_kana]) {
				continue
			}
			out[count] = ent
			count += 1
		}
		// If pending-romaji narrowed a 1-kana prefix to few hits, merge from matching 2-kana buckets!
		if has_pending && count < len(out) {
			for nb in 1 ..= PREDICT_KANA_ALPHABET {
				if !pending_mask[nb] {
					continue
				}
				p2_i := b0 * PREDICT_KANA_ALPHABET + (nb - 1)
				s2 := idx.p2_offsets[p2_i]
				e2 := idx.p2_offsets[p2_i + 1]
				for i := s2; i < e2; i += 1 {
					insert_bucket_entry(out, &count, len(out), idx.p2_entries[i])
				}
			}
		}
		return count, 0
	}

	// Fast path 2: 2-kana hiragana prefix (precomputed top-32 bucket).
	if en == 2 && enc_pref[0] >= 1 && enc_pref[0] <= PREDICT_KANA_ALPHABET &&
	   enc_pref[1] >= 1 && enc_pref[1] <= PREDICT_KANA_ALPHABET {
		p2_i := int(enc_pref[0] - 1) * PREDICT_KANA_ALPHABET + int(enc_pref[1] - 1)
		s := idx.p2_offsets[p2_i]
		e := idx.p2_offsets[p2_i + 1]
		for i := s; i < e && count < len(out); i += 1 {
			ent := idx.p2_entries[i]
			if has_pending && (ent.next_kana == 0 || !pending_mask[ent.next_kana]) {
				continue
			}
			out[count] = ent
			count += 1
		}
		if !has_pending || count >= len(out) {
			return count, 0
		}
		// If pending-romaji filtered out most entries of the 2-kana bucket, supplement with bounded prefix scan.
	}

	// General path (3+-kana prefix, non-hiragana prefix, or pending-filtered 2-kana supplement):
	// O(log B) seek + strictly bounded scan of at most `PREDICT_SCAN_MAX_KEYS` keys.
	v := idx.dict
	skip_mask := idx.suggest_only_mask | idx.isolated_word_mask
	tok_total := dictfile.token_count(v)

	it := dictfile.key_prefix_iter(v, enc_pref)
	hit_cap := false
	for {
		if keys_scanned >= PREDICT_SCAN_MAX_KEYS {
			hit_cap = true
			break
		}
		ki, enc_key, sp, ok := dictfile.key_prefix_next(&it)
		if !ok {
			break
		}
		keys_scanned += 1
		// Strict completions only: reading must be longer than typed prefix.
		if len(enc_key) <= en {
			continue
		}
		next_b := enc_key[en]
		if has_pending {
			if next_b < 1 || next_b > PREDICT_KANA_ALPHABET || !pending_mask[next_b] {
				continue
			}
		}
		if sp.start > tok_total || sp.count > tok_total - sp.start {
			continue
		}
		tok_lim := min(sp.count, PREDICT_SCAN_MAX_TOKENS_PER_KEY)
		for ti_off in u32(0) ..< tok_lim {
			tok, tok_ok := dictfile.token_at(v, sp.start + ti_off)
			if !tok_ok {
				break
			}
			if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
				continue
			}
			flags: u8 = 0
			if int(tok.lid) < len(v.pos_classes) {
				cls := v.pos_classes[tok.lid]
				if (cls & skip_mask) != 0 {
					continue
				}
				if (cls & idx.proper_noun_mask) != 0 {
					flags |= PREDICT_ENTRY_FLAG_PROPER_NOUN
				}
			}
			insert_bucket_entry(out, &count, len(out), Predict_Index_Entry{
				key_idx   = ki,
				value_idx = tok.value_idx,
				cost      = tok.cost,
				lid       = tok.lid,
				rid       = tok.rid,
				next_kana = next_b if (next_b >= 1 && next_b <= PREDICT_KANA_ALPHABET) else u8(0),
				flags     = flags,
			})
		}
	}

	// If a 3+-kana scan hit the key cap, merge matching entries from the precomputed 2-kana bucket
	// so frequent late-alphabet completions are never missed under the work bound.
	if hit_cap && en >= 3 && enc_pref[0] >= 1 && enc_pref[0] <= PREDICT_KANA_ALPHABET &&
	   enc_pref[1] >= 1 && enc_pref[1] <= PREDICT_KANA_ALPHABET {
		p2_i := int(enc_pref[0] - 1) * PREDICT_KANA_ALPHABET + int(enc_pref[1] - 1)
		s := idx.p2_offsets[p2_i]
		e := idx.p2_offsets[p2_i + 1]
		kbuf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		for i := s; i < e; i += 1 {
			ent := idx.p2_entries[i]
			kb, kok := dictfile.read_key_bytes(v, ent.key_idx, kbuf[:])
			if !kok || len(kb) <= en || !bytes.has_prefix(kb, enc_pref) {
				continue
			}
			if has_pending {
				nb := kb[en]
				if nb < 1 || nb > PREDICT_KANA_ALPHABET || !pending_mask[nb] {
					continue
				}
			}
			insert_bucket_entry(out, &count, len(out), ent)
		}
	}

	return count, keys_scanned
}

package verify

import "raven:spec"

// Advance reachable reading positions in `mask` across `reading` by matching
// `lit_len` (1..=7) hiragana-encoded bytes packed little-endian in `lit_packed`.
// When `need_voiceless` is true, also requires `end_i < len(reading)` and
// `is_voiceless_obstruent(reading[end_i])`.
@(raven_checked)
advance_lit :: proc(
	mask: Mask,
	reading: []u32,
	lit_packed: u64,
	lit_len: u32,
	need_voiceless: bool,
) -> Mask {
	out := Mask{lo = 0, hi = false}
	if mask.lo == 0 || lit_len == 0 || lit_len > 7 {
		return out
	}
	m := u32(len(reading))
	if m > MAX_READING_RUNES || lit_len > m {
		return out
	}
	limit := m - lit_len
	i: u32 = 0
	for i <= limit {
		spec.decreases(limit + 1 - i)
		if (mask.lo & (u64(1) << i)) != 0 {
			ok := true
			k: u32 = 0
			for k < lit_len {
				spec.decreases(lit_len - k)
				want := u8((lit_packed >> (k * 8)) & 0xFF)
				got := hira_enc_codepoint(reading[i + k])
				if got != want {
					ok = false
					break
				}
				k += 1
			}
			if ok {
				end_i := i + lit_len
				if !need_voiceless || (end_i < m && is_voiceless_obstruent(reading[end_i])) {
					if end_i < 64 {
						out.lo = out.lo | (u64(1) << end_i)
					} else if end_i == 64 {
						out.hi = true
					}
				}
			}
		}
		i += 1
	}
	return out
}

// Match standard Japanese positional integer readings (0..=9999兆) when `has_val` is true,
// and/or digit-by-digit readings over `surface[dig_start ..< dig_start + dig_len]` when `dig_len > 0`.
// Passing `dig_len = 0` disables digit-by-digit matching (used for thousands-grouped integers,
// unit-bearing kanji numerals, and the repaired `ぶんの` fraction branch).
@(raven_checked)
match_japanese_integer :: proc(
	mask: Mask,
	val: u64,
	has_val: bool,
	surface: []u32,
	dig_start: u32,
	dig_len: u32,
	is_kanji: bool,
	reading: []u32,
) -> Mask {
	out := Mask{lo = 0, hi = false}
	if mask.lo == 0 {
		return out
	}
	n_surf := u32(len(surface))
	leading_zero := false
	if dig_len > 0 && dig_start <= n_surf && dig_len <= n_surf - dig_start {
		cur_d := mask
		k: u32 = 0
		for k < dig_len {
			spec.decreases(dig_len - k)
			dv := digit_value(surface[dig_start + k], is_kanji)
			if dv == INVALID_DIGIT {
				cur_d = Mask{lo = 0, hi = false}
				break
			}
			if k == 0 && dig_len > 1 && dv == 0 {
				leading_zero = true
			}
			cur_d = match_single_digit(cur_d, dv, reading, false)
			if cur_d.lo == 0 && !cur_d.hi {
				break
			}
			k += 1
		}
		out = Mask{lo = out.lo | cur_d.lo, hi = out.hi || cur_d.hi}
	}
	if !has_val || leading_zero {
		return out
	}
	if val == 0 {
		z := match_single_digit(mask, 0, reading, false)
		return Mask{lo = out.lo | z.lo, hi = out.hi || z.hi}
	}
	if val > MAX_NUMERAL_VAL {
		return out
	}

	cur := mask
	cho := val / 1_000_000_000_000
	oku := (val / 100_000_000) % 10000
	man := (val / 10000) % 10000
	rem := val % 10000

	if cho > 0 {
		cur = match_group_9999(cur, cho, false, reading)
		cur = advance_lit(cur, reading, LIT_CHOU, 3, false)
	}
	if oku > 0 {
		cur = match_group_9999(cur, oku, false, reading)
		cur = advance_lit(cur, reading, LIT_OKU, 2, false)
	}
	if man > 0 {
		cur = match_group_9999(cur, man, false, reading)
		cur = advance_lit(cur, reading, LIT_MAN, 2, false)
	}
	if rem > 0 {
		cur = match_group_9999(cur, rem, true, reading)
	}
	return Mask{lo = out.lo | cur.lo, hi = out.hi || cur.hi}
}

// Parse an Arabic/full-width integer starting at `surface[start]`.
// Rejects (`ok = false`) if the digit run exceeds MAX_READING_RUNES (64) instead of truncating.
// When `allow_commas` is true, accepts strict 3-digit thousands grouping (`^\d{1,3}(,\d{3})+$`
// with a non-zero leading digit) as a positional-only integer (`n_digits = 0, has_val = true`).
// Multi-digit runs with a leading zero set `has_val = false` (digit-by-digit only).
@(raven_checked)
parse_arabic_int :: proc(surface: []u32, start: u32, allow_commas: bool) -> Parsed_Num {
	fail := Parsed_Num{end_pos = start, val = 0, n_digits = 0, has_val = false, ok = false}
	n := u32(len(surface))
	if start >= n {
		return fail
	}
	cur := start
	nd: u32 = 0
	first_digit: u8 = 0
	v: u64 = 0
	overflow := false
	for cur < n {
		spec.decreases(n - cur)
		d := digit_value(surface[cur], false)
		if d == INVALID_DIGIT {
			break
		}
		if nd >= MAX_READING_RUNES {
			return fail
		}
		if nd == 0 {
			first_digit = d
		}
		nd += 1
		if nd <= 16 {
			v = v * 10 + u64(d)
		} else {
			overflow = true
		}
		cur += 1
	}
	if nd == 0 {
		return fail
	}

	if allow_commas && cur + 1 < n && (surface[cur] == 0x2C || surface[cur] == 0xFF0C) {
		if digit_value(surface[cur + 1], false) != INVALID_DIGIT {
			valid_groups := nd >= 1 && nd <= 3 && first_digit != 0
			scan := cur
			total_nd := nd
			total_v := v
			total_overflow := overflow
			for scan + 1 < n && (surface[scan] == 0x2C || surface[scan] == 0xFF0C) {
				spec.decreases(n - scan)
				if digit_value(surface[scan + 1], false) == INVALID_DIGIT {
					break
				}
				scan += 1
				grp_len: u32 = 0
				for scan < n {
					spec.decreases(n - scan)
					d := digit_value(surface[scan], false)
					if d == INVALID_DIGIT {
						break
					}
					if total_nd >= MAX_READING_RUNES {
						valid_groups = false
					}
					total_nd += 1
					grp_len += 1
					if total_nd <= 16 {
						total_v = total_v * 10 + u64(d)
					} else {
						total_overflow = true
					}
					scan += 1
				}
				if grp_len != 3 {
					valid_groups = false
				}
			}
			if valid_groups && !total_overflow {
				return Parsed_Num{
					end_pos  = scan,
					val      = total_v,
					n_digits = 0,
					has_val  = true,
					ok       = true,
				}
			}
		}
	}

	has_leading_zero := nd > 1 && first_digit == 0
	return Parsed_Num{
		end_pos  = cur,
		val      = v,
		n_digits = nd,
		has_val  = !has_leading_zero && !overflow,
		ok       = true,
	}
}

// Parse a kanji numeral slice `surface[start ..< start + kl]`.
// - Single kanji digit (e.g. "一"): `has_val = true, n_digits = 1`.
// - Multi-rune all-digit kanji run (e.g. "二〇三五", "五五"): `has_val = false, n_digits = kl`
//   (matches digit-by-digit only, never positional integers or counters).
// - Unit-bearing kanji numeral (十/百/千/万/億/兆): enforces no 〇/零, no consecutive digits,
//   no "一十", non-empty sections before 万/億/兆, and strictly descending big-unit
//   (兆 > 億 > 万) and small-unit (千 > 百 > 十 > ones) order; returns `has_val = true, n_digits = 0`.
@(raven_checked)
parse_kanji_numeral :: proc(surface: []u32, start: u32, kl: u32) -> Parsed_Num {
	fail := Parsed_Num{end_pos = start, val = 0, n_digits = 0, has_val = false, ok = false}
	n := u32(len(surface))
	if kl == 0 || kl > MAX_KANJI_NUMERAL_RUNES || start > n || kl > n - start {
		return fail
	}

	all_digits := true
	first_d: u8 = 0
	k0: u32 = 0
	for k0 < kl {
		spec.decreases(kl - k0)
		d := digit_value(surface[start + k0], true)
		if d == INVALID_DIGIT {
			all_digits = false
			break
		}
		if k0 == 0 {
			first_d = d
		}
		k0 += 1
	}
	if all_digits {
		if kl == 1 {
			return Parsed_Num{
				end_pos  = start + 1,
				val      = u64(first_d),
				n_digits = 1,
				has_val  = true,
				ok       = true,
			}
		}
		return Parsed_Num{
			end_pos  = start + kl,
			val      = 0,
			n_digits = kl,
			has_val  = false,
			ok       = true,
		}
	}

	total: u64 = 0
	section: u64 = 0
	cur_digit: u64 = 0
	has_digit := false
	last_big_rank: u32 = 4   // 3=兆, 2=億, 1=万
	last_small_rank: u32 = 4 // 3=千, 2=百, 1=十
	k: u32 = 0
	for k < kl {
		spec.decreases(kl - k)
		r := surface[start + k]
		d := digit_value(r, true)
		if d != INVALID_DIGIT {
			if d == 0 || has_digit {
				return fail
			}
			cur_digit = u64(d)
			has_digit = true
			k += 1
			continue
		}
		if r == 0x5341 { // 十
			if last_small_rank <= 1 || (has_digit && cur_digit == 1) {
				return fail
			}
			mult: u64 = 1
			if has_digit {
				mult = cur_digit
			}
			section += mult * 10
			cur_digit = 0
			has_digit = false
			last_small_rank = 1
		} else if r == 0x767E { // 百
			if last_small_rank <= 2 {
				return fail
			}
			mult: u64 = 1
			if has_digit {
				mult = cur_digit
			}
			section += mult * 100
			cur_digit = 0
			has_digit = false
			last_small_rank = 2
		} else if r == 0x5343 { // 千
			if last_small_rank <= 3 {
				return fail
			}
			mult: u64 = 1
			if has_digit {
				mult = cur_digit
			}
			section += mult * 1000
			cur_digit = 0
			has_digit = false
			last_small_rank = 3
		} else if r == 0x4E07 { // 万
			if last_big_rank <= 1 {
				return fail
			}
			if has_digit {
				section += cur_digit
			}
			if section == 0 {
				return fail
			}
			total += section * 10000
			section = 0
			cur_digit = 0
			has_digit = false
			last_big_rank = 1
			last_small_rank = 4
		} else if r == 0x5104 { // 億
			if last_big_rank <= 2 {
				return fail
			}
			if has_digit {
				section += cur_digit
			}
			if section == 0 {
				return fail
			}
			total += section * 100_000_000
			section = 0
			cur_digit = 0
			has_digit = false
			last_big_rank = 2
			last_small_rank = 4
		} else if r == 0x5146 { // 兆
			if last_big_rank <= 3 {
				return fail
			}
			if has_digit {
				section += cur_digit
			}
			if section == 0 {
				return fail
			}
			total += section * 1_000_000_000_000
			section = 0
			cur_digit = 0
			has_digit = false
			last_big_rank = 3
			last_small_rank = 4
		} else {
			return fail
		}
		k += 1
	}
	if has_digit {
		section += cur_digit
	}
	total += section
	if total == 0 {
		return fail
	}
	return Parsed_Num{
		end_pos  = start + kl,
		val      = total,
		n_digits = 0,
		has_val  = true,
		ok       = true,
	}
}


// Verify that every maximal contiguous run of protected ASCII codepoints
// (0x21..=0x7E: digits, Latin letters, and printable ASCII symbols) in `reading`
// appears verbatim and in order in `surface`, anchored at index 0 if the run
// starts at 0 and anchored at the end of `surface` if the run reaches the end of `reading`.
@(raven_checked)
verify_protected_spans :: proc(reading: []u32, surface: []u32) -> bool {
	m := u32(len(reading))
	n := u32(len(surface))
	surf_pos: u32 = 0
	i: u32 = 0
	for i < m {
		spec.decreases(m - i)
		r := reading[i]
		if r < 0x21 || r > 0x7E {
			i += 1
			continue
		}
		run_start := i
		i += 1
		for i < m {
			spec.decreases(m - i)
			r2 := reading[i]
			if r2 < 0x21 || r2 > 0x7E {
				break
			}
			i += 1
		}
		run_len := i - run_start
		if run_start == 0 {
			if run_len > n {
				return false
			}
			k0: u32 = 0
			for k0 < run_len {
				spec.decreases(run_len - k0)
				if surface[k0] != reading[k0] {
					return false
				}
				k0 += 1
			}
			surf_pos = run_len
		} else {
			if run_len > n || surf_pos > n - run_len {
				return false
			}
			max_p := n - run_len
			found := false
			found_at: u32 = 0
			p := surf_pos
			for p <= max_p {
				spec.decreases(max_p + 1 - p)
				eq := true
				k1: u32 = 0
				for k1 < run_len {
					spec.decreases(run_len - k1)
					if surface[p + k1] != reading[run_start + k1] {
						eq = false
						break
					}
					k1 += 1
				}
				if eq {
					found = true
					found_at = p
					break
				}
				p += 1
			}
			if !found {
				return false
			}
			surf_pos = found_at + run_len
		}
		if i == m && surf_pos != n {
			if run_len > n {
				return false
			}
			tail_start := n - run_len
			k2: u32 = 0
			for k2 < run_len {
				spec.decreases(run_len - k2)
				if surface[tail_start + k2] != reading[run_start + k2] {
					return false
				}
				k2 += 1
			}
		}
	}
	return true
}

// Match one plain-data dictionary reading entry against `reading` starting from
// every reachable position in `mask`, supporting exact/kana match, optional initial
// rendaku (when `DICT_FLAG_RENDAKU` is set and start pos > 0), and optional final
// sokuonbin (when `DICT_FLAG_SOKUON` is set, read_len >= 2, and followed by a
// voiceless obstruent kana).
@(raven_checked)
match_dict_entry :: proc(
	mask: Mask,
	reading: []u32,
	dict_readings: []u32,
	entry: Dict_Entry,
) -> Mask {
	out := Mask{lo = 0, hi = false}
	if mask.lo == 0 {
		return out
	}
	m := u32(len(reading))
	d_total := u32(len(dict_readings))
	rlen := u32(entry.read_len)
	if m > MAX_READING_RUNES || rlen == 0 || rlen > m {
		return out
	}
	if entry.read_off > d_total || rlen > d_total - entry.read_off {
		return out
	}
	allow_rendaku := (entry.flags & DICT_FLAG_RENDAKU) != 0
	allow_sokuon := (entry.flags & DICT_FLAG_SOKUON) != 0
	limit := m - rlen
	i: u32 = 0
	for i <= limit {
		spec.decreases(limit + 1 - i)
		if (mask.lo & (u64(1) << i)) != 0 {
			ok := true
			k: u32 = 0
			for k < rlen {
				spec.decreases(rlen - k)
				cur := i + k
				rr := reading[cur]
				dr := dict_readings[entry.read_off + k]
				rr_norm := rr
				if rr_norm >= 0x30A1 && rr_norm <= 0x30F6 {
					rr_norm = rr_norm - 0x60
				}
				if rr_norm != dr {
					ok_alt := false
					if k == 0 && allow_rendaku && cur > 0 && dr >= 0x3041 && dr <= 0x3096 {
						if rendaku_unvoice(rr) == dr {
							ok_alt = true
						}
					}
					if !ok_alt && k + 1 == rlen && k > 0 && allow_sokuon {
						d_enc := hira_enc_codepoint(dr)
						if d_enc == ENC_KU || d_enc == ENC_KI || d_enc == ENC_TSU || d_enc == ENC_CHI {
							if hira_enc_codepoint(rr) == ENC_XTSU && cur + 1 < m && is_voiceless_obstruent(reading[cur + 1]) {
								ok_alt = true
							}
						}
					}
					if !ok_alt {
						ok = false
						break
					}
				}
				k += 1
			}
			if ok {
				end_i := i + rlen
				if end_i < 64 {
					out.lo = out.lo | (u64(1) << end_i)
				} else if end_i == 64 {
					out.hi = true
				}
			}
		}
		i += 1
	}
	return out
}

// Strictly prove that `surface` is a valid Japanese conversion of `reading` using
// plain-data `dict_entries` / `dict_readings` plus general kana, rendaku/sokuonbin,
// unit-symbol, numeral, decimal, fraction (positional-only for `ぶんの`, fixing the
// Round 8 fraction remark), date, and counter rules, while enforcing valid surface
// codepoints and verbatim protected ASCII spans.
@(raven_checked)
verify_reading :: proc(
	reading: []u32,
	surface: []u32,
	dict_readings: []u32,
	dict_entries: []Dict_Entry,
) -> bool {
	m := u32(len(reading))
	n := u32(len(surface))
	if m == 0 || m > MAX_READING_RUNES || n == 0 || n > MAX_SURFACE_RUNES {
		return false
	}
	if !verify_protected_spans(reading, surface) {
		return false
	}
	jc: u32 = 0
	for jc < n {
		spec.decreases(n - jc)
		if !is_valid_surface_codepoint(surface[jc]) {
			return false
		}
		jc += 1
	}

	n_entries := u32(len(dict_entries))
	dp: [MAX_SURFACE_RUNES + 1]Mask
	dp[0] = Mask{lo = 1, hi = false}

	j: u32 = 0
	for j < n {
		spec.decreases(n - j)
		mask := dp[j]
		if mask.lo == 0 {
			j += 1
			continue
		}
		sj := surface[j]

		// T1: Exact codepoint, hiragana <-> katakana, or space equivalence.
		i1: u32 = 0
		for i1 < m {
			spec.decreases(m - i1)
			if (mask.lo & (u64(1) << i1)) != 0 {
				if runes_kana_equivalent(reading[i1], sj) {
					nxt := i1 + 1
					if nxt < 64 {
						dp[j + 1].lo = dp[j + 1].lo | (u64(1) << nxt)
					} else if nxt == 64 {
						dp[j + 1].hi = true
					}
				}
			}
			i1 += 1
		}

		// T2 / T3: Plain-data dictionary reading entries starting at surface position `j`.
		ei: u32 = 0
		for ei < n_entries {
			spec.decreases(n_entries - ei)
			ent := dict_entries[ei]
			if u32(ent.surf_start) == j && u32(ent.surf_end) > j && u32(ent.surf_end) <= n {
				md := match_dict_entry(mask, reading, dict_readings, ent)
				se := u32(ent.surf_end)
				dp[se].lo = dp[se].lo | md.lo
				dp[se].hi = dp[se].hi || md.hi
			}
			ei += 1
		}

		// Standard mathematical / unit symbol readings.
		if sj == 0x25 || sj == 0xFF05 { // %, ％
			mp := advance_lit(mask, reading, LIT_PAASENTO, 5, false)
			dp[j + 1].lo = dp[j + 1].lo | mp.lo
			dp[j + 1].hi = dp[j + 1].hi || mp.hi
		} else if sj == 0x2103 || sj == 0xB0 { // ℃, °
			md := advance_lit(mask, reading, LIT_DO, 1, false)
			dp[j + 1].lo = dp[j + 1].lo | md.lo
			dp[j + 1].hi = dp[j + 1].hi || md.hi
		} else if sj == 0x30FB { // ・
			mt := advance_lit(mask, reading, LIT_TEN, 2, false)
			mn := advance_lit(mask, reading, LIT_NAKAGURO, 4, false)
			dp[j + 1].lo = dp[j + 1].lo | mt.lo | mn.lo
			dp[j + 1].hi = dp[j + 1].hi || mt.hi || mn.hi
		}

		// T4a: Arabic / full-width numerals, decimals, fractions, dates, and counters.
		// Start only at the beginning of a maximal digit run and only from non-protected reading positions.
		prev_is_dig := false
		if j > 0 && digit_value(surface[j - 1], false) != INVALID_DIGIT {
			prev_is_dig = true
		}
		if digit_value(sj, false) != INVALID_DIGIT && !prev_is_dig {
			non_prot := Mask{lo = 0, hi = false}
			ip: u32 = 0
			for ip < m {
				spec.decreases(m - ip)
				if (mask.lo & (u64(1) << ip)) != 0 {
					rp := reading[ip]
					if rp < 0x21 || rp > 0x7E {
						non_prot.lo = non_prot.lo | (u64(1) << ip)
					}
				}
				ip += 1
			}
			if non_prot.lo != 0 {
				p1 := parse_arabic_int(surface, j, true)
				if p1.ok && p1.end_pos > j && p1.end_pos <= n {
					m_int := match_japanese_integer(non_prot, p1.val, p1.has_val, surface, j, p1.n_digits, false, reading)
					dp[p1.end_pos].lo = dp[p1.end_pos].lo | m_int.lo
					dp[p1.end_pos].hi = dp[p1.end_pos].hi || m_int.hi

					// Special counter/date readings (e.g. 1日=ついたち, 2人=ふたり, 20歳=はたち).
					if p1.has_val && p1.end_pos < n {
						mc := match_special_counter(non_prot, p1.val, surface[p1.end_pos], reading)
						dp[p1.end_pos + 1].lo = dp[p1.end_pos + 1].lo | mc.lo
						dp[p1.end_pos + 1].hi = dp[p1.end_pos + 1].hi || mc.hi
					}

					// Decimal: <int> ('.' | '．' | '・') <frac_digits>.
					if p1.has_val && m_int.lo != 0 && p1.end_pos + 1 < n {
						sep := surface[p1.end_pos]
						if (sep == 0x2E || sep == 0xFF0E || sep == 0x30FB) && digit_value(surface[p1.end_pos + 1], false) != INVALID_DIGIT {
							p2 := parse_arabic_int(surface, p1.end_pos + 1, false)
							if p2.ok && p2.n_digits > 0 && p2.end_pos > p1.end_pos + 1 && p2.end_pos <= n {
								mt := advance_lit(m_int, reading, LIT_TEN, 2, false)
								mp := advance_lit(m_int, reading, LIT_POINTO, 4, false)
								m_dot := Mask{lo = mt.lo | mp.lo, hi = mt.hi || mp.hi}
								m_frac := match_japanese_integer(m_dot, 0, false, surface, p1.end_pos + 1, p2.n_digits, false, reading)
								dp[p2.end_pos].lo = dp[p2.end_pos].lo | m_frac.lo
								dp[p2.end_pos].hi = dp[p2.end_pos].hi || m_frac.hi
							}
						}
					}

					// Fraction: <num> ('/' | '／') <den> -> "<den>ぶんの<num>" (positional ints only,
					// repairing the Round 8 remark by passing dig_len = 0) or "<num>すらっしゅ<den>".
					if p1.end_pos + 1 < n {
						sep := surface[p1.end_pos]
						if (sep == 0x2F || sep == 0xFF0F) && digit_value(surface[p1.end_pos + 1], false) != INVALID_DIGIT {
							p2 := parse_arabic_int(surface, p1.end_pos + 1, true)
							if p2.ok && p2.end_pos > p1.end_pos + 1 && p2.end_pos <= n {
								if p1.has_val && p2.has_val {
									m_den := match_japanese_integer(non_prot, p2.val, true, surface, 0, 0, false, reading)
									m_bun := advance_lit(m_den, reading, LIT_BUNNO, 3, false)
									m_num := match_japanese_integer(m_bun, p1.val, true, surface, 0, 0, false, reading)
									dp[p2.end_pos].lo = dp[p2.end_pos].lo | m_num.lo
									dp[p2.end_pos].hi = dp[p2.end_pos].hi || m_num.hi
								}
								if m_int.lo != 0 {
									m_sl := advance_lit(m_int, reading, LIT_SURASSHU, 5, false)
									m_rhs := match_japanese_integer(m_sl, p2.val, p2.has_val, surface, p1.end_pos + 1, p2.n_digits, false, reading)
									dp[p2.end_pos].lo = dp[p2.end_pos].lo | m_rhs.lo
									dp[p2.end_pos].hi = dp[p2.end_pos].hi || m_rhs.hi
								}
							}
						}
					}
				}
			}
		}

		// T4b: Kanji numerals (e.g. "四十二", "二〇三五", "三百") + date/counter specials.
		if digit_value(sj, true) != INVALID_DIGIT || sj == 0x5341 || sj == 0x767E || sj == 0x5343 || sj == 0x4E07 || sj == 0x5104 || sj == 0x5146 {
			k_end := j
			for k_end < n && k_end - j < MAX_KANJI_NUMERAL_RUNES {
				spec.decreases(n - k_end)
				rk := surface[k_end]
				if digit_value(rk, true) == INVALID_DIGIT && rk != 0x5341 && rk != 0x767E && rk != 0x5343 && rk != 0x4E07 && rk != 0x5104 && rk != 0x5146 {
					break
				}
				k_end += 1
			}
			max_kl := k_end - j
			kl: u32 = 1
			for kl <= max_kl {
				spec.decreases(max_kl + 1 - kl)
				pk := parse_kanji_numeral(surface, j, kl)
				if pk.ok {
					if kl >= 2 {
						mk := match_japanese_integer(mask, pk.val, pk.has_val, surface, j, pk.n_digits, true, reading)
						dp[j + kl].lo = dp[j + kl].lo | mk.lo
						dp[j + kl].hi = dp[j + kl].hi || mk.hi
					}
					if pk.has_val && j + kl < n {
						mc := match_special_counter(mask, pk.val, surface[j + kl], reading)
						dp[j + kl + 1].lo = dp[j + kl + 1].lo | mc.lo
						dp[j + kl + 1].hi = dp[j + kl + 1].hi || mc.hi
					}
				}
				kl += 1
			}
		}

		j += 1
	}

	if m < 64 {
		return (dp[n].lo & (u64(1) << m)) != 0
	}
	return dp[n].hi
}

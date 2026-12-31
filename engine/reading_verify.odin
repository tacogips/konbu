package engine

import "core:unicode/utf8"
import "konbu:core/verify"
import "konbu:dictfile"

MAX_VERIFY_READING_RUNES :: int(verify.MAX_READING_RUNES) // 64
MAX_VERIFY_SURFACE_RUNES :: int(verify.MAX_SURFACE_RUNES) // 128
MAX_VERIFY_DICT_SPAN     :: 20
MAX_SINGLE_KANJI_READING :: 6
MAX_SYMBOL_READING       :: 8

@(private = "file")
is_cjk_kanji :: proc(r: u32) -> bool {
	return (r >= 0x4E00 && r <= 0x9FFF) ||
		(r >= 0x3400 && r <= 0x4DBF) ||
		(r >= 0xF900 && r <= 0xFAFF)
}

@(private = "file")
decode_compact_key_to_u32 :: proc(key_bytes: []u8, out: []u32) -> (int, bool) {
	n := 0
	i := 0
	for i < len(key_bytes) {
		if n >= len(out) {
			return 0, false
		}
		b := key_bytes[i]
		if b >= 1 && b <= 86 {
			out[n] = 0x3041 + u32(b - 1)
			n += 1
			i += 1
		} else if b == 87 {
			out[n] = 0x30FC
			n += 1
			i += 1
		} else if b == 255 {
			i += 1
			if i >= len(key_bytes) {
				return 0, false
			}
			r, w := utf8.decode_rune(key_bytes[i:])
			if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
				return 0, false
			}
			u := u32(r)
			if u >= 0x30A1 && u <= 0x30F6 {
				u -= 0x60
			}
			out[n] = u
			n += 1
			i += w
		} else {
			return 0, false
		}
	}
	return n, n > 0
}

@(private = "file")
extras_contains_item :: proc(ev: dictfile.Extras_View, enc_key: []u8, target: string) -> bool {
	start, count, found := dictfile.lookup_extras(ev, enc_key)
	if !found || count == 0 {
		return false
	}
	for k in u32(0) ..< count {
		item, ok := dictfile.extra_item(ev, start + k)
		if ok && item == target {
			return true
		}
	}
	return false
}

@(private = "file")
Dict_Collect_Buf :: struct {
	readings:    [4096]u32,
	reading_len: u32,
	entries:     [1024]verify.Dict_Entry,
	entry_len:   u32,
}

@(private = "file")
collect_add_entry :: proc(buf: ^Dict_Collect_Buf, surf_start, surf_end: u16, read_u32: []u32, flags: u8) {
	rlen := u32(len(read_u32))
	if rlen == 0 || rlen > verify.MAX_READING_RUNES {
		return
	}
	if buf.entry_len >= u32(len(buf.entries)) || buf.reading_len + rlen > u32(len(buf.readings)) {
		return
	}
	// Deduplicate identical (surf_start, surf_end, flags, reading) entries.
	for ei in u32(0) ..< buf.entry_len {
		e := buf.entries[ei]
		if e.surf_start == surf_start && e.surf_end == surf_end && e.flags == flags && u32(e.read_len) == rlen {
			same := true
			for k in u32(0) ..< rlen {
				if buf.readings[e.read_off + k] != read_u32[k] {
					same = false
					break
				}
			}
			if same {
				return
			}
		}
	}
	off := buf.reading_len
	for k in u32(0) ..< rlen {
		buf.readings[off + k] = read_u32[k]
	}
	buf.reading_len = off + rlen
	buf.entries[buf.entry_len] = verify.Dict_Entry{
		surf_start = surf_start,
		surf_end   = surf_end,
		read_off   = off,
		read_len   = u16(rlen),
		flags      = flags,
	}
	buf.entry_len += 1
}

@(private = "file")
collect_dict_surface_entries :: proc(
	v: dictfile.View,
	buf: ^Dict_Collect_Buf,
	surf_span: string,
	surf_start, surf_end: u16,
	max_read_len: int,
	flags: u8,
) {
	if dictfile.value_count(v) == 0 || len(surf_span) == 0 {
		return
	}
	val_idx, vfound := dictfile.find_value(v, transmute([]u8)surf_span)
	if !vfound {
		return
	}
	prev_key_idx := max(u32)
	key_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	dec_buf: [MAX_VERIFY_READING_RUNES]u32
	it := dictfile.value_tok_iter(v, val_idx)
	for {
		tok_idx, has_tok := dictfile.value_tok_next(&it)
		if !has_tok do break
		key_idx, kok := dictfile.key_of_token(v, tok_idx)
		if !kok || key_idx == prev_key_idx {
			continue
		}
		prev_key_idx = key_idx
		key_bytes, bok := dictfile.read_key_bytes(v, key_idx, key_buf[:])
		if !bok || len(key_bytes) == 0 {
			continue
		}
		klen, dok := decode_compact_key_to_u32(key_bytes, dec_buf[:])
		if !dok || klen == 0 || klen > max_read_len {
			continue
		}
		collect_add_entry(buf, surf_start, surf_end, dec_buf[:klen], flags)
	}
}

@(private = "file")
collect_single_kanji_entries :: proc(
	v: dictfile.View,
	buf: ^Dict_Collect_Buf,
	r_enc: []u8,
	r_enc_offs: []u32,
	r_u32: []u32,
	M: int,
	target_str: string,
	surf_start, surf_end: u16,
	allow_sokuon: bool,
) {
	if len(v.single_kanji.key_offsets) < 2 {
		return
	}
	sokuon_alts := [4]u8{verify.ENC_KU, verify.ENC_KI, verify.ENC_TSU, verify.ENC_CHI}
	tmp_enc: [32]u8
	dec_buf: [MAX_VERIFY_READING_RUNES]u32
	flags := verify.DICT_FLAG_RENDAKU | (verify.DICT_FLAG_SOKUON if allow_sokuon else u8(0))

	for i in 0 ..< M {
		max_rl := min(MAX_SINGLE_KANJI_READING, M - i)
		for rl in 1 ..= max_rl {
			s_off := r_enc_offs[i]
			e_off := r_enc_offs[i + rl]
			span := r_enc[s_off:e_off]
			if extras_contains_item(v.single_kanji, span, target_str) {
				if klen, dok := decode_compact_key_to_u32(span, dec_buf[:]); dok {
					collect_add_entry(buf, surf_start, surf_end, dec_buf[:klen], flags)
				}
				continue
			}
			if len(span) > len(tmp_enc) {
				continue
			}
			has_rendaku := false
			rendaku_base: u8 = 0
			if i > 0 && r_enc_offs[i + 1] - s_off == 1 {
				base_r := verify.rendaku_unvoice(r_u32[i])
				if base_r != 0 {
					base_b := verify.hira_enc_codepoint(base_r)
					if base_b != 0 {
						has_rendaku = true
						rendaku_base = base_b
					}
				}
			}
			has_sokuon := allow_sokuon && rl >= 2 &&
				verify.hira_enc_codepoint(r_u32[i + rl - 1]) == verify.ENC_XTSU &&
				i + rl < M && verify.is_voiceless_obstruent(r_u32[i + rl]) &&
				r_enc_offs[i + rl] - r_enc_offs[i + rl - 1] == 1

			if has_rendaku {
				copy(tmp_enc[:len(span)], span)
				tmp_enc[0] = rendaku_base
				if extras_contains_item(v.single_kanji, tmp_enc[:len(span)], target_str) {
					if klen, dok := decode_compact_key_to_u32(tmp_enc[:len(span)], dec_buf[:]); dok {
						collect_add_entry(buf, surf_start, surf_end, dec_buf[:klen], flags)
					}
					continue
				}
			}
			if has_sokuon {
				copy(tmp_enc[:len(span)], span)
				matched_sk := false
				for alt_b in sokuon_alts {
					tmp_enc[len(span) - 1] = alt_b
					if extras_contains_item(v.single_kanji, tmp_enc[:len(span)], target_str) {
						if klen, dok := decode_compact_key_to_u32(tmp_enc[:len(span)], dec_buf[:]); dok {
							collect_add_entry(buf, surf_start, surf_end, dec_buf[:klen], flags)
						}
						matched_sk = true
						break
					}
				}
				if matched_sk {
					continue
				}
				if has_rendaku {
					tmp_enc[0] = rendaku_base
					for alt_b in sokuon_alts {
						tmp_enc[len(span) - 1] = alt_b
						if extras_contains_item(v.single_kanji, tmp_enc[:len(span)], target_str) {
							if klen, dok := decode_compact_key_to_u32(tmp_enc[:len(span)], dec_buf[:]); dok {
								collect_add_entry(buf, surf_start, surf_end, dec_buf[:klen], flags)
							}
							break
						}
					}
				}
			}
		}
	}
}

// Verify that `surface` is a valid Japanese conversion of `reading` under `v` (konbu.dict).
// Collects plain-data dictionary reading entries from `v` and delegates all verification logic
// (kana, rendaku, sokuonbin, numerals, decimals, positional-only fractions, dates, counters,
// surface codepoint validity, and protected spans) directly to the Lean-proved `core/verify.verify_reading`.
verify_reading :: proc(v: dictfile.View, reading: string, surface: string) -> bool {
	if len(reading) == 0 || len(surface) == 0 {
		return false
	}

	r_offs: [MAX_VERIFY_READING_RUNES + 1]u32
	M, r_ok := split_runes(reading, r_offs[:], MAX_VERIFY_READING_RUNES)
	if !r_ok || M == 0 {
		return false
	}

	s_offs: [MAX_VERIFY_SURFACE_RUNES + 1]u32
	N, s_ok := split_runes(surface, s_offs[:], MAX_VERIFY_SURFACE_RUNES)
	if !s_ok || N == 0 {
		return false
	}

	r_u32: [MAX_VERIFY_READING_RUNES]u32
	r_enc: [MAX_VERIFY_READING_RUNES * 5]u8
	r_enc_offs: [MAX_VERIFY_READING_RUNES + 1]u32
	enc_pos: u32 = 0
	r_enc_offs[0] = 0
	for i in 0 ..< M {
		b0 := r_offs[i]
		b1 := r_offs[i + 1]
		r, w := utf8.decode_rune_in_string(reading[b0:b1])
		u := u32(r)
		r_u32[i] = u
		eb := verify.hira_enc_codepoint(u)
		if eb != 0 {
			r_enc[enc_pos] = eb
			enc_pos += 1
		} else {
			r_enc[enc_pos] = 255
			enc_pos += 1
			for k in 0 ..< w {
				r_enc[enc_pos] = reading[int(b0) + k]
				enc_pos += 1
			}
		}
		r_enc_offs[i + 1] = enc_pos
	}

	s_u32: [MAX_VERIFY_SURFACE_RUNES]u32
	for j in 0 ..< N {
		r, _ := utf8.decode_rune_in_string(surface[s_offs[j]:s_offs[j + 1]])
		s_u32[j] = u32(r)
	}

	// Fast pre-check via Lean-proved protected-span and codepoint rules before scanning dictionary.
	if !verify.verify_protected_spans(r_u32[:M], s_u32[:N]) {
		return false
	}
	for j in 0 ..< N {
		if !verify.is_valid_surface_codepoint(s_u32[j]) {
			return false
		}
	}

	if !dict_loaded(v) {
		return verify.verify_reading(r_u32[:M], s_u32[:N], nil, nil)
	}

	buf: Dict_Collect_Buf
	dec_buf: [MAX_VERIFY_READING_RUNES]u32
	for j in 0 ..< N {
		sj := s_u32[j]
		starts_kanji := is_cjk_kanji(sj)
		max_sl := min(MAX_VERIFY_DICT_SPAN, N - j)
		for sl in 1 ..= max_sl {
			surf_span := surface[s_offs[j]:s_offs[j + sl]]
			flags: u8 = 0
			if starts_kanji {
				flags |= verify.DICT_FLAG_RENDAKU
			}
			if j + sl < N && is_cjk_kanji(s_u32[j + sl - 1]) {
				flags |= verify.DICT_FLAG_SOKUON
			}
			collect_dict_surface_entries(v, &buf, surf_span, u16(j), u16(j + sl), M, flags)
		}

		// Single kanji extras (v.single_kanji).
		if starts_kanji {
			single_str := surface[s_offs[j]:s_offs[j + 1]]
			collect_single_kanji_entries(
				v, &buf, r_enc[:enc_pos], r_enc_offs[:M + 1], r_u32[:M], M,
				single_str, u16(j), u16(j + 1), j + 1 < N,
			)
		}

		// Kanji iteration mark '々' repeats previous kanji's reading (with rendaku/sokuonbin).
		if sj == 0x3005 && j > 0 && is_cjk_kanji(s_u32[j - 1]) {
			prev_str := surface[s_offs[j - 1]:s_offs[j]]
			flags := verify.DICT_FLAG_RENDAKU | (verify.DICT_FLAG_SOKUON if j + 1 < N else u8(0))
			collect_dict_surface_entries(v, &buf, prev_str, u16(j), u16(j + 1), M, flags)
			collect_single_kanji_entries(
				v, &buf, r_enc[:enc_pos], r_enc_offs[:M + 1], r_u32[:M], M,
				prev_str, u16(j), u16(j + 1), j + 1 < N,
			)
		}

		// Half-width ASCII surface rune matching its full-width counterpart in `reading`
		// (supports Half-width first conversion of readings containing full-width ASCII like `！` -> `!`).
		if sj >= 0x21 && sj <= 0x7E {
			fw_u := sj + 0xFEE0
			fw_arr := [1]u32{fw_u}
			for ri in 0 ..< M {
				if r_u32[ri] == fw_u {
					collect_add_entry(&buf, u16(j), u16(j + 1), fw_arr[:], 0)
					break
				}
			}
			if sj == '\\' {
				yen_arr := [1]u32{0xFFE5}
				for ri in 0 ..< M {
					if r_u32[ri] == 0xFFE5 {
						collect_add_entry(&buf, u16(j), u16(j + 1), yen_arr[:], 0)
						break
					}
				}
			}
		}

		// Symbol extras (v.symbols) for non-kana, non-kanji, non-alphanumeric runes.
		is_hira := sj >= 0x3041 && sj <= 0x3096
		is_kata := sj >= 0x30A1 && sj <= 0x30F6
		is_dig := verify.digit_value(sj, false) != verify.INVALID_DIGIT
		is_ascii_alnum := (sj >= 'A' && sj <= 'Z') || (sj >= 'a' && sj <= 'z')
		if !starts_kanji && !is_hira && !is_kata && sj != 0x30FC && !is_dig && !is_ascii_alnum && len(v.symbols.key_offsets) >= 2 {
			sym_str := surface[s_offs[j]:s_offs[j + 1]]
			for i in 0 ..< M {
				max_rl := min(MAX_SYMBOL_READING, M - i)
				for rl in 1 ..= max_rl {
					span := r_enc[r_enc_offs[i]:r_enc_offs[i + rl]]
					if extras_contains_item(v.symbols, span, sym_str) {
						if klen, dok := decode_compact_key_to_u32(span, dec_buf[:]); dok {
							collect_add_entry(&buf, u16(j), u16(j + 1), dec_buf[:klen], 0)
						}
					}
				}
			}
		}
	}

	return verify.verify_reading(
		r_u32[:M],
		s_u32[:N],
		buf.readings[:buf.reading_len],
		buf.entries[:buf.entry_len],
	)
}

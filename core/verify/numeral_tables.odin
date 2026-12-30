package verify

// Packed little-endian hiragana-encoded literals (up to 7 kana per u64).
// Byte k = `(lit >> (k * 8)) & 0xFF`, matching `hira_enc_codepoint`.
LIT_ZERO       :: u64(0x00000000004D1C) // ぜろ (2)
LIT_REI        :: u64(0x0000000000044C) // れい (2)
LIT_MARU       :: u64(0x00000000004B3E) // まる (2)
LIT_ICHI       :: u64(0x00000000002104) // いち (2)
LIT_IXTSU      :: u64(0x00000000002304) // いっ (2)
LIT_HITO       :: u64(0x00000000002832) // ひと (2)
LIT_HI         :: u64(0x00000000000032) // ひ (1)
LIT_NI         :: u64(0x0000000000002B) // に (1)
LIT_FUTA       :: u64(0x00000000001F35) // ふた (2)
LIT_SAN        :: u64(0x00000000005315) // さん (2)
LIT_MI         :: u64(0x0000000000003F) // み (1)
LIT_MIXTSU     :: u64(0x0000000000233F) // みっ (2)
LIT_YON        :: u64(0x00000000005348) // よん (2)
LIT_SHI        :: u64(0x00000000000017) // し (1)
LIT_YO         :: u64(0x00000000000048) // よ (1)
LIT_YOXTSU     :: u64(0x00000000002348) // よっ (2)
LIT_GO         :: u64(0x00000000000014) // ご (1)
LIT_ITSU       :: u64(0x00000000002404) // いつ (2)
LIT_ROKU       :: u64(0x00000000000F4D) // ろく (2)
LIT_ROXTSU     :: u64(0x0000000000234D) // ろっ (2)
LIT_MU         :: u64(0x00000000000040) // む (1)
LIT_MUXTSU     :: u64(0x00000000002340) // むっ (2)
LIT_NANA       :: u64(0x00000000002A2A) // なな (2)
LIT_SHICHI     :: u64(0x00000000002117) // しち (2)
LIT_HACHI      :: u64(0x0000000000212F) // はち (2)
LIT_HAXTSU     :: u64(0x0000000000232F) // はっ (2)
LIT_YA         :: u64(0x00000000000044) // や (1)
LIT_YAXTSU     :: u64(0x00000000002344) // やっ (2)
LIT_KYUU       :: u64(0x0000000006450D) // きゅう (3)
LIT_KU         :: u64(0x0000000000000F) // く (1)
LIT_KOKONO     :: u64(0x000000002E1313) // ここの (3)
LIT_SEN        :: u64(0x0000000000531B) // せん (2)
LIT_ISSEN      :: u64(0x000000531B2304) // いっせん (4)
LIT_SANZEN     :: u64(0x000000531C5315) // さんぜん (4)
LIT_HASSEN     :: u64(0x000000531B232F) // はっせん (4)
LIT_HYAKU      :: u64(0x000000000F4332) // ひゃく (3)
LIT_IPPYAKU    :: u64(0x00000F43342304) // いっぴゃく (5)
LIT_SANBYAKU   :: u64(0x00000F43335315) // さんびゃく (5)
LIT_ROPPYAKU   :: u64(0x00000F4334234D) // ろっぴゃく (5)
LIT_HAPPYAKU   :: u64(0x00000F4334232F) // はっぴゃく (5)
LIT_HYAXTSU    :: u64(0x00000000234332) // ひゃっ (3)
LIT_SANBYAXTSU :: u64(0x00002343335315) // さんびゃっ (5)
LIT_ROPPYAXTSU :: u64(0x0000234334234D) // ろっぴゃっ (5)
LIT_HAPPYAXTSU :: u64(0x0000234334232F) // はっぴゃっ (5)
LIT_JUU        :: u64(0x00000000064518) // じゅう (3)
LIT_JUXTSU     :: u64(0x00000000234518) // じゅっ (3)
LIT_JIXTSU     :: u64(0x00000000002318) // じっ (2)
LIT_TOO        :: u64(0x00000000000A28) // とお (2)
LIT_MAN        :: u64(0x0000000000533E) // まん (2)
LIT_OKU        :: u64(0x00000000000F0A) // おく (2)
LIT_CHOU       :: u64(0x00000000064721) // ちょう (3)
LIT_TSUITACHI  :: u64(0x000000211F0424) // ついたち (4)
LIT_ICHINICHI  :: u64(0x000000212B2104) // いちにち (4)
LIT_IPPI       :: u64(0x00000000342304) // いっぴ (3)
LIT_FUTSUKA    :: u64(0x000000000B2435) // ふつか (3)
LIT_MIKKA      :: u64(0x000000000B233F) // みっか (3)
LIT_YOKKA      :: u64(0x000000000B2348) // よっか (3)
LIT_ITSUKA     :: u64(0x000000000B2404) // いつか (3)
LIT_MUIKA      :: u64(0x000000000B0440) // むいか (3)
LIT_NANOKA     :: u64(0x000000000B2E2A) // なのか (3)
LIT_NANUKA     :: u64(0x000000000B2C2A) // なぬか (3)
LIT_YOUKA      :: u64(0x000000000B0648) // ようか (3)
LIT_KOKONOKA   :: u64(0x0000000B2E1313) // ここのか (4)
LIT_TOOKA      :: u64(0x000000000B0A28) // とおか (3)
LIT_JUUYOKKA   :: u64(0x000B2348064518) // じゅうよっか (6)
LIT_HATSUKA    :: u64(0x000000000B242F) // はつか (3)
LIT_NIJUUYOKKA :: u64(0x0B23480645182B) // にじゅうよっか (7)
LIT_HITORI     :: u64(0x000000004A2832) // ひとり (3)
LIT_FUTARI     :: u64(0x000000004A1F35) // ふたり (3)
LIT_HATACHI    :: u64(0x00000000211F2F) // はたち (3)
LIT_PAASENTO   :: u64(0x000028531B5731) // ぱーせんと (5)
LIT_DO         :: u64(0x00000000000029) // ど (1)
LIT_TEN        :: u64(0x00000000005326) // てん (2)
LIT_NAKAGURO   :: u64(0x0000004D100B2A) // なかぐろ (4)
LIT_POINTO     :: u64(0x0000002853043D) // ぽいんと (4)
LIT_BUNNO      :: u64(0x000000002E5336) // ぶんの (3)
LIT_SURASSHU   :: u64(0x00004517234919) // すらっしゅ (5)

// Match a single decimal digit `d` (0..=9) against `reading` starting from `mask`.
// When `allow_native` is true, also accepts native Japanese counter stems (ひと/ふた/み/etc.).
@(raven_checked)
match_single_digit :: proc(mask: Mask, d: u8, reading: []u32, allow_native: bool) -> Mask {
	out := Mask{lo = 0, hi = false}
	if mask.lo == 0 {
		return out
	}
	if d == 0 {
		a := advance_lit(mask, reading, LIT_ZERO, 2, false)
		b := advance_lit(mask, reading, LIT_REI, 2, false)
		c := advance_lit(mask, reading, LIT_MARU, 2, false)
		out.lo = a.lo | b.lo | c.lo
		out.hi = a.hi || b.hi || c.hi
		return out
	}
	if d == 1 {
		a := advance_lit(mask, reading, LIT_ICHI, 2, false)
		b := advance_lit(mask, reading, LIT_IXTSU, 2, true)
		out.lo = a.lo | b.lo
		out.hi = a.hi || b.hi
		if allow_native {
			c := advance_lit(mask, reading, LIT_HITO, 2, false)
			e := advance_lit(mask, reading, LIT_HI, 1, false)
			out.lo = out.lo | c.lo | e.lo
			out.hi = out.hi || c.hi || e.hi
		}
		return out
	}
	if d == 2 {
		a := advance_lit(mask, reading, LIT_NI, 1, false)
		out = a
		if allow_native {
			b := advance_lit(mask, reading, LIT_FUTA, 2, false)
			out.lo = out.lo | b.lo
			out.hi = out.hi || b.hi
		}
		return out
	}
	if d == 3 {
		a := advance_lit(mask, reading, LIT_SAN, 2, false)
		out = a
		if allow_native {
			b := advance_lit(mask, reading, LIT_MI, 1, false)
			c := advance_lit(mask, reading, LIT_MIXTSU, 2, true)
			out.lo = out.lo | b.lo | c.lo
			out.hi = out.hi || b.hi || c.hi
		}
		return out
	}
	if d == 4 {
		a := advance_lit(mask, reading, LIT_YON, 2, false)
		b := advance_lit(mask, reading, LIT_SHI, 1, false)
		c := advance_lit(mask, reading, LIT_YO, 1, false)
		out.lo = a.lo | b.lo | c.lo
		out.hi = a.hi || b.hi || c.hi
		if allow_native {
			e := advance_lit(mask, reading, LIT_YOXTSU, 2, true)
			out.lo = out.lo | e.lo
			out.hi = out.hi || e.hi
		}
		return out
	}
	if d == 5 {
		a := advance_lit(mask, reading, LIT_GO, 1, false)
		out = a
		if allow_native {
			b := advance_lit(mask, reading, LIT_ITSU, 2, false)
			out.lo = out.lo | b.lo
			out.hi = out.hi || b.hi
		}
		return out
	}
	if d == 6 {
		a := advance_lit(mask, reading, LIT_ROKU, 2, false)
		b := advance_lit(mask, reading, LIT_ROXTSU, 2, true)
		out.lo = a.lo | b.lo
		out.hi = a.hi || b.hi
		if allow_native {
			c := advance_lit(mask, reading, LIT_MU, 1, false)
			e := advance_lit(mask, reading, LIT_MUXTSU, 2, true)
			out.lo = out.lo | c.lo | e.lo
			out.hi = out.hi || c.hi || e.hi
		}
		return out
	}
	if d == 7 {
		a := advance_lit(mask, reading, LIT_NANA, 2, false)
		b := advance_lit(mask, reading, LIT_SHICHI, 2, false)
		out.lo = a.lo | b.lo
		out.hi = a.hi || b.hi
		return out
	}
	if d == 8 {
		a := advance_lit(mask, reading, LIT_HACHI, 2, false)
		b := advance_lit(mask, reading, LIT_HAXTSU, 2, true)
		out.lo = a.lo | b.lo
		out.hi = a.hi || b.hi
		if allow_native {
			c := advance_lit(mask, reading, LIT_YA, 1, false)
			e := advance_lit(mask, reading, LIT_YAXTSU, 2, true)
			out.lo = out.lo | c.lo | e.lo
			out.hi = out.hi || c.hi || e.hi
		}
		return out
	}
	if d == 9 {
		a := advance_lit(mask, reading, LIT_KYUU, 3, false)
		b := advance_lit(mask, reading, LIT_KU, 1, false)
		out.lo = a.lo | b.lo
		out.hi = a.hi || b.hi
		if allow_native {
			c := advance_lit(mask, reading, LIT_KOKONO, 3, false)
			out.lo = out.lo | c.lo
			out.hi = out.hi || c.hi
		}
		return out
	}
	return out
}

// Match standard modern Japanese place-value multiplier readings (2..=9) before 千/百/十/万/億/兆
// (excludes non-place variants し/よ/しち/く and unconditioned sokuonbin).
@(raven_checked)
match_place_digit :: proc(mask: Mask, d: u8, reading: []u32) -> Mask {
	if mask.lo == 0 {
		return Mask{lo = 0, hi = false}
	}
	if d == 2 { return advance_lit(mask, reading, LIT_NI, 1, false) }
	if d == 3 { return advance_lit(mask, reading, LIT_SAN, 2, false) }
	if d == 4 { return advance_lit(mask, reading, LIT_YON, 2, false) }
	if d == 5 { return advance_lit(mask, reading, LIT_GO, 1, false) }
	if d == 6 { return advance_lit(mask, reading, LIT_ROKU, 2, false) }
	if d == 7 { return advance_lit(mask, reading, LIT_NANA, 2, false) }
	if d == 8 { return advance_lit(mask, reading, LIT_HACHI, 2, false) }
	if d == 9 { return advance_lit(mask, reading, LIT_KYUU, 3, false) }
	return Mask{lo = 0, hi = false}
}

// Match a 1..=9999 Japanese positional numeral group (千/百/十/ones) with standard
// euphonic forms (さんぜん/はっせん/いっぴゃく/さんびゃく/ろっぴゃく/はっぴゃく/じゅっ/じっ/とお).
@(raven_checked)
match_group_9999 :: proc(mask: Mask, n: u64, is_final: bool, reading: []u32) -> Mask {
	empty := Mask{lo = 0, hi = false}
	if mask.lo == 0 || n == 0 || n > 9999 {
		return empty
	}
	cur := mask
	th := (n / 1000) % 10
	hu := (n / 100) % 10
	te := (n / 10) % 10
	on := n % 10

	if th > 0 {
		nxt := empty
		if th == 1 {
			a := advance_lit(cur, reading, LIT_SEN, 2, false)
			b := advance_lit(cur, reading, LIT_ISSEN, 4, false)
			nxt = Mask{lo = a.lo | b.lo, hi = a.hi || b.hi}
		} else if th == 3 {
			nxt = advance_lit(cur, reading, LIT_SANZEN, 4, false)
		} else if th == 8 {
			nxt = advance_lit(cur, reading, LIT_HASSEN, 4, false)
		} else {
			dm := match_place_digit(cur, u8(th), reading)
			nxt = advance_lit(dm, reading, LIT_SEN, 2, false)
		}
		cur = nxt
		if cur.lo == 0 && !cur.hi {
			return empty
		}
	}

	if hu > 0 {
		at_end := is_final && te == 0 && on == 0
		nxt := empty
		if hu == 1 {
			a := advance_lit(cur, reading, LIT_HYAKU, 3, false)
			b := advance_lit(cur, reading, LIT_IPPYAKU, 5, false)
			nxt = Mask{lo = a.lo | b.lo, hi = a.hi || b.hi}
			if at_end {
				c := advance_lit(cur, reading, LIT_HYAXTSU, 3, true)
				nxt = Mask{lo = nxt.lo | c.lo, hi = nxt.hi || c.hi}
			}
		} else if hu == 3 {
			nxt = advance_lit(cur, reading, LIT_SANBYAKU, 5, false)
			if at_end {
				c := advance_lit(cur, reading, LIT_SANBYAXTSU, 5, true)
				nxt = Mask{lo = nxt.lo | c.lo, hi = nxt.hi || c.hi}
			}
		} else if hu == 6 {
			nxt = advance_lit(cur, reading, LIT_ROPPYAKU, 5, false)
			if at_end {
				c := advance_lit(cur, reading, LIT_ROPPYAXTSU, 5, true)
				nxt = Mask{lo = nxt.lo | c.lo, hi = nxt.hi || c.hi}
			}
		} else if hu == 8 {
			nxt = advance_lit(cur, reading, LIT_HAPPYAKU, 5, false)
			if at_end {
				c := advance_lit(cur, reading, LIT_HAPPYAXTSU, 5, true)
				nxt = Mask{lo = nxt.lo | c.lo, hi = nxt.hi || c.hi}
			}
		} else {
			dm := match_place_digit(cur, u8(hu), reading)
			nxt = advance_lit(dm, reading, LIT_HYAKU, 3, false)
			if at_end {
				c := advance_lit(dm, reading, LIT_HYAXTSU, 3, true)
				nxt = Mask{lo = nxt.lo | c.lo, hi = nxt.hi || c.hi}
			}
		}
		cur = nxt
		if cur.lo == 0 && !cur.hi {
			return empty
		}
	}

	if te > 0 {
		at_end := is_final && on == 0
		nxt := empty
		if te == 1 {
			nxt = advance_lit(cur, reading, LIT_JUU, 3, false)
			if at_end {
				a := advance_lit(cur, reading, LIT_JUXTSU, 3, true)
				b := advance_lit(cur, reading, LIT_JIXTSU, 2, true)
				nxt = Mask{lo = nxt.lo | a.lo | b.lo, hi = nxt.hi || a.hi || b.hi}
				if n == 10 {
					c := advance_lit(cur, reading, LIT_TOO, 2, false)
					nxt = Mask{lo = nxt.lo | c.lo, hi = nxt.hi || c.hi}
				}
			}
		} else {
			dm := match_place_digit(cur, u8(te), reading)
			nxt = advance_lit(dm, reading, LIT_JUU, 3, false)
			if at_end {
				a := advance_lit(dm, reading, LIT_JUXTSU, 3, true)
				b := advance_lit(dm, reading, LIT_JIXTSU, 2, true)
				nxt = Mask{lo = nxt.lo | a.lo | b.lo, hi = nxt.hi || a.hi || b.hi}
			}
		}
		cur = nxt
		if cur.lo == 0 && !cur.hi {
			return empty
		}
	}

	if on > 0 {
		if is_final {
			cur = match_single_digit(cur, u8(on), reading, n < 10)
		} else if on == 1 {
			a := advance_lit(cur, reading, LIT_ICHI, 2, false)
			b := advance_lit(cur, reading, LIT_IXTSU, 2, true)
			cur = Mask{lo = a.lo | b.lo, hi = a.hi || b.hi}
		} else if on == 8 {
			a := advance_lit(cur, reading, LIT_HACHI, 2, false)
			b := advance_lit(cur, reading, LIT_HAXTSU, 2, true)
			cur = Mask{lo = a.lo | b.lo, hi = a.hi || b.hi}
		} else {
			cur = match_place_digit(cur, u8(on), reading)
		}
	}
	return cur
}

// Special Japanese date-of-month, person-counter, and age readings
// (1日=ついたち/いちにち/いっぴ, 2日..10日/14日/20日/24日, 1人=ひとり, 2人=ふたり, 20歳/才=はたち).
@(raven_checked)
match_special_counter :: proc(mask: Mask, val: u64, next_r: u32, reading: []u32) -> Mask {
	empty := Mask{lo = 0, hi = false}
	if mask.lo == 0 {
		return empty
	}
	if next_r == 0x65E5 { // 日
		if val == 1 {
			a := advance_lit(mask, reading, LIT_TSUITACHI, 4, false)
			b := advance_lit(mask, reading, LIT_ICHINICHI, 4, false)
			c := advance_lit(mask, reading, LIT_IPPI, 3, false)
			return Mask{lo = a.lo | b.lo | c.lo, hi = a.hi || b.hi || c.hi}
		}
		if val == 2  { return advance_lit(mask, reading, LIT_FUTSUKA, 3, false) }
		if val == 3  { return advance_lit(mask, reading, LIT_MIKKA, 3, false) }
		if val == 4  { return advance_lit(mask, reading, LIT_YOKKA, 3, false) }
		if val == 5  { return advance_lit(mask, reading, LIT_ITSUKA, 3, false) }
		if val == 6  { return advance_lit(mask, reading, LIT_MUIKA, 3, false) }
		if val == 7 {
			a := advance_lit(mask, reading, LIT_NANOKA, 3, false)
			b := advance_lit(mask, reading, LIT_NANUKA, 3, false)
			return Mask{lo = a.lo | b.lo, hi = a.hi || b.hi}
		}
		if val == 8  { return advance_lit(mask, reading, LIT_YOUKA, 3, false) }
		if val == 9  { return advance_lit(mask, reading, LIT_KOKONOKA, 4, false) }
		if val == 10 { return advance_lit(mask, reading, LIT_TOOKA, 3, false) }
		if val == 14 { return advance_lit(mask, reading, LIT_JUUYOKKA, 6, false) }
		if val == 20 { return advance_lit(mask, reading, LIT_HATSUKA, 3, false) }
		if val == 24 { return advance_lit(mask, reading, LIT_NIJUUYOKKA, 7, false) }
		return empty
	}
	if next_r == 0x4EBA { // 人
		if val == 1 { return advance_lit(mask, reading, LIT_HITORI, 3, false) }
		if val == 2 { return advance_lit(mask, reading, LIT_FUTARI, 3, false) }
		return empty
	}
	if next_r == 0x6B73 || next_r == 0x624D { // 歳, 才
		if val == 20 { return advance_lit(mask, reading, LIT_HATACHI, 3, false) }
		return empty
	}
	return empty
}


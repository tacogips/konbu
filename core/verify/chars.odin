package verify

// Pure Japanese reading verifier: character classification, kana normalization,
// and phonological helpers (rendaku and sokuonbin).
// All procedures operate on Unicode scalar codepoints (`u32`) with zero
// allocations and no external dependencies beyond `raven:spec`.

MAX_READING_RUNES       :: u32(64)
MAX_SURFACE_RUNES       :: u32(128)
MAX_KANJI_NUMERAL_RUNES :: u32(32)
MAX_DICT_READINGS       :: u32(65536)
MAX_DICT_ENTRIES        :: u32(4096)

DICT_FLAG_RENDAKU :: u8(1)
DICT_FLAG_SOKUON  :: u8(2)

INVALID_DIGIT   :: u8(255)
MAX_NUMERAL_VAL :: u64(9999_9999_9999_9999) // 9999兆

// Encoded hiragana bytes (`hira_enc_codepoint` values) for sokuonbin checks.
ENC_KI   :: u8(0x304D - 0x3041 + 1) // き = 13
ENC_KU   :: u8(0x304F - 0x3041 + 1) // く = 15
ENC_CHI  :: u8(0x3061 - 0x3041 + 1) // ち = 33
ENC_XTSU :: u8(0x3063 - 0x3041 + 1) // っ = 35
ENC_TSU  :: u8(0x3064 - 0x3041 + 1) // つ = 36

// Bitmask of reachable reading positions in 0..=MAX_READING_RUNES (0..=64).
// `lo` holds bits 0..63; `hi` holds position 64.
Mask :: struct {
	lo: u64,
	hi: bool,
}

// Plain-data dictionary reading entry supplied by the caller.
// `dict_readings[read_off ..< read_off + read_len]` contains the dictionary's
// reading codepoints for surface span `[surf_start, surf_end)`.
Dict_Entry :: struct {
	surf_start: u16,
	surf_end:   u16,
	read_off:   u32,
	read_len:   u16,
	flags:      u8,
}

// Result of parsing an Arabic/full-width or kanji numeral inside `surface`.
Parsed_Num :: struct {
	end_pos:  u32,
	val:      u64,
	n_digits: u32,
	has_val:  bool,
	ok:       bool,
}

// Reject ASCII control (< 0x20, 0x7F), C1 control (0x80..=0x9F), and PUA (0xE000..=0xF8FF).
@(raven_checked)
is_valid_surface_codepoint :: proc(r: u32) -> bool {
	if r < 0x20 {
		return false
	}
	if r >= 0x7F && r <= 0x9F {
		return false
	}
	if r >= 0xE000 && r <= 0xF8FF {
		return false
	}
	return true
}

// True iff reading codepoint `r_read` and surface codepoint `r_surf` match directly,
// via hiragana <-> full-width katakana (U+3041..U+3096 <-> U+30A1..U+30F6),
// or ASCII space (U+0020) <-> ideographic space (U+3000).
@(raven_checked)
runes_kana_equivalent :: proc(r_read: u32, r_surf: u32) -> bool {
	if r_read == r_surf {
		return true
	}
	if r_read >= 0x3041 && r_read <= 0x3096 && r_surf == r_read + 0x60 {
		return true
	}
	if r_read >= 0x30A1 && r_read <= 0x30F6 && r_surf == r_read - 0x60 {
		return true
	}
	if (r_read == 0x20 && r_surf == 0x3000) || (r_read == 0x3000 && r_surf == 0x20) {
		return true
	}
	return false
}

// Encode hiragana or katakana (U+3041..U+3096 / U+30A1..U+30F6) into 1..=86,
// prolonged sound mark 'ー' (U+30FC) into 87, and any other codepoint into 0.
@(raven_checked)
hira_enc_codepoint :: proc(r: u32) -> u8 {
	h := r
	if h >= 0x30A1 && h <= 0x30F6 {
		h = h - 0x60
	}
	if h >= 0x3041 && h <= 0x3096 {
		return u8(h - 0x3041 + 1)
	}
	if h == 0x30FC {
		return 87
	}
	return 0
}

// True iff `r` (hiragana or katakana) has a voiceless obstruent onset (k, s, t, p rows)
// that conditions Japanese sokuonbin ('っ').
@(raven_checked)
is_voiceless_obstruent :: proc(r: u32) -> bool {
	h := r
	if h >= 0x30A1 && h <= 0x30F6 {
		h = h - 0x60
	}
	// か き く け こ (0x304B, 0x304D, 0x304F, 0x3051, 0x3053)
	if h == 0x304B || h == 0x304D || h == 0x304F || h == 0x3051 || h == 0x3053 {
		return true
	}
	// さ し す せ そ (0x3055, 0x3057, 0x3059, 0x305B, 0x305D)
	if h == 0x3055 || h == 0x3057 || h == 0x3059 || h == 0x305B || h == 0x305D {
		return true
	}
	// た ち つ て と (0x305F, 0x3061, 0x3064, 0x3066, 0x3068)
	if h == 0x305F || h == 0x3061 || h == 0x3064 || h == 0x3066 || h == 0x3068 {
		return true
	}
	// ぱ ぴ ぷ ぺ ぽ (0x3071, 0x3074, 0x3077, 0x307A, 0x307D)
	if h == 0x3071 || h == 0x3074 || h == 0x3077 || h == 0x307A || h == 0x307D {
		return true
	}
	return false
}

// Map a voiced or handakuon kana (hiragana or katakana) back to its unvoiced
// hiragana base for rendaku matching. Returns 0 when `r` is not voiced/handakuon.
@(raven_checked)
rendaku_unvoice :: proc(r: u32) -> u32 {
	h := r
	if h >= 0x30A1 && h <= 0x30F6 {
		h = h - 0x60
	}
	// が ぎ ぐ げ ご -> か き く け こ
	if h == 0x304C || h == 0x304E || h == 0x3050 || h == 0x3052 || h == 0x3054 {
		return h - 1
	}
	// ざ じ ず ぜ ぞ -> さ し す せ そ
	if h == 0x3056 || h == 0x3058 || h == 0x305A || h == 0x305C || h == 0x305E {
		return h - 1
	}
	// だ ぢ -> た ち
	if h == 0x3060 || h == 0x3062 {
		return h - 1
	}
	// づ で ど -> つ て と
	if h == 0x3065 || h == 0x3067 || h == 0x3069 {
		return h - 1
	}
	// ば び ぶ べ ぼ -> は ひ ふ へ ほ
	if h == 0x3070 || h == 0x3073 || h == 0x3076 || h == 0x3079 || h == 0x307C {
		return h - 1
	}
	// ぱ ぴ ぷ ぺ ぽ -> は ひ ふ へ ほ
	if h == 0x3071 || h == 0x3074 || h == 0x3077 || h == 0x307A || h == 0x307D {
		return h - 2
	}
	return 0
}

// Decode a decimal digit ('0'..'9' or '０'..'９') when `is_kanji` is false,
// or a kanji digit ('〇', '零', '一'..'九') when `is_kanji` is true.
// Returns 0..=9 on match, or INVALID_DIGIT (255) otherwise.
@(raven_checked)
digit_value :: proc(r: u32, is_kanji: bool) -> u8 {
	if !is_kanji {
		if r >= 0x30 && r <= 0x39 {
			return u8(r - 0x30)
		}
		if r >= 0xFF10 && r <= 0xFF19 {
			return u8(r - 0xFF10)
		}
		return INVALID_DIGIT
	}
	if r == 0x3007 || r == 0x96F6 { return 0 } // 〇, 零
	if r == 0x4E00 { return 1 }                // 一
	if r == 0x4E8C { return 2 }                // 二
	if r == 0x4E09 { return 3 }                // 三
	if r == 0x56DB { return 4 }                // 四
	if r == 0x4E94 { return 5 }                // 五
	if r == 0x516D { return 6 }                // 六
	if r == 0x4E03 { return 7 }                // 七
	if r == 0x516B { return 8 }                // 八
	if r == 0x4E5D { return 9 }                // 九
	return INVALID_DIGIT
}

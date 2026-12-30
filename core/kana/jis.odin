package kana

// Pure JIS X 6002 / macOS Kana keyboard layout lookup and voicing (゛/゜) rules.
// Table entries follow JIS X 6002:1980 and Google Mozc's macOS JIS/ANSI Kana map
// (`src/data/preedit/mac-kana.tsv`, revision 83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb, BSD-3-Clause),
// indexed by macOS HIToolbox virtual key codes (0x00..=0x5F), independent of the active Latin layout.
// Non-JIS (ANSI) keyboards without 0x5D (kVK_JIS_Yen) or 0x5E (kVK_JIS_Underscore) still reach
// every kana via 0x32 (kVK_ANSI_Grave -> 'ろ') and Shift+0x1B (kVK_ANSI_Minus -> 'ー').

JIS_KEY_TABLE_LEN :: u16(96) // covers virtual key codes 0x00..=0x5F

KANA_DAKUTEN    :: u32(0x309B) // ゛
KANA_HANDAKUTEN :: u32(0x309C) // ゜

// Look up the Unicode codepoint for macOS virtual key code `key_code` and `shifted` in JIS Kana mode.
// Returns 0 when `key_code` is outside 0x00..=0x5F or has no JIS kana binding.
@(raven_checked)
jis_kana_lookup :: proc(key_code: u16, shifted: bool) -> u32 {
	if key_code >= JIS_KEY_TABLE_LEN {
		return 0
	}
	if shifted {
		// Shifted table (0x00..=0x5F): distinct shifted kana where JIS/macOS defines one,
		// otherwise the unshifted kana of that key, or 0 for non-kana key codes.
		sh := [96]u32{
			// 0x00..=0x07: A(ち), S(と), D(し), F(は), H(く), G(き), Shift+Z(っ), X(さ)
			0x3061, 0x3068, 0x3057, 0x306F, 0x304F, 0x304D, 0x3063, 0x3055,
			// 0x08..=0x0F: C(そ), Shift+V(ゐ), ISO_Section(-), B(こ), Q(た), W(て), Shift+E(ぃ), R(す)
			0x305D, 0x3090, 0x0000, 0x3053, 0x305F, 0x3066, 0x3043, 0x3059,
			// 0x10..=0x17: Y(ん), T(か), 1(ぬ), 2(ふ), Shift+3(ぁ), Shift+4(ぅ), Shift+6(ぉ), Shift+5(ぇ)
			0x3093, 0x304B, 0x306C, 0x3075, 0x3041, 0x3045, 0x3049, 0x3047,
			// 0x18..=0x1F: Shift+Equal(ゑ), Shift+9(ょ), Shift+7(ゃ), Shift+Minus(ー), Shift+8(ゅ), Shift+0(を), Shift+RightBracket(「), O(ら)
			0x3091, 0x3087, 0x3083, 0x30FC, 0x3085, 0x3092, 0x300C, 0x3089,
			// 0x20..=0x27: U(な), LeftBracket(゛), I(に), P(せ), Return(-), L(り), J(ま), Shift+Quote(ヶ)
			0x306A, 0x309B, 0x306B, 0x305B, 0x0000, 0x308A, 0x307E, 0x30F6,
			// 0x28..=0x2F: K(の), Semicolon(れ), Shift+Backslash(」), Shift+Comma(、), Shift+Slash(・), N(み), M(も), Shift+Period(。)
			0x306E, 0x308C, 0x300D, 0x3001, 0x30FB, 0x307F, 0x3082, 0x3002,
			// 0x30..=0x37: Tab(-), Space(-), Grave(ろ), Delete(-), -, Escape(-), -, -
			0x0000, 0x0000, 0x308D, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
			// 0x38..=0x3F: modifiers/function keys
			0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
			// 0x40..=0x47: keypad/function keys
			0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
			// 0x48..=0x4F: keypad/function keys
			0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
			// 0x50..=0x57: keypad/function keys
			0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
			// 0x58..=0x5F: keypad 6..9(-), JIS_Yen(ー), JIS_Underscore(ろ), JIS_KeypadComma(、)
			0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x30FC, 0x308D, 0x3001,
		}
		return sh[key_code]
	}

	// Unshifted table (0x00..=0x5F).
	unsh := [96]u32{
		// 0x00..=0x07: A(ち), S(と), D(し), F(は), H(く), G(き), Z(つ), X(さ)
		0x3061, 0x3068, 0x3057, 0x306F, 0x304F, 0x304D, 0x3064, 0x3055,
		// 0x08..=0x0F: C(そ), V(ひ), ISO_Section(-), B(こ), Q(た), W(て), E(い), R(す)
		0x305D, 0x3072, 0x0000, 0x3053, 0x305F, 0x3066, 0x3044, 0x3059,
		// 0x10..=0x17: Y(ん), T(か), 1(ぬ), 2(ふ), 3(あ), 4(う), 6(お), 5(え)
		0x3093, 0x304B, 0x306C, 0x3075, 0x3042, 0x3046, 0x304A, 0x3048,
		// 0x18..=0x1F: Equal(へ), 9(よ), 7(や), Minus(ほ), 8(ゆ), 0(わ), RightBracket(゜), O(ら)
		0x3078, 0x3088, 0x3084, 0x307B, 0x3086, 0x308F, 0x309C, 0x3089,
		// 0x20..=0x27: U(な), LeftBracket(゛), I(に), P(せ), Return(-), L(り), J(ま), Quote(け)
		0x306A, 0x309B, 0x306B, 0x305B, 0x0000, 0x308A, 0x307E, 0x3051,
		// 0x28..=0x2F: K(の), Semicolon(れ), Backslash(む), Comma(ね), Slash(め), N(み), M(も), Period(る)
		0x306E, 0x308C, 0x3080, 0x306D, 0x3081, 0x307F, 0x3082, 0x308B,
		// 0x30..=0x37: Tab(-), Space(-), Grave(ろ), Delete(-), -, Escape(-), -, -
		0x0000, 0x0000, 0x308D, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
		// 0x38..=0x3F: modifiers/function keys
		0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
		// 0x40..=0x47: keypad/function keys
		0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
		// 0x48..=0x4F: keypad/function keys
		0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
		// 0x50..=0x57: keypad/function keys
		0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x0000,
		// 0x58..=0x5F: keypad 6..9(-), JIS_Yen(ー), JIS_Underscore(ろ), JIS_KeypadComma(、)
		0x0000, 0x0000, 0x0000, 0x0000, 0x0000, 0x30FC, 0x308D, 0x3001,
	}
	return unsh[key_code]
}

// Map macOS number-row virtual key codes 1..9 to digit 1..9, or 0 for any other key code.
// Used during candidate selection in Kana mode so unshifted 1..9 still select candidates.
@(raven_checked)
jis_number_key :: proc(key_code: u16) -> u8 {
	if key_code == 0x12 { return 1 } // kVK_ANSI_1
	if key_code == 0x13 { return 2 } // kVK_ANSI_2
	if key_code == 0x14 { return 3 } // kVK_ANSI_3
	if key_code == 0x15 { return 4 } // kVK_ANSI_4
	if key_code == 0x17 { return 5 } // kVK_ANSI_5
	if key_code == 0x16 { return 6 } // kVK_ANSI_6
	if key_code == 0x1A { return 7 } // kVK_ANSI_7
	if key_code == 0x1C { return 8 } // kVK_ANSI_8
	if key_code == 0x19 { return 9 } // kVK_ANSI_9
	return 0
}

// Apply a voicing mark (`KANA_DAKUTEN` ゛ or `KANA_HANDAKUTEN` ゜) to hiragana codepoint `base`.
// Returns the precomposed voiced/half-voiced codepoint for exactly the hiragana that have one
// (う, か..こ, さ..そ, た..と, は..ほ for ゛; は..ほ for ゜), and returns `base` unchanged otherwise.
@(raven_checked)
apply_voicing :: proc(base: u32, mark: u32) -> u32 {
	if mark == KANA_DAKUTEN {
		if base == 0x3046 { // う -> ゔ
			return 0x3094
		}
		// か き く け こ -> が ぎ ぐ げ ご
		if base == 0x304B || base == 0x304D || base == 0x304F || base == 0x3051 || base == 0x3053 {
			return base + 1
		}
		// さ し す せ そ -> ざ じ ず ぜ ぞ
		if base == 0x3055 || base == 0x3057 || base == 0x3059 || base == 0x305B || base == 0x305D {
			return base + 1
		}
		// た ち つ て と -> だ ぢ づ で ど
		if base == 0x305F || base == 0x3061 || base == 0x3064 || base == 0x3066 || base == 0x3068 {
			return base + 1
		}
		// は ひ ふ へ ほ -> ば び ぶ べ ぼ
		if base == 0x306F || base == 0x3072 || base == 0x3075 || base == 0x3078 || base == 0x307B {
			return base + 1
		}
		return base
	}
	if mark == KANA_HANDAKUTEN {
		// は ひ ふ へ ほ -> ぱ ぴ ぷ ぺ ぽ
		if base == 0x306F || base == 0x3072 || base == 0x3075 || base == 0x3078 || base == 0x307B {
			return base + 2
		}
		return base
	}
	return base
}

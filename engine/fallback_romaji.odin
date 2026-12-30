package engine

import "base:runtime"
import "core:unicode/utf8"
import "konbu:core/kana"

@(private = "file")
Fallback_Romaji_Spec :: struct {
	inp:   string,
	out:   string,
	carry: string,
}

// Built-in fallback romaji-to-hiragana table used when konbu.dict is missing or unreadable
// so kana input still works and commits as kana per design 14.
@(private = "file")
FALLBACK_ROMAJI_RULES :: [?]Fallback_Romaji_Spec{
	{"-", "ー", ""},
	{"~", "〜", ""},
	{".", "。", ""},
	{",", "、", ""},
	{"z/", "・", ""},
	{"z.", "…", ""},
	{"z,", "‥", ""},
	{"zh", "←", ""},
	{"zj", "↓", ""},
	{"zk", "↑", ""},
	{"zl", "→", ""},
	{"z-", "〜", ""},
	{"z[", "『", ""},
	{"z]", "』", ""},
	{"[", "「", ""},
	{"]", "」", ""},
	{"va", "ゔぁ", ""},
	{"vi", "ゔぃ", ""},
	{"vu", "ゔ", ""},
	{"ve", "ゔぇ", ""},
	{"vo", "ゔぉ", ""},
	{"vya", "ゔゃ", ""},
	{"vyi", "ゔぃ", ""},
	{"vyu", "ゔゅ", ""},
	{"vye", "ゔぇ", ""},
	{"vyo", "ゔょ", ""},
	{"qq", "っ", "q"},
	{"vv", "っ", "v"},
	{"ll", "っ", "l"},
	{"xx", "っ", "x"},
	{"kk", "っ", "k"},
	{"gg", "っ", "g"},
	{"ss", "っ", "s"},
	{"zz", "っ", "z"},
	{"jj", "っ", "j"},
	{"tt", "っ", "t"},
	{"tch", "っ", "ch"},
	{"dd", "っ", "d"},
	{"hh", "っ", "h"},
	{"ff", "っ", "f"},
	{"bb", "っ", "b"},
	{"pp", "っ", "p"},
	{"mm", "っ", "m"},
	{"yy", "っ", "y"},
	{"rr", "っ", "r"},
	{"ww", "っ", "w"},
	{"www", "w", "ww"},
	{"cc", "っ", "c"},
	{"kya", "きゃ", ""},
	{"kyi", "きぃ", ""},
	{"kyu", "きゅ", ""},
	{"kye", "きぇ", ""},
	{"kyo", "きょ", ""},
	{"gya", "ぎゃ", ""},
	{"gyi", "ぎぃ", ""},
	{"gyu", "ぎゅ", ""},
	{"gye", "ぎぇ", ""},
	{"gyo", "ぎょ", ""},
	{"sya", "しゃ", ""},
	{"syi", "しぃ", ""},
	{"syu", "しゅ", ""},
	{"sye", "しぇ", ""},
	{"syo", "しょ", ""},
	{"sha", "しゃ", ""},
	{"shi", "し", ""},
	{"shu", "しゅ", ""},
	{"she", "しぇ", ""},
	{"sho", "しょ", ""},
	{"zya", "じゃ", ""},
	{"zyi", "じぃ", ""},
	{"zyu", "じゅ", ""},
	{"zye", "じぇ", ""},
	{"zyo", "じょ", ""},
	{"tya", "ちゃ", ""},
	{"tyi", "ちぃ", ""},
	{"tyu", "ちゅ", ""},
	{"tye", "ちぇ", ""},
	{"tyo", "ちょ", ""},
	{"cha", "ちゃ", ""},
	{"chi", "ち", ""},
	{"chu", "ちゅ", ""},
	{"che", "ちぇ", ""},
	{"cho", "ちょ", ""},
	{"cya", "ちゃ", ""},
	{"cyi", "ちぃ", ""},
	{"cyu", "ちゅ", ""},
	{"cye", "ちぇ", ""},
	{"cyo", "ちょ", ""},
	{"dya", "ぢゃ", ""},
	{"dyi", "ぢぃ", ""},
	{"dyu", "ぢゅ", ""},
	{"dye", "ぢぇ", ""},
	{"dyo", "ぢょ", ""},
	{"tsa", "つぁ", ""},
	{"tsi", "つぃ", ""},
	{"tse", "つぇ", ""},
	{"tso", "つぉ", ""},
	{"tha", "てゃ", ""},
	{"thi", "てぃ", ""},
	{"t'i", "てぃ", ""},
	{"thu", "てゅ", ""},
	{"the", "てぇ", ""},
	{"tho", "てょ", ""},
	{"t'yu", "てゅ", ""},
	{"dha", "でゃ", ""},
	{"dhi", "でぃ", ""},
	{"d'i", "でぃ", ""},
	{"dhu", "でゅ", ""},
	{"dhe", "でぇ", ""},
	{"dho", "でょ", ""},
	{"d'yu", "でゅ", ""},
	{"twa", "とぁ", ""},
	{"twi", "とぃ", ""},
	{"twu", "とぅ", ""},
	{"twe", "とぇ", ""},
	{"two", "とぉ", ""},
	{"t'u", "とぅ", ""},
	{"dwa", "どぁ", ""},
	{"dwi", "どぃ", ""},
	{"dwu", "どぅ", ""},
	{"dwe", "どぇ", ""},
	{"dwo", "どぉ", ""},
	{"d'u", "どぅ", ""},
	{"nya", "にゃ", ""},
	{"nyi", "にぃ", ""},
	{"nyu", "にゅ", ""},
	{"nye", "にぇ", ""},
	{"nyo", "にょ", ""},
	{"hya", "ひゃ", ""},
	{"hyi", "ひぃ", ""},
	{"hyu", "ひゅ", ""},
	{"hye", "ひぇ", ""},
	{"hyo", "ひょ", ""},
	{"bya", "びゃ", ""},
	{"byi", "びぃ", ""},
	{"byu", "びゅ", ""},
	{"bye", "びぇ", ""},
	{"byo", "びょ", ""},
	{"pya", "ぴゃ", ""},
	{"pyi", "ぴぃ", ""},
	{"pyu", "ぴゅ", ""},
	{"pye", "ぴぇ", ""},
	{"pyo", "ぴょ", ""},
	{"fa", "ふぁ", ""},
	{"fi", "ふぃ", ""},
	{"fu", "ふ", ""},
	{"fe", "ふぇ", ""},
	{"fo", "ふぉ", ""},
	{"fya", "ふゃ", ""},
	{"fyu", "ふゅ", ""},
	{"fyo", "ふょ", ""},
	{"hwa", "ふぁ", ""},
	{"hwi", "ふぃ", ""},
	{"hwe", "ふぇ", ""},
	{"hwo", "ふぉ", ""},
	{"hwyu", "ふゅ", ""},
	{"mya", "みゃ", ""},
	{"myi", "みぃ", ""},
	{"myu", "みゅ", ""},
	{"mye", "みぇ", ""},
	{"myo", "みょ", ""},
	{"rya", "りゃ", ""},
	{"ryi", "りぃ", ""},
	{"ryu", "りゅ", ""},
	{"rye", "りぇ", ""},
	{"ryo", "りょ", ""},
	{"n'", "ん", ""},
	{"nn", "ん", ""},
	{"n", "ん", ""},
	{"xn", "ん", ""},
	{"a", "あ", ""},
	{"i", "い", ""},
	{"u", "う", ""},
	{"wu", "う", ""},
	{"e", "え", ""},
	{"o", "お", ""},
	{"xa", "ぁ", ""},
	{"xi", "ぃ", ""},
	{"xu", "ぅ", ""},
	{"xe", "ぇ", ""},
	{"xo", "ぉ", ""},
	{"la", "ぁ", ""},
	{"li", "ぃ", ""},
	{"lu", "ぅ", ""},
	{"le", "ぇ", ""},
	{"lo", "ぉ", ""},
	{"lyi", "ぃ", ""},
	{"xyi", "ぃ", ""},
	{"lye", "ぇ", ""},
	{"xye", "ぇ", ""},
	{"ye", "いぇ", ""},
	{"ka", "か", ""},
	{"ki", "き", ""},
	{"ku", "く", ""},
	{"ke", "け", ""},
	{"ko", "こ", ""},
	{"xka", "ヵ", ""},
	{"xke", "ヶ", ""},
	{"lka", "ヵ", ""},
	{"lke", "ヶ", ""},
	{"ga", "が", ""},
	{"gi", "ぎ", ""},
	{"gu", "ぐ", ""},
	{"ge", "げ", ""},
	{"go", "ご", ""},
	{"sa", "さ", ""},
	{"si", "し", ""},
	{"su", "す", ""},
	{"se", "せ", ""},
	{"so", "そ", ""},
	{"ca", "か", ""},
	{"ci", "し", ""},
	{"cu", "く", ""},
	{"ce", "せ", ""},
	{"co", "こ", ""},
	{"qa", "くぁ", ""},
	{"qi", "くぃ", ""},
	{"qu", "く", ""},
	{"qe", "くぇ", ""},
	{"qo", "くぉ", ""},
	{"kwa", "くぁ", ""},
	{"kwi", "くぃ", ""},
	{"kwu", "くぅ", ""},
	{"kwe", "くぇ", ""},
	{"kwo", "くぉ", ""},
	{"gwa", "ぐぁ", ""},
	{"gwi", "ぐぃ", ""},
	{"gwu", "ぐぅ", ""},
	{"gwe", "ぐぇ", ""},
	{"gwo", "ぐぉ", ""},
	{"swa", "すぁ", ""},
	{"swi", "すぃ", ""},
	{"swu", "すぅ", ""},
	{"swe", "すぇ", ""},
	{"swo", "すぉ", ""},
	{"zwa", "ずぁ", ""},
	{"zwi", "ずぃ", ""},
	{"zwu", "ずぅ", ""},
	{"zwe", "ずぇ", ""},
	{"zwo", "ずぉ", ""},
	{"za", "ざ", ""},
	{"zi", "じ", ""},
	{"zu", "ず", ""},
	{"ze", "ぜ", ""},
	{"zo", "ぞ", ""},
	{"ja", "じゃ", ""},
	{"ji", "じ", ""},
	{"ju", "じゅ", ""},
	{"je", "じぇ", ""},
	{"jo", "じょ", ""},
	{"jya", "じゃ", ""},
	{"jyi", "じぃ", ""},
	{"jyu", "じゅ", ""},
	{"jye", "じぇ", ""},
	{"jyo", "じょ", ""},
	{"ta", "た", ""},
	{"ti", "ち", ""},
	{"tu", "つ", ""},
	{"tsu", "つ", ""},
	{"te", "て", ""},
	{"to", "と", ""},
	{"da", "だ", ""},
	{"di", "ぢ", ""},
	{"du", "づ", ""},
	{"de", "で", ""},
	{"do", "ど", ""},
	{"xtu", "っ", ""},
	{"xtsu", "っ", ""},
	{"ltu", "っ", ""},
	{"ltsu", "っ", ""},
	{"na", "な", ""},
	{"ni", "に", ""},
	{"nu", "ぬ", ""},
	{"ne", "ね", ""},
	{"no", "の", ""},
	{"ha", "は", ""},
	{"hi", "ひ", ""},
	{"hu", "ふ", ""},
	{"fu", "ふ", ""},
	{"he", "へ", ""},
	{"ho", "ほ", ""},
	{"ba", "ば", ""},
	{"bi", "び", ""},
	{"bu", "ぶ", ""},
	{"be", "べ", ""},
	{"bo", "ぼ", ""},
	{"pa", "ぱ", ""},
	{"pi", "ぴ", ""},
	{"pu", "ぷ", ""},
	{"pe", "ぺ", ""},
	{"po", "ぽ", ""},
	{"ma", "ま", ""},
	{"mi", "み", ""},
	{"mu", "む", ""},
	{"me", "め", ""},
	{"mo", "も", ""},
	{"xya", "ゃ", ""},
	{"lya", "ゃ", ""},
	{"ya", "や", ""},
	{"wyi", "ゐ", ""},
	{"xyu", "ゅ", ""},
	{"lyu", "ゅ", ""},
	{"yu", "ゆ", ""},
	{"wye", "ゑ", ""},
	{"xyo", "ょ", ""},
	{"lyo", "ょ", ""},
	{"yo", "よ", ""},
	{"ra", "ら", ""},
	{"ri", "り", ""},
	{"ru", "る", ""},
	{"re", "れ", ""},
	{"ro", "ろ", ""},
	{"xwa", "ゎ", ""},
	{"lwa", "ゎ", ""},
	{"wa", "わ", ""},
	{"wi", "うぃ", ""},
	{"we", "うぇ", ""},
	{"wo", "を", ""},
	{"wha", "うぁ", ""},
	{"whi", "うぃ", ""},
	{"whu", "う", ""},
	{"whe", "うぇ", ""},
	{"who", "うぉ", ""},
}

// Compile the built-in fallback romaji-to-hiragana table into `[]kana.Rule` + owned output byte pool,
// establishing `Kana.ValidRules` even when no konbu.dict is loaded (design 14).
compile_fallback_kana_rules :: proc(allocator := context.allocator) -> ([]kana.Rule, []u8, runtime.Allocator_Error) {
	specs := FALLBACK_ROMAJI_RULES
	total_pool := 0
	for sp in specs {
		total_pool += len(sp.out)
	}

	rules, rerr := make([]kana.Rule, len(specs), allocator)
	if rerr != .None {
		return nil, nil, rerr
	}
	pool, perr := make([]u8, total_pool, allocator)
	if perr != .None {
		delete(rules, allocator)
		return nil, nil, perr
	}

	pos := 0
	for sp, i in specs {
		copy(pool[pos:pos + len(sp.out)], transmute([]u8)sp.out)
		r := kana.Rule{
			in_len    = u8(len(sp.inp)),
			out_off   = u32(pos),
			out_len   = u8(len(sp.out)),
			carry_len = u8(len(sp.carry)),
		}
		for k in 0 ..< len(sp.inp) {
			r.input[k] = sp.inp[k]
		}
		for k in 0 ..< len(sp.carry) {
			r.carry[k] = sp.carry[k]
		}
		rules[i] = r
		pos += len(sp.out)
	}
	return rules, pool, .None
}

@(private = "file")
Romaji_Required_Kana :: struct {
	romaji:   string,
	expected: string,
}

// Required Japanese kana and marks that every shipped romaji rule table must be able to type:
// all 46 gojuon, all 21 voiced, all 5 half-voiced, all small kana (ぁぃぅぇぉゃゅょっゎヵヶ),
// all 33 standard contracted forms (youon), and essential punctuation/marks (ー、。「」・).
@(private = "file")
REQUIRED_ROMAJI_KANA :: [?]Romaji_Required_Kana{
	// 46 gojuon
	{"a", "あ"}, {"i", "い"}, {"u", "う"}, {"e", "え"}, {"o", "お"},
	{"ka", "か"}, {"ki", "き"}, {"ku", "く"}, {"ke", "け"}, {"ko", "こ"},
	{"sa", "さ"}, {"si", "し"}, {"su", "す"}, {"se", "せ"}, {"so", "そ"},
	{"ta", "た"}, {"ti", "ち"}, {"tu", "つ"}, {"te", "て"}, {"to", "と"},
	{"na", "な"}, {"ni", "に"}, {"nu", "ぬ"}, {"ne", "ね"}, {"no", "の"},
	{"ha", "は"}, {"hi", "ひ"}, {"hu", "ふ"}, {"he", "へ"}, {"ho", "ほ"},
	{"ma", "ま"}, {"mi", "み"}, {"mu", "む"}, {"me", "め"}, {"mo", "も"},
	{"ya", "や"}, {"yu", "ゆ"}, {"yo", "よ"},
	{"ra", "ら"}, {"ri", "り"}, {"ru", "る"}, {"re", "れ"}, {"ro", "ろ"},
	{"wa", "わ"}, {"wo", "を"}, {"nn", "ん"},
	// Hepburn aliases
	{"shi", "し"}, {"chi", "ち"}, {"tsu", "つ"}, {"fu", "ふ"}, {"ji", "じ"},
	// 21 voiced
	{"vu", "ゔ"},
	{"ga", "が"}, {"gi", "ぎ"}, {"gu", "ぐ"}, {"ge", "げ"}, {"go", "ご"},
	{"za", "ざ"}, {"zi", "じ"}, {"zu", "ず"}, {"ze", "ぜ"}, {"zo", "ぞ"},
	{"da", "だ"}, {"di", "ぢ"}, {"du", "づ"}, {"de", "で"}, {"do", "ど"},
	{"ba", "ば"}, {"bi", "び"}, {"bu", "ぶ"}, {"be", "べ"}, {"bo", "ぼ"},
	// 5 half-voiced
	{"pa", "ぱ"}, {"pi", "ぴ"}, {"pu", "ぷ"}, {"pe", "ぺ"}, {"po", "ぽ"},
	// Small kana
	{"la", "ぁ"}, {"li", "ぃ"}, {"lu", "ぅ"}, {"le", "ぇ"}, {"lo", "ぉ"},
	{"xa", "ぁ"}, {"xi", "ぃ"}, {"xu", "ぅ"}, {"xe", "ぇ"}, {"xo", "ぉ"},
	{"lya", "ゃ"}, {"lyu", "ゅ"}, {"lyo", "ょ"},
	{"xya", "ゃ"}, {"xyu", "ゅ"}, {"xyo", "ょ"},
	{"ltu", "っ"}, {"ltsu", "っ"}, {"xtu", "っ"}, {"xtsu", "っ"},
	{"lwa", "ゎ"}, {"xwa", "ゎ"}, {"lka", "ヵ"}, {"lke", "ヶ"},
	// 33 standard contracted forms (youon)
	{"kya", "きゃ"}, {"kyu", "きゅ"}, {"kyo", "きょ"},
	{"sha", "しゃ"}, {"shu", "しゅ"}, {"sho", "しょ"},
	{"sya", "しゃ"}, {"syu", "しゅ"}, {"syo", "しょ"},
	{"cha", "ちゃ"}, {"chu", "ちゅ"}, {"cho", "ちょ"},
	{"tya", "ちゃ"}, {"tyu", "ちゅ"}, {"tyo", "ちょ"},
	{"nya", "にゃ"}, {"nyu", "にゅ"}, {"nyo", "にょ"},
	{"hya", "ひゃ"}, {"hyu", "ひゅ"}, {"hyo", "ひょ"},
	{"mya", "みゃ"}, {"myu", "みゅ"}, {"myo", "みょ"},
	{"rya", "りゃ"}, {"ryu", "りゅ"}, {"ryo", "りょ"},
	{"gya", "ぎゃ"}, {"gyu", "ぎゅ"}, {"gyo", "ぎょ"},
	{"ja", "じゃ"}, {"ju", "じゅ"}, {"jo", "じょ"},
	{"zya", "じゃ"}, {"zyu", "じゅ"}, {"zyo", "じょ"},
	{"dya", "ぢゃ"}, {"dyu", "ぢゅ"}, {"dyo", "ぢょ"},
	{"bya", "びゃ"}, {"byu", "びゅ"}, {"byo", "びょ"},
	{"pya", "ぴゃ"}, {"pyu", "ぴゅ"}, {"pyo", "ぴょ"},
	// Essential punctuation and marks
	{"-", "ー"}, {",", "、"}, {".", "。"}, {"[", "「"}, {"]", "」"}, {"z/", "・"},
}

// Exhaustively verify the romaji rule table preconditions that `KanaProofs.lean` assumes:
// 1. Well-formedness: rule count in 1..=MAX_RULES, in_len in 1..=4, carry_len in 0..=4,
//    out_len in 1..=12, printable ASCII inputs/carries, zero-padded unused slots, valid UTF-8
//    outputs within `pool`, and no duplicate input keys.
// 2. Reachability: every rule `i` fires as `Emit_Kind.Rule` with `rule == i` when its input
//    bytes are fed through `core/kana.step` (plus `core/kana.flush` if extended by a longer rule).
// 3. Complete kana coverage: every kana of the gojuon, voiced, half-voiced, small, contracted
//    (youon), and essential mark forms can be typed through `kana_feed_byte` + `kana_flush_state`.
verify_romaji_table :: proc(rules: []kana.Rule, pool: []u8) -> (ok: bool, reason: string) {
	if len(rules) == 0 || len(rules) > int(kana.MAX_RULES) {
		return false, "rule count out of range"
	}

	// 1. Well-formedness and duplicate-key check.
	for r, i in rules {
		if r.in_len < 1 || r.in_len > kana.MAX_PENDING {
			return false, "invalid rule in_len"
		}
		if r.carry_len > kana.MAX_PENDING {
			return false, "invalid rule carry_len"
		}
		if r.out_len < 1 || r.out_len > 12 {
			return false, "invalid rule out_len"
		}
		if u64(r.out_off) + u64(r.out_len) > u64(len(pool)) {
			return false, "rule output out of pool bounds"
		}
		for k in 0 ..< int(kana.MAX_PENDING) {
			if k < int(r.in_len) {
				if r.input[k] < 0x21 || r.input[k] > 0x7E {
					return false, "non-printable rule input byte"
				}
			} else if r.input[k] != 0 {
				return false, "non-zero padding in rule input"
			}
			if k < int(r.carry_len) {
				if r.carry[k] < 0x21 || r.carry[k] > 0x7E {
					return false, "non-printable rule carry byte"
				}
			} else if r.carry[k] != 0 {
				return false, "non-zero padding in rule carry"
			}
		}
		out_str := string(pool[r.out_off:r.out_off + u32(r.out_len)])
		if !utf8.valid_string(out_str) {
			return false, "invalid UTF-8 rule output"
		}
		for c in out_str {
			if c < 0x20 || c == 0x7F {
				return false, "control character in rule output"
			}
		}
		for j in 0 ..< i {
			if rules[j].in_len == r.in_len && rules[j].input == r.input {
				prev_out := string(pool[rules[j].out_off:rules[j].out_off + u32(rules[j].out_len)])
				if prev_out != out_str || rules[j].carry_len != r.carry_len || rules[j].carry != r.carry {
					return false, "conflicting duplicate rule input"
				}
			}
		}
	}

	// 2. Reachability of every rule in the table.
	rule_matches_equiv := proc(rules: []kana.Rule, pool: []u8, fired: u32, want_idx: int) -> bool {
		if int(fired) == want_idx {
			return true
		}
		if int(fired) >= len(rules) || want_idx >= len(rules) {
			return false
		}
		a := rules[fired]
		b := rules[want_idx]
		if a.in_len != b.in_len || a.input != b.input || a.carry_len != b.carry_len || a.carry != b.carry {
			return false
		}
		ao := string(pool[a.out_off:a.out_off + u32(a.out_len)])
		bo := string(pool[b.out_off:b.out_off + u32(b.out_len)])
		return ao == bo
	}

	for r, i in rules {
		st: kana.State
		reached := false
		for k in 0 ..< int(r.in_len) {
			res := kana.step(st, r.input[k], rules)
			st = res.next
			if (res.first.kind == .Rule && rule_matches_equiv(rules, pool, res.first.rule, i)) ||
				(res.second.kind == .Rule && rule_matches_equiv(rules, pool, res.second.rule, i)) ||
				(res.third.kind == .Rule && rule_matches_equiv(rules, pool, res.third.rule, i)) {
				reached = true
			}
		}
		if !reached && st.pending_len > 0 {
			fres := kana.flush(st, rules)
			if (fres.first.kind == .Rule && rule_matches_equiv(rules, pool, fres.first.rule, i)) ||
				(fres.second.kind == .Rule && rule_matches_equiv(rules, pool, fres.second.rule, i)) ||
				(fres.third.kind == .Rule && rule_matches_equiv(rules, pool, fres.third.rule, i)) {
				reached = true
			}
		}
		if !reached {
			return false, "unreachable rule"
		}
	}

	// 3. Complete kana coverage through the real automaton.
	for tc in REQUIRED_ROMAJI_KANA {
		st: kana.State
		out: [64]u8
		pos := 0
		for k in 0 ..< len(tc.romaji) {
			step_buf: [MAX_KANA_EMIT_BYTES]u8
			n, _, feed_ok := kana_feed_byte(rules, pool, &st, tc.romaji[k], step_buf[:])
			if !feed_ok || pos + n > len(out) {
				return false, "romaji emit overflow"
			}
			copy(out[pos:pos + n], step_buf[:n])
			pos += n
		}
		if st.pending_len > 0 {
			fbuf: [MAX_KANA_EMIT_BYTES]u8
			fn, _, fok := kana_flush_state(rules, pool, &st, fbuf[:])
			if !fok || pos + fn > len(out) {
				return false, "romaji flush overflow"
			}
			copy(out[pos:pos + fn], fbuf[:fn])
			pos += fn
		}
		if st.pending_len != 0 || string(out[:pos]) != tc.expected {
			return false, "missing required kana"
		}
	}

	return true, ""
}

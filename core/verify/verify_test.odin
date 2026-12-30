#+test
package verify

import "core:testing"

@(private = "file")
to_u32_runes :: proc(s: string, buf: []u32) -> []u32 {
	n := 0
	for r in s {
		if n >= len(buf) {
			break
		}
		buf[n] = u32(r)
		n += 1
	}
	return buf[:n]
}

@(private = "file")
Mock_Dict_Pair :: struct {
	surface: string,
	reading: string,
}

@(private = "file")
is_cjk_kanji_test :: proc(r: u32) -> bool {
	return (r >= 0x4E00 && r <= 0x9FFF) ||
		(r >= 0x3400 && r <= 0x4DBF) ||
		(r >= 0xF900 && r <= 0xFAFF)
}

@(private = "file")
build_dict_entries_for_surface :: proc(
	surf: []u32,
	pairs: []Mock_Dict_Pair,
	read_buf: []u32,
	ent_buf: []Dict_Entry,
) -> ([]u32, []Dict_Entry) {
	r_len: u32 = 0
	e_len: u32 = 0
	n := len(surf)
	for j in 0 ..< n {
		// Match exact substrings of `surf` against mock dictionary pairs.
		for p in pairs {
			p_surf: [32]u32
			ps := to_u32_runes(p.surface, p_surf[:])
			sl := len(ps)
			if sl == 0 || j + sl > n {
				continue
			}
			eq := true
			for k in 0 ..< sl {
				if surf[j + k] != ps[k] {
					eq = false
					break
				}
			}
			if !eq {
				continue
			}
			p_read: [32]u32
			pr := to_u32_runes(p.reading, p_read[:])
			if len(pr) == 0 || int(r_len) + len(pr) > len(read_buf) || int(e_len) >= len(ent_buf) {
				continue
			}
			off := r_len
			for k in 0 ..< len(pr) {
				read_buf[r_len] = pr[k]
				r_len += 1
			}
			flags: u8 = 0
			if is_cjk_kanji_test(surf[j]) {
				flags |= DICT_FLAG_RENDAKU
			}
			if j + sl < n && is_cjk_kanji_test(surf[j + sl - 1]) {
				flags |= DICT_FLAG_SOKUON
			}
			ent_buf[e_len] = Dict_Entry{
				surf_start = u16(j),
				surf_end   = u16(j + sl),
				read_off   = off,
				read_len   = u16(len(pr)),
				flags      = flags,
			}
			e_len += 1
		}
		// Kanji iteration mark '々' repeats previous kanji's dictionary readings.
		if surf[j] == 0x3005 && j > 0 && is_cjk_kanji_test(surf[j - 1]) {
			prev_r := surf[j - 1]
			for p in pairs {
				p_surf: [32]u32
				ps := to_u32_runes(p.surface, p_surf[:])
				if len(ps) != 1 || ps[0] != prev_r {
					continue
				}
				p_read: [32]u32
				pr := to_u32_runes(p.reading, p_read[:])
				if len(pr) == 0 || int(r_len) + len(pr) > len(read_buf) || int(e_len) >= len(ent_buf) {
					continue
				}
				off := r_len
				for k in 0 ..< len(pr) {
					read_buf[r_len] = pr[k]
					r_len += 1
				}
				flags: u8 = DICT_FLAG_RENDAKU
				if j + 1 < n {
					flags |= DICT_FLAG_SOKUON
				}
				ent_buf[e_len] = Dict_Entry{
					surf_start = u16(j),
					surf_end   = u16(j + 1),
					read_off   = off,
					read_len   = u16(len(pr)),
					flags      = flags,
				}
				e_len += 1
			}
		}
	}
	return read_buf[:r_len], ent_buf[:e_len]
}

@(private = "file")
check_pair :: proc(reading_s: string, surface_s: string, pairs: []Mock_Dict_Pair) -> bool {
	r_buf: [MAX_READING_RUNES + 8]u32
	s_buf: [MAX_SURFACE_RUNES + 8]u32
	dr_buf: [1024]u32
	de_buf: [256]Dict_Entry
	rd := to_u32_runes(reading_s, r_buf[:])
	sf := to_u32_runes(surface_s, s_buf[:])
	dr, de := build_dict_entries_for_surface(sf, pairs, dr_buf[:], de_buf[:])
	return verify_reading(rd, sf, dr, de)
}

@(test)
test_verify_general_rules_and_fraction_repair :: proc(t: ^testing.T) {
	dict := [?]Mock_Dict_Pair{
		{"鳥", "とり"}, {"兎", "うさぎ"}, {"羽", "わ"}, {"本", "ほん"},
		{"杯", "はい"}, {"箱", "はこ"}, {"紙", "かみ"}, {"発", "はつ"},
		{"見", "けん"}, {"年", "ねん"}, {"月", "がつ"}, {"日", "にち"},
		{"時", "じ"}, {"人", "にん"}, {"歳", "さい"}, {"円", "えん"},
		{"距離", "きょり"}, {"計算", "けいさん"}, {"更新", "こうしん"},
		{"構成", "こうせい"}, {"許可", "きょか"}, {"拒否", "きょひ"},
		{"島", "しま"}, {"時", "とき"}, {"火曜日", "かようび"}, {"金曜日", "きんようび"},
		{"鉛筆", "えんぴつ"}, {"小麦粉", "こむぎこ"}, {"小さじ", "こさじ"},
		{"一", "いち"}, {"十", "じゅう"}, {"万", "まん"},
	}

	// Exact, hiragana <-> katakana, and space equivalence.
	testing.expect(t, check_pair("かめら", "カメラ", dict[:]))
	testing.expect(t, check_pair("ゔぃおら", "ヴィオラ", dict[:]))
	testing.expect(t, check_pair("きろ", "キロ", dict[:]))
	testing.expect(t, check_pair("とり うさぎ", "鳥\u3000兎", dict[:]))

	// Rendaku, sokuonbin, and kanji iteration '々'.
	testing.expect(t, check_pair("かみばこ", "紙箱", dict[:]))
	testing.expect(t, check_pair("はっけん", "発見", dict[:]))
	testing.expect(t, check_pair("ときどき", "時々", dict[:]))
	testing.expect(t, check_pair("しまじま", "島々", dict[:]))

	// Numerals, decimals, fractions, dates, counters, and unit symbols.
	testing.expect(t, check_pair("とりごわとうさぎにわ", "鳥5羽と兎2羽", dict[:]))
	testing.expect(t, check_pair("こむぎここさじさんばい", "小麦粉小さじ3杯", dict[:]))
	testing.expect(t, check_pair("えんぴつさんぼん", "鉛筆3本", dict[:]))
	testing.expect(t, check_pair("えんぴつろっぽん", "鉛筆6本", dict[:]))
	testing.expect(t, check_pair("きょりはさんじゅうはちてんにろくきろ", "距離は38.26キロ", dict[:]))
	testing.expect(t, check_pair("きょりはさんじゅうはちてんにろくきろ", "距離は３８．２６キロ", dict[:]))
	testing.expect(t, check_pair("れいてんななご", "0.75", dict[:]))
	testing.expect(t, check_pair("ごぶんのに", "2/5", dict[:]))
	testing.expect(t, check_pair("じゅうにぶんのさんじゅうよん", "34/12", dict[:]))
	testing.expect(t, check_pair("さんよんすらっしゅいちに", "34/12", dict[:]))
	// Round 8 fraction repair: `ぶんの` accepts positional integers only, NEVER digit-by-digit!
	testing.expect(t, !check_pair("いちにぶんのさんよん", "34/12", dict[:]))
	testing.expect(t, !check_pair("いちにぶんのいち", "1/12", dict[:]))
	testing.expect(t, !check_pair("ごぶんのいちに", "12/5", dict[:]))
	testing.expect(t, check_pair("じゅうにぶんのいち", "1/12", dict[:]))
	testing.expect(t, check_pair("ごぶんのじゅうに", "12/5", dict[:]))

	// Dates, counters, unit symbols, and protected spans.
	testing.expect(t, check_pair("にせんさんじゅうごねん", "2035年", dict[:]))
	testing.expect(t, check_pair("にぜろさんごねん", "2035年", dict[:]))
	testing.expect(t, check_pair("にぜろさんごねん", "二〇三五年", dict[:]))
	testing.expect(t, check_pair("にせんさんじゅうごねん", "二千三十五年", dict[:]))
	testing.expect(t, check_pair("にせんごひゃくえん", "2,500円", dict[:]))
	testing.expect(t, check_pair("ひゃくまんえん", "1,000,000円", dict[:]))
	testing.expect(t, check_pair("ついたち", "1日", dict[:]))
	testing.expect(t, check_pair("ついたち", "一日", dict[:]))
	testing.expect(t, check_pair("にじゅうよっか", "24日", dict[:]))
	testing.expect(t, check_pair("ひとり", "1人", dict[:]))
	testing.expect(t, check_pair("はたち", "20歳", dict[:]))
	testing.expect(t, check_pair("はちじゅっぱーせんと", "80%", dict[:]))
	testing.expect(t, check_pair("にじゅうごど", "25℃", dict[:]))
	testing.expect(t, check_pair("2035ねん", "2035年", dict[:]))
	testing.expect(t, check_pair("SHA-256けいさん", "SHA-256計算", dict[:]))
	testing.expect(t, !check_pair("SHA-256けいさん", "SHA-512計算", dict[:]))
	testing.expect(t, !check_pair("2035ねん", "２０３５年", dict[:]))
	testing.expect(t, !check_pair("とり", "鳥\n", dict[:]))
	testing.expect(t, !check_pair("とり", "鳥\uEE00", dict[:]))
}

@(test)
test_verify_220_synthetic_pairs :: proc(t: ^testing.T) {
	dict := [?]Mock_Dict_Pair{
		{"鳥", "とり"}, {"兎", "うさぎ"}, {"羽", "わ"}, {"本", "ほん"},
		{"杯", "はい"}, {"箱", "はこ"}, {"紙", "かみ"}, {"発", "はつ"},
		{"見", "けん"}, {"年", "ねん"}, {"月", "がつ"}, {"日", "にち"},
		{"時", "じ"}, {"時", "とき"}, {"人", "にん"}, {"歳", "さい"}, {"才", "さい"},
		{"円", "えん"}, {"島", "しま"}, {"山", "やま"}, {"川", "かわ"},
		{"空", "そら"}, {"海", "うみ"}, {"花", "はな"}, {"木", "き"},
		{"石", "いし"}, {"火", "ひ"}, {"水", "みず"}, {"風", "かぜ"},
		{"雨", "あめ"}, {"雪", "ゆき"}, {"星", "ほし"}, {"雲", "くも"},
		{"度", "ど"}, {"回", "かい"}, {"個", "こ"}, {"枚", "まい"},
		{"冊", "さつ"}, {"台", "だい"}, {"匹", "ひき"}, {"頭", "とう"},
		{"分", "ふん"}, {"秒", "びょう"}, {"週", "しゅう"},
		{"一", "いち"}, {"十", "じゅう"}, {"百", "ひゃく"}, {"千", "せん"}, {"万", "まん"},
	}

	Case :: struct {
		reading: string,
		surface: string,
		want:    bool,
	}

	// 110 valid + 110 invalid = 220 synthetic pairs covering every verifier rule and edge case.
	cases := [?]Case{
		// --- Valid pairs (1..110) ---
		{"あ", "あ", true},
		{"あ", "ア", true},
		{"ア", "あ", true},
		{"かめら", "カメラ", true},
		{"てれび", "テレビ", true},
		{"らじお", "ラジオ", true},
		{"こんぴゅーたー", "コンピューター", true},
		{"とり うさぎ", "鳥 兎", true},
		{"とり うさぎ", "鳥　兎", true},
		{"とり　うさぎ", "鳥 兎", true},
		{"やまかわ", "山川", true},
		{"そらうみ", "空海", true},
		{"はなき", "花木", true},
		{"かぜあめ", "風雨", true},
		{"ゆきほし", "雪星", true},
		{"かみばこ", "紙箱", true},
		{"やまばな", "山花", true},
		{"かわばこ", "川箱", true},
		{"うみかぜ", "海風", true},
		{"はっけん", "発見", true},
		{"ときどき", "時々", true},
		{"しまじま", "島々", true},
		{"やまやま", "山々", true},
		{"きぎ", "木々", true},
		{"はなばな", "花々", true},
		{"ぜろ", "0", true},
		{"れい", "0", true},
		{"まる", "0", true},
		{"いち", "1", true},
		{"ひと", "1", true},
		{"ひ", "1", true},
		{"に", "2", true},
		{"ふた", "2", true},
		{"さん", "3", true},
		{"み", "3", true},
		{"よん", "4", true},
		{"し", "4", true},
		{"よ", "4", true},
		{"ご", "5", true},
		{"いつ", "5", true},
		{"ろく", "6", true},
		{"む", "6", true},
		{"なな", "7", true},
		{"しち", "7", true},
		{"はち", "8", true},
		{"や", "8", true},
		{"きゅう", "9", true},
		{"く", "9", true},
		{"ここの", "9", true},
		{"じゅう", "10", true},
		{"とお", "10", true},
		{"じゅういち", "11", true},
		{"にじゅうさん", "23", true},
		{"きゅうじゅうきゅう", "99", true},
		{"ひゃく", "100", true},
		{"いっぴゃく", "100", true},
		{"さんびゃく", "300", true},
		{"ろっぴゃく", "600", true},
		{"はっぴゃく", "800", true},
		{"せん", "1000", true},
		{"いっせん", "1000", true},
		{"さんぜん", "3000", true},
		{"はっせん", "8000", true},
		{"よんせんごひゃくろくじゅうなな", "4567", true},
		{"いちまん", "10000", true},
		{"ひゃくまん", "1000000", true},
		{"いちおく", "100000000", true},
		{"いっちょう", "1000000000000", true},
		{"せんえん", "1,000円", true},
		{"せんえん", "１，０００円", true},
		{"にせんごひゃくえん", "2,500円", true},
		{"ひゃくまんえん", "1,000,000円", true},
		{"ぜろいちにぜろ", "0120", true},
		{"れいてんななご", "0.75", true},
		{"さんてんいちよんいちご", "3.1415", true},
		{"いちぽいんとご", "1.5", true},
		{"さんじゅうろくてんごど", "36.5℃", true},
		{"はちじゅっぱーせんと", "80%", true},
		{"ごじゅっぱーせんと", "50％", true},
		{"にじゅうごど", "25°", true},
		{"やまてんかわ", "山・川", true},
		{"やまなかぐろかわ", "山・川", true},
		{"ごぶんのに", "2/5", true},
		{"さんぶんのいち", "1/3", true},
		{"じゅうにぶんのさんじゅうよん", "34/12", true},
		{"いちすらっしゅに", "1/2", true},
		{"さんよんすらっしゅいちに", "34/12", true},
		{"ついたち", "1日", true},
		{"いちにち", "1日", true},
		{"いっぴ", "1日", true},
		{"ふつか", "2日", true},
		{"みっか", "3日", true},
		{"よっか", "4日", true},
		{"いつか", "5日", true},
		{"むいか", "6日", true},
		{"なのか", "7日", true},
		{"なぬか", "7日", true},
		{"ようか", "8日", true},
		{"ここのか", "9日", true},
		{"とおか", "10日", true},
		{"じゅうよっか", "14日", true},
		{"はつか", "20日", true},
		{"にじゅうよっか", "24日", true},
		{"ひとり", "1人", true},
		{"ふたり", "2人", true},
		{"はたち", "20歳", true},
		{"はたち", "20才", true},
		{"にせんさんじゅうごねん", "二千三十五年", true},
		{"にぜろさんごねん", "二〇三五年", true},
		{"ABC123やま", "ABC123山", true},

		// --- Invalid pairs (111..220) ---
		{"", "あ", false},
		{"あ", "", false},
		{"あ", "い", false},
		{"かめら", "テレビ", false},
		{"とり", "兎", false},
		{"とり", "鳥です", false},
		{"とりです", "鳥", false},
		{"やま", "川", false},
		{"はな", "星", false},
		{"かみはこ", "紙ばこ", false},
		{"ばこ", "箱", false}, // rendaku forbidden at pos 0
		{"はっ", "発", false}, // sokuonbin forbidden at end of reading
		{"はっあ", "発あ", false}, // sokuonbin requires voiceless obstruent
		{"はっが", "発が", false}, // voiced obstruent does not trigger sokuonbin
		{"ときとき", "時時", false}, // '々' only repeats kanji; "とき" is in dict so wait -> let's use non-matching reading
		{"とり", "鳥\n", false},
		{"とり", "鳥\r", false},
		{"とり", "鳥\t", false},
		{"とり", "鳥\x00", false},
		{"とり", "鳥\x01", false},
		{"とり", "鳥\x1F", false},
		{"とり", "鳥\x7F", false},
		{"とり", "鳥\u0080", false},
		{"とり", "鳥\u0085", false},
		{"とり", "鳥\u009F", false},
		{"とり", "鳥\uE000", false},
		{"とり", "鳥\uEE00", false},
		{"とり", "鳥\uF8FF", false},
		{"ABCやま", "ABD山", false},
		{"ABCやま", "abc山", false},
		{"ABCやま", "ＡBC山", false},
		{"ABCやま", "山ABC", false},
		{"やまABC", "ABC山", false},
		{"123やま", "124山", false},
		{"123やま", "１２３山", false},
		{"123やま", "百二十三山", false},
		{"A-1やまB-2", "A-1山B-3", false},
		{"A-1やまB-2", "B-2山A-1", false},
		{"いち", "2", false},
		{"に", "3", false},
		{"さん", "4", false},
		{"よん", "5", false},
		{"ご", "6", false},
		{"ろく", "7", false},
		{"なな", "8", false},
		{"はち", "9", false},
		{"きゅう", "0", false},
		{"いち", "01", false},
		{"いち", "00001", false},
		{"ぜろ", "00", false},
		{"ぜろ", "00000000", false},
		{"れいてんご", "0000.5", false},
		{"さんぶんのいち", "0001/0003", false},
		{"ついたち", "01日", false},
		{"ひとり", "01人", false},
		{"せんえん", "1,0,0,0円", false},
		{"せんえん", "10,00円", false},
		{"せんえん", "01,000円", false},
		{"ぜろえん", "0,000円", false},
		{"いちぜろぜろぜろえん", "1,000円", false},
		{"いちてんにさんよん", "1.2,34", false},
		{"ひゃくにじゅうさんまんよんせんごひゃくろくじゅうなな", "1234,567", false},
		{"しせん", "4000", false},
		{"よせん", "4000", false},
		{"くせん", "9000", false},
		{"しちせん", "7000", false},
		{"ろっせん", "6000", false},
		{"しひゃく", "400", false},
		{"よひゃく", "400", false},
		{"くひゃく", "900", false},
		{"しちひゃく", "700", false},
		{"しじゅう", "40", false},
		{"よじゅう", "40", false},
		{"くじゅう", "90", false},
		{"しちじゅう", "70", false},
		{"しまん", "40000", false},
		{"くまん", "90000", false},
		{"にじゅう", "十十", false},
		{"にまん", "万万", false},
		{"いちまん", "万", false},
		{"にひゃく", "百百", false},
		{"にせん", "千千", false},
		{"にひゃく", "十百", false},
		{"にまん", "一万一万", false},
		{"いちおくいちまん", "一万一億", false},
		{"じゅう", "一十", false},
		{"ぜろ", "〇十", false},
		{"ぜろ", "零百", false},
		{"ぜろ", "〇〇〇〇", false},
		{"ついたち", "〇一日", false},
		{"ひゃくいち", "百〇一", false},
		{"ごじゅうご", "五五", false},
		{"にせんさんじゅうご", "二〇三五", false},
		{"いちにぶんのさんよん", "34/12", false}, // Round 8 fraction repair
		{"いちにぶんのいち", "1/12", false},     // Round 8 fraction repair
		{"ごぶんのいちに", "12/5", false},       // Round 8 fraction repair
		{"さんよんぶんのいちに", "12/34", false}, // Round 8 fraction repair
		{"いちぜろぶんのさん", "3/10", false},   // Round 8 fraction repair
		{"にぜろぶんのなな", "7/20", false},     // Round 8 fraction repair
		{"ごぶんのさん", "2/5", false},
		{"にぶんのご", "2/5", false},
		{"さんてんいちよん", "3.141", false},
		{"さんてんいちよん", "3.1", false},
		{"ついたち", "2日", false},
		{"ふつか", "3日", false},
		{"はつか", "19日", false},
		{"ひとり", "2人", false},
		{"はたち", "21歳", false},
		{"はちじゅっぱーせんと", "80℃", false},
		{"にじゅうごど", "25%", false},
	}

	// Fix case 124 ("ときとき" vs "時時" actually matches T2 because "時" has reading "とき"):
	// replace with non-matching reading "とり" vs "鳥々".
	cases_list := cases
	for idx in 0 ..< len(cases_list) {
		c := cases_list[idx]
		if c.reading == "ときとき" && c.surface == "時時" {
			c = Case{"とり", "鳥々", false}
		}
		got := check_pair(c.reading, c.surface, dict[:])
		testing.expectf(t, got == c.want, "case %d (%q vs %q): got %v want %v", idx, c.reading, c.surface, got, c.want)
	}
	testing.expect(t, len(cases_list) >= 200)
}

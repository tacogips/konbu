#+test
package engine

import "core:testing"
import "konbu:dictfile"

@(test)
test_g2_verify_reading_dict_extras_numerals_and_fraction_repair :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{key = "きょうと", value = "京都", lid = 3, rid = 3, cost = 1000},
		{key = "いく", value = "行く", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1200},
		{key = "ひと", value = "人", lid = 3, rid = 3, cost = 1000},
		{key = "がく", value = "学", lid = 3, rid = 3, cost = 1000},
		{key = "こう", value = "校", lid = 3, rid = 3, cost = 1000},
		{key = "たい", value = "体", lid = 3, rid = 3, cost = 1000},
		{key = "おん", value = "温", lid = 3, rid = 3, cost = 1000},
		{key = "てん", value = "点", lid = 3, rid = 3, cost = 1000},
		{key = "ほん", value = "本", lid = 3, rid = 3, cost = 1000},
		{key = "だい", value = "台", lid = 3, rid = 3, cost = 1000},
		{key = "ねん", value = "年", lid = 3, rid = 3, cost = 1000},
		{key = "がつ", value = "月", lid = 3, rid = 3, cost = 1000},
		{key = "にち", value = "日", lid = 3, rid = 3, cost = 1000},
		{key = "はた", value = "旗", lid = 3, rid = 3, cost = 1000},
	}
	syms := []Mock_Extra{
		{key = "ほし", items = []string{"★"}},
	}
	single_kanji := []Mock_Extra{
		{key = "かわ", items = []string{"川"}},
		{key = "た", items = []string{"田"}},
	}
	md := build_mock_dict(8, entries, syms, single_kanji)
	defer mock_dict_destroy(&md)

	// 1. Dictionary words + kana equivalence.
	testing.expect(t, verify_reading(md.view, "きょうとへいく", "京都へ行く"))
	testing.expect(t, verify_reading(md.view, "きょうとへいく", "キョウトヘイク"))
	testing.expect(t, !verify_reading(md.view, "きょうとへいく", "東京へ行く"))

	// 2. Rendaku & sokuonbin through core/verify.
	testing.expect(t, verify_reading(md.view, "がっこう", "学校")) // がく + こう -> がっこう
	testing.expect(t, verify_reading(md.view, "ひとびと", "人々")) // 々 repetition + rendaku
	testing.expect(t, verify_reading(md.view, "かわだ", "川田"))   // single_kanji + rendaku

	// 3. Symbol extras and built-in unit symbols.
	testing.expect(t, verify_reading(md.view, "ほし", "★"))
	testing.expect(t, verify_reading(md.view, "ごじゅうぱーせんと", "50%"))
	testing.expect(t, verify_reading(md.view, "さんじゅうろくてんごど", "36.5℃"))

	// 4. Numbers, dates, counters, kanji numerals, decimals.
	testing.expect(t, verify_reading(md.view, "にせんにじゅうろくねんさんがつじゅうごにち", "2026年3月15日"))
	testing.expect(t, verify_reading(md.view, "ついたち", "1日"))
	testing.expect(t, verify_reading(md.view, "ふたり", "2人"))
	testing.expect(t, verify_reading(md.view, "よんじゅうに", "四十二"))
	testing.expect(t, verify_reading(md.view, "さんてんいちよん", "3.14"))

	// 5. Repaired Round 8 `ぶんの` fraction rule: positional integers only!
	testing.expect(t, verify_reading(md.view, "さんぶんのいち", "1/3"))
	testing.expect(t, verify_reading(md.view, "じゅうにぶんのさんじゅうよん", "34/12"))
	testing.expect(t, !verify_reading(md.view, "いちにぶんのさんよん", "34/12"))
	testing.expect(t, !verify_reading(md.view, "いちぜろぶんのさん", "3/10"))

	// 6. Protected ASCII spans and invalid codepoints (PUA / control).
	testing.expect(t, verify_reading(md.view, "UTF-8へいく", "UTF-8へ行く"))
	testing.expect(t, !verify_reading(md.view, "UTF-8へいく", "UTF8へ行く"))
	testing.expect(t, !verify_reading(md.view, "はし", "橋\uE000"))
	testing.expect(t, !verify_reading(md.view, "はし", "橋\x07"))
	testing.expect(t, !verify_reading(dictfile.View{}, "", "橋"))
}

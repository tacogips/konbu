#+test
package kana

import "core:strings"
import "core:testing"

@(private = "file")
Test_Table :: struct {
	rules: [dynamic]Rule,
	pool:  [dynamic]u8,
}

@(private = "file")
table_destroy :: proc(tb: ^Test_Table) {
	delete(tb.rules)
	delete(tb.pool)
}

@(private = "file")
add_rule :: proc(tb: ^Test_Table, inp: string, out: string, carry := "") {
	r := Rule{
		in_len    = u8(len(inp)),
		out_off   = u32(len(tb.pool)),
		out_len   = u8(len(out)),
		carry_len = u8(len(carry)),
	}
	for i := 0; i < len(inp) && i < 4; i += 1 {
		r.input[i] = inp[i]
	}
	for i := 0; i < len(carry) && i < 4; i += 1 {
		r.carry[i] = carry[i]
	}
	for i := 0; i < len(out); i += 1 {
		append(&tb.pool, out[i])
	}
	append(&tb.rules, r)
}

@(private = "file")
build_small_table :: proc() -> Test_Table {
	tb: Test_Table
	add_rule(&tb, "a", "あ")
	add_rule(&tb, "i", "い")
	add_rule(&tb, "u", "う")
	add_rule(&tb, "e", "え")
	add_rule(&tb, "o", "お")
	add_rule(&tb, "ka", "か")
	add_rule(&tb, "ki", "き")
	add_rule(&tb, "ku", "く")
	add_rule(&tb, "ke", "け")
	add_rule(&tb, "ko", "こ")
	add_rule(&tb, "kya", "きゃ")
	add_rule(&tb, "sa", "さ")
	add_rule(&tb, "shi", "し")
	add_rule(&tb, "si", "し")
	add_rule(&tb, "ta", "た")
	add_rule(&tb, "te", "て")
	add_rule(&tb, "to", "と")
	add_rule(&tb, "tsu", "つ")
	add_rule(&tb, "na", "な")
	add_rule(&tb, "ni", "に")
	add_rule(&tb, "nu", "ぬ")
	add_rule(&tb, "ne", "ね")
	add_rule(&tb, "no", "の")
	add_rule(&tb, "nya", "にゃ")
	add_rule(&tb, "nn", "ん")
	add_rule(&tb, "n'", "ん")
	add_rule(&tb, "ha", "は")
	add_rule(&tb, "ho", "ほ")
	add_rule(&tb, "ya", "や")
	add_rule(&tb, "ltu", "っ")
	add_rule(&tb, "ltsu", "っ")
	add_rule(&tb, "tt", "っ", "t") // explicit carry rule (Mozc style)
	add_rule(&tb, ".", "。")
	return tb
}

@(private = "file")
append_emit :: proc(b: ^strings.Builder, em: Emit, tb: ^Test_Table) {
	switch em.kind {
	case .None:
	case .Rule:
		r := tb.rules[em.rule]
		strings.write_bytes(b, tb.pool[r.out_off:r.out_off + u32(r.out_len)])
	case .Small_Tsu:
		strings.write_string(b, "っ")
	case .Syllabic_N:
		strings.write_string(b, "ん")
	case .Raw:
		raw := em.raw
		strings.write_bytes(b, raw[:em.raw_len])
	}
}

@(private = "file")
feed_all :: proc(tb: ^Test_Table, ascii: string, do_flush: bool) -> (string, State) {
	st: State
	b := strings.builder_make()
	for i := 0; i < len(ascii); i += 1 {
		res := step(st, ascii[i], tb.rules[:])
		append_emit(&b, res.first, tb)
		append_emit(&b, res.second, tb)
		append_emit(&b, res.third, tb)
		st = res.next
	}
	if do_flush {
		fres := flush(st, tb.rules[:])
		append_emit(&b, fres.first, tb)
		append_emit(&b, fres.second, tb)
		append_emit(&b, fres.third, tb)
		st = fres.next
	}
	return strings.to_string(b), st
}

@(test)
test_pending_and_basic_rules :: proc(t: ^testing.T) {
	tb := build_small_table()
	defer table_destroy(&tb)

	// 4-byte rule ltsu
	s, st := feed_all(&tb, "lts", false)
	defer delete(s)
	testing.expect_value(t, s, "")
	testing.expect_value(t, st.pending_len, u8(3))
	testing.expect_value(t, st.pending[0], u8('l'))
	testing.expect_value(t, st.pending[1], u8('t'))
	testing.expect_value(t, st.pending[2], u8('s'))

	res := step(st, 'u', tb.rules[:])
	testing.expect_value(t, res.first.kind, Emit_Kind.Rule)
	testing.expect_value(t, res.next.pending_len, u8(0))
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	append_emit(&b, res.first, &tb)
	testing.expect_value(t, strings.to_string(b), "っ")

	// Multi-syllable with 3-byte rules (kya, shi, tsu)
	out, st2 := feed_all(&tb, "kyashitsu", true)
	defer delete(out)
	testing.expect_value(t, out, "きゃしつ")
	testing.expect_value(t, st2.pending_len, u8(0))
}

@(test)
test_syllabic_n_rules :: proc(t: ^testing.T) {
	tb := build_small_table()
	defer table_destroy(&tb)

	// n before consonant other than y -> ん + consonant carried
	out1, st1 := feed_all(&tb, "kantann", false)
	defer delete(out1)
	testing.expect_value(t, out1, "かんたん")
	testing.expect_value(t, st1.pending_len, u8(0))

	// n before y stays pending for nya
	out2, st2 := feed_all(&tb, "konya", true)
	defer delete(out2)
	testing.expect_value(t, out2, "こにゃ")
	testing.expect_value(t, st2.pending_len, u8(0))

	// n' explicit syllabic n before vowel/y
	out3, st3 := feed_all(&tb, "kon'ya", true)
	defer delete(out3)
	testing.expect_value(t, out3, "こんや")
	testing.expect_value(t, st3.pending_len, u8(0))

	// Final n on flush turns into ん; other pending bytes stay as typed
	out4, st4 := feed_all(&tb, "hon", true)
	defer delete(out4)
	testing.expect_value(t, out4, "ほん")
	testing.expect_value(t, st4.pending_len, u8(0))

	out5, st5 := feed_all(&tb, "kaky", true)
	defer delete(out5)
	testing.expect_value(t, out5, "かky")
	testing.expect_value(t, st5.pending_len, u8(0))

	// n before rule punctuation '.' emits ん and 。
	out6, st6 := feed_all(&tb, "hon.", true)
	defer delete(out6)
	testing.expect_value(t, out6, "ほん。")
	testing.expect_value(t, st6.pending_len, u8(0))

	// n before digit '1' emits ん and raw '1'
	out7, st7 := feed_all(&tb, "hon1", true)
	defer delete(out7)
	testing.expect_value(t, out7, "ほん1")
	testing.expect_value(t, st7.pending_len, u8(0))
}

@(test)
test_doubled_consonants :: proc(t: ^testing.T) {
	tb := build_small_table()
	defer table_destroy(&tb)

	// Built-in doubled consonant (kk not in table)
	out1, st1 := feed_all(&tb, "kittekka", true)
	defer delete(out1)
	// tt uses table carry rule; kk uses built-in doubled consonant
	testing.expect_value(t, out1, "きってっか")
	testing.expect_value(t, st1.pending_len, u8(0))

	// Triple consonant kkk -> っっ + pending k
	out2, st2 := feed_all(&tb, "kkka", false)
	defer delete(out2)
	testing.expect_value(t, out2, "っっか")
	testing.expect_value(t, st2.pending_len, u8(0))
}

@(test)
test_erase_within_syllable :: proc(t: ^testing.T) {
	tb := build_small_table()
	defer table_destroy(&tb)

	// Empty erase returns erased = false
	empty_res := erase(State{})
	testing.expect_value(t, empty_res.erased, false)
	testing.expect_value(t, empty_res.next.pending_len, u8(0))

	// Type 'k', 'y', erase 'y', type 'a' -> か
	st: State
	r1 := step(st, 'k', tb.rules[:])
	st = r1.next
	r2 := step(st, 'y', tb.rules[:])
	st = r2.next
	testing.expect_value(t, st.pending_len, u8(2))

	er := erase(st)
	testing.expect_value(t, er.erased, true)
	testing.expect_value(t, er.next.pending_len, u8(1))
	testing.expect_value(t, er.next.pending[0], u8('k'))
	testing.expect_value(t, er.next.pending[1], u8(0))

	r3 := step(er.next, 'a', tb.rules[:])
	testing.expect_value(t, r3.first.kind, Emit_Kind.Rule)
	testing.expect_value(t, r3.next.pending_len, u8(0))
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	append_emit(&b, r3.first, &tb)
	testing.expect_value(t, strings.to_string(b), "か")

	// Type 'l', 't', 's', erase 's', type 'u' -> ltu -> っ
	st2: State
	st2 = step(st2, 'l', tb.rules[:]).next
	st2 = step(st2, 't', tb.rules[:]).next
	st2 = step(st2, 's', tb.rules[:]).next
	er2 := erase(st2)
	testing.expect_value(t, er2.erased, true)
	testing.expect_value(t, er2.next.pending_len, u8(2))
	r4 := step(er2.next, 'u', tb.rules[:])
	testing.expect_value(t, r4.first.kind, Emit_Kind.Rule)
	b2 := strings.builder_make()
	defer strings.builder_destroy(&b2)
	append_emit(&b2, r4.first, &tb)
	testing.expect_value(t, strings.to_string(b2), "っ")
}

@(test)
test_longest_match_and_raw_passthrough :: proc(t: ^testing.T) {
	tb: Test_Table
	defer table_destroy(&tb)
	add_rule(&tb, "ab", "AB")
	add_rule(&tb, "abc", "ABC")
	add_rule(&tb, "a", "あ")

	// Longest rule abc wins over ab
	out1, st1 := feed_all(&tb, "abc", true)
	defer delete(out1)
	testing.expect_value(t, out1, "ABC")
	testing.expect_value(t, st1.pending_len, u8(0))

	// When next byte does not extend to abc, ab fires and leftover 'd' is emitted raw
	out2, st2 := feed_all(&tb, "abd", true)
	defer delete(out2)
	testing.expect_value(t, out2, "ABd")
	testing.expect_value(t, st2.pending_len, u8(0))

	// Flush on exact pending rule "ab" fires rule ab
	out3, st3 := feed_all(&tb, "ab", true)
	defer delete(out3)
	testing.expect_value(t, out3, "AB")
	testing.expect_value(t, st3.pending_len, u8(0))

	// Digits, capitals, symbols pass through raw
	out4, st4 := feed_all(&tb, "123A!", true)
	defer delete(out4)
	testing.expect_value(t, out4, "123A!")
	testing.expect_value(t, st4.pending_len, u8(0))
}

@(test)
test_prefix_carry_and_multibyte_backtrack :: proc(t: ^testing.T) {
	tb: Test_Table
	defer table_destroy(&tb)
	// Mozc-style prefix rules with carry and multi-byte backtrack
	add_rule(&tb, "a", "あ")
	add_rule(&tb, "ka", "か")
	add_rule(&tb, "na", "な")
	add_rule(&tb, "ya", "や")
	add_rule(&tb, "wa", "わ")
	add_rule(&tb, "wha", "うぁ")
	add_rule(&tb, "ww", "っ", "w")
	add_rule(&tb, "www", "w", "ww")
	add_rule(&tb, "n", "ん")
	add_rule(&tb, "nn", "ん")
	add_rule(&tb, "nya", "にゃ")
	add_rule(&tb, "yy", "っ", "y")
	add_rule(&tb, ".", "。")

	// Prefix rule with carry continuing into a full match: ww -> っ (carry "w") + a -> わ
	out1, st1 := feed_all(&tb, "wwa", true)
	defer delete(out1)
	testing.expect_value(t, out1, "っわ")
	testing.expect_value(t, st1.pending_len, u8(0))

	// Chained carry rule: www -> w (carry "ww"), then a -> っわ
	out2, st2 := feed_all(&tb, "wwwa", true)
	defer delete(out2)
	testing.expect_value(t, out2, "wっわ")
	testing.expect_value(t, st2.pending_len, u8(0))

	// Prefix rule with carry continuing into a longer pending sequence: ww + h -> っ + pending "wh", then a -> うぁ
	out3, st3 := feed_all(&tb, "wwha", true)
	defer delete(out3)
	testing.expect_value(t, out3, "っうぁ")
	testing.expect_value(t, st3.pending_len, u8(0))

	// Prefix rule with carry falling back to raw carry + step_single('k'): wwka -> っwか
	out4, st4 := feed_all(&tb, "wwka", true)
	defer delete(out4)
	testing.expect_value(t, out4, "っwか")
	testing.expect_value(t, st4.pending_len, u8(0))

	// Prefix rule with carry falling back to raw carry + 1-byte rule emission (3 emits): ww. -> っw。
	out5, st5 := feed_all(&tb, "ww.", true)
	defer delete(out5)
	testing.expect_value(t, out5, "っw。")
	testing.expect_value(t, st5.pending_len, u8(0))

	// Multi-byte backtrack on prefix rule without carry: nyka -> んyか
	out6, st6 := feed_all(&tb, "nyka", true)
	defer delete(out6)
	testing.expect_value(t, out6, "んyか")
	testing.expect_value(t, st6.pending_len, u8(0))

	// Multi-byte backtrack with 3 emissions (rule + raw + rule): ny. -> んy。
	out7, st7 := feed_all(&tb, "ny.", true)
	defer delete(out7)
	testing.expect_value(t, out7, "んy。")
	testing.expect_value(t, st7.pending_len, u8(0))

	// Multi-byte backtrack where remainder matches a carry rule: nyya -> んっや
	out8, st8 := feed_all(&tb, "nyya", true)
	defer delete(out8)
	testing.expect_value(t, out8, "んっや")
	testing.expect_value(t, st8.pending_len, u8(0))
}

// Reference JIS X 6002:1980 + macOS ANSI fallback table cited from Google Mozc
// `src/data/preedit/mac-kana.tsv` (revision 83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb, BSD-3-Clause).
@(test)
test_jis_kana_table_against_mozc_mac_kana :: proc(t: ^testing.T) {
	Ref_Entry :: struct {
		kc:      u16,
		shifted: bool,
		want:    rune,
	}

	unshifted_ref := [?]Ref_Entry{
		// Number row + ANSI Grave + JIS Yen
		{0x32, false, 'ろ'}, {0x12, false, 'ぬ'}, {0x13, false, 'ふ'}, {0x14, false, 'あ'},
		{0x15, false, 'う'}, {0x17, false, 'え'}, {0x16, false, 'お'}, {0x1A, false, 'や'},
		{0x1C, false, 'ゆ'}, {0x19, false, 'よ'}, {0x1D, false, 'わ'}, {0x1B, false, 'ほ'},
		{0x18, false, 'へ'}, {0x5D, false, 'ー'},
		// Q row
		{0x0C, false, 'た'}, {0x0D, false, 'て'}, {0x0E, false, 'い'}, {0x0F, false, 'す'},
		{0x11, false, 'か'}, {0x10, false, 'ん'}, {0x20, false, 'な'}, {0x22, false, 'に'},
		{0x1F, false, 'ら'}, {0x23, false, 'せ'}, {0x21, false, '゛'}, {0x1E, false, '゜'},
		// A row
		{0x00, false, 'ち'}, {0x01, false, 'と'}, {0x02, false, 'し'}, {0x03, false, 'は'},
		{0x05, false, 'き'}, {0x04, false, 'く'}, {0x26, false, 'ま'}, {0x28, false, 'の'},
		{0x25, false, 'り'}, {0x29, false, 'れ'}, {0x27, false, 'け'}, {0x2A, false, 'む'},
		// Z row + JIS Underscore + JIS Keypad Comma
		{0x06, false, 'つ'}, {0x07, false, 'さ'}, {0x08, false, 'そ'}, {0x09, false, 'ひ'},
		{0x0B, false, 'こ'}, {0x2D, false, 'み'}, {0x2E, false, 'も'}, {0x2B, false, 'ね'},
		{0x2F, false, 'る'}, {0x2C, false, 'め'}, {0x5E, false, 'ろ'}, {0x5F, false, '、'},
	}

	shifted_ref := [?]Ref_Entry{
		{0x14, true, 'ぁ'}, {0x15, true, 'ぅ'}, {0x17, true, 'ぇ'}, {0x16, true, 'ぉ'},
		{0x1A, true, 'ゃ'}, {0x1C, true, 'ゅ'}, {0x19, true, 'ょ'}, {0x1D, true, 'を'},
		{0x1B, true, 'ー'}, {0x18, true, 'ゑ'}, {0x0E, true, 'ぃ'}, {0x1E, true, '「'},
		{0x27, true, 'ヶ'}, {0x2A, true, '」'}, {0x06, true, 'っ'}, {0x09, true, 'ゐ'},
		{0x2B, true, '、'}, {0x2F, true, '。'}, {0x2C, true, '・'},
	}

	expected_unsh: [128]u32
	expected_sh: [128]u32
	for e in unshifted_ref {
		expected_unsh[e.kc] = u32(e.want)
		expected_sh[e.kc] = u32(e.want)
	}
	for e in shifted_ref {
		expected_sh[e.kc] = u32(e.want)
	}

	for kc := u16(0); kc < 128; kc += 1 {
		testing.expect_value(t, jis_kana_lookup(kc, false), expected_unsh[kc])
		testing.expect_value(t, jis_kana_lookup(kc, true), expected_sh[kc])
	}

	// Out-of-table key codes must safely return 0.
	testing.expect_value(t, jis_kana_lookup(JIS_KEY_TABLE_LEN, false), u32(0))
	testing.expect_value(t, jis_kana_lookup(JIS_KEY_TABLE_LEN, true), u32(0))
	testing.expect_value(t, jis_kana_lookup(0x00FF, false), u32(0))
	testing.expect_value(t, jis_kana_lookup(0xFFFF, true), u32(0))

	// Number-row helper for candidate selection in Kana mode.
	want_digits := [?]struct { kc: u16, d: u8 }{
		{0x12, 1}, {0x13, 2}, {0x14, 3}, {0x15, 4}, {0x17, 5},
		{0x16, 6}, {0x1A, 7}, {0x1C, 8}, {0x19, 9},
	}
	digit_map: [128]u8
	for w in want_digits {
		digit_map[w.kc] = w.d
	}
	for kc := u16(0); kc < 128; kc += 1 {
		testing.expect_value(t, jis_number_key(kc), digit_map[kc])
	}
	testing.expect_value(t, jis_number_key(0xFFFF), u8(0))
}

@(test)
test_apply_voicing_exhaustive :: proc(t: ^testing.T) {
	Pair :: struct {
		base: rune,
		want: rune,
	}
	dakuten := [?]Pair{
		{'う', 'ゔ'},
		{'か', 'が'}, {'き', 'ぎ'}, {'く', 'ぐ'}, {'け', 'げ'}, {'こ', 'ご'},
		{'さ', 'ざ'}, {'し', 'じ'}, {'す', 'ず'}, {'せ', 'ぜ'}, {'そ', 'ぞ'},
		{'た', 'だ'}, {'ち', 'ぢ'}, {'つ', 'づ'}, {'て', 'で'}, {'と', 'ど'},
		{'は', 'ば'}, {'ひ', 'び'}, {'ふ', 'ぶ'}, {'へ', 'べ'}, {'ほ', 'ぼ'},
	}
	handakuten := [?]Pair{
		{'は', 'ぱ'}, {'ひ', 'ぴ'}, {'ふ', 'ぷ'}, {'へ', 'ぺ'}, {'ほ', 'ぽ'},
	}

	want_dak: [0x10000]u32
	want_han: [0x10000]u32
	for cp := u32(0); cp < 0x10000; cp += 1 {
		want_dak[cp] = cp
		want_han[cp] = cp
	}
	for p in dakuten {
		want_dak[u32(p.base)] = u32(p.want)
	}
	for p in handakuten {
		want_han[u32(p.base)] = u32(p.want)
	}

	for cp := u32(0); cp < 0x10000; cp += 1 {
		testing.expect_value(t, apply_voicing(cp, KANA_DAKUTEN), want_dak[cp])
		testing.expect_value(t, apply_voicing(cp, KANA_HANDAKUTEN), want_han[cp])
		testing.expect_value(t, apply_voicing(cp, 0), cp)
		testing.expect_value(t, apply_voicing(cp, u32('あ')), cp)
	}

	// Supplementary plane and upper u32 boundaries stay unchanged without overflow.
	extras := [?]u32{0x10000, 0x1F600, 0x10FFFF, 0xFFFF_FFFE, 0xFFFF_FFFF}
	for cp in extras {
		testing.expect_value(t, apply_voicing(cp, KANA_DAKUTEN), cp)
		testing.expect_value(t, apply_voicing(cp, KANA_HANDAKUTEN), cp)
	}
}

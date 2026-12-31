#+test
package dictfile

import "core:strings"
import "core:testing"

@(test)
test_decode_key_into_matches_decode_key :: proc(t: ^testing.T) {
	cases := [?]string{
		"",
		"あ",
		"しんかんせん",
		"こーひー",
		"abc123",
		"あい-xyzー",
	}
	for s in cases {
		enc_buf: [128]u8
		en, eok := encode_key(s, enc_buf[:])
		testing.expect(t, eok)

		dec_buf: [MAX_COMPACT_STR_BYTES]u8
		dn, dok := decode_key_into(enc_buf[:en], dec_buf[:])
		testing.expect(t, dok)
		testing.expect_value(t, string(dec_buf[:dn]), s)
	}

	// Small output buffer rejects overflow cleanly.
	enc_buf: [16]u8
	en, _ := encode_key("しんかんせん", enc_buf[:])
	tiny: [4]u8
	_, tok := decode_key_into(enc_buf[:en], tiny[:])
	testing.expect(t, !tok)
}

@(test)
test_key_prefix_iter_compact_multi_block :: proc(t: ^testing.T) {
	// Build 40 sorted compact keys spanning 2 front-coded blocks (32 + 8):
	//   30 keys starting with "あ" (encoded [2, 1]..[2, 30])
	//   10 keys starting with "い" (encoded [4, 1]..[4, 10]) -> straddles block 0/1 boundary!
	key_blocks := make([dynamic]u8)
	defer delete(key_blocks)
	key_dir := make([dynamic]Compact_Block_Entry)
	defer delete(key_dir)

	total_keys :: u32(40)
	keys: [40][2]u8
	for i in 0 ..< 30 {
		keys[i] = [2]u8{2, u8(i + 1)} // "あ" + kana(i+1)
	}
	for i in 0 ..< 10 {
		keys[30 + i] = [2]u8{4, u8(i + 1)} // "い" + kana(i+1)
	}

	// Emit block 0 (32 entries: 30 "あ*" + 2 "い*").
	append(&key_dir, Compact_Block_Entry{byte_off = 0, aux_base = 0})
	append(&key_blocks, u8(2), keys[0][0], keys[0][1], u8(1))
	for i in 1 ..< 32 {
		prev := keys[i - 1]
		cur := keys[i]
		lcp: u8 = 0
		if prev[0] == cur[0] {
			lcp = 1
		}
		suf := u8(2 - lcp)
		append(&key_blocks, (lcp << 4) | suf)
		for k := int(lcp); k < 2; k += 1 {
			append(&key_blocks, cur[k])
		}
		append(&key_blocks, u8(1))
	}
	append(&key_dir, Compact_Block_Entry{byte_off = u32(len(key_blocks)), aux_base = 32})

	// Emit block 1 (8 entries: remaining 8 "い*").
	append(&key_blocks, u8(2), keys[32][0], keys[32][1], u8(1))
	for i in 33 ..< 40 {
		append(&key_blocks, u8(0x11), keys[i][1], u8(1))
	}
	append(&key_dir, Compact_Block_Entry{byte_off = u32(len(key_blocks)), aux_base = total_keys})

	v := View{
		compact       = true,
		key_count_v2  = total_keys,
		tok_count_v2  = total_keys,
		key_blocks    = key_blocks[:],
		key_block_dir = key_dir[:],
	}

	// 1. Prefix "あ" (encoded [2]) -> exactly 30 entries (idx 0..29).
	p_a := [1]u8{2}
	it_a := key_prefix_iter(v, p_a[:])
	cnt_a := 0
	for {
		ki, kb, sp, ok := key_prefix_next(&it_a)
		if !ok do break
		testing.expect_value(t, ki, u32(cnt_a))
		testing.expect_value(t, len(kb), 2)
		testing.expect_value(t, kb[0], u8(2))
		testing.expect_value(t, sp.start, u32(cnt_a))
		testing.expect_value(t, sp.count, u32(1))
		cnt_a += 1
	}
	testing.expect_value(t, cnt_a, 30)

	// 2. Prefix "い" (encoded [4]) -> crosses block 0->1 boundary -> exactly 10 entries (idx 30..39).
	p_i := [1]u8{4}
	it_i := key_prefix_iter(v, p_i[:])
	cnt_i := 0
	for {
		ki, kb, sp, ok := key_prefix_next(&it_i)
		if !ok do break
		testing.expect_value(t, ki, u32(30 + cnt_i))
		testing.expect_value(t, kb[0], u8(4))
		testing.expect_value(t, sp.start, u32(30 + cnt_i))
		cnt_i += 1
	}
	testing.expect_value(t, cnt_i, 10)

	// 3. Missing prefix before first block ([1]), between ([3]), and after last block ([5]) -> 0 entries.
	for b in ([3]u8{1, 3, 5}) {
		pm := [1]u8{b}
		it_m := key_prefix_iter(v, pm[:])
		_, _, _, ok := key_prefix_next(&it_m)
		testing.expect(t, !ok)
	}

	// 4. Empty prefix iterates all 40 entries in order.
	it_all := key_prefix_iter(v, nil)
	cnt_all := 0
	for {
		ki, _, _, ok := key_prefix_next(&it_all)
		if !ok do break
		testing.expect_value(t, ki, u32(cnt_all))
		cnt_all += 1
	}
	testing.expect_value(t, cnt_all, 40)
}

@(test)
test_key_prefix_iter_flat_view :: proc(t: ^testing.T) {
	// Flat mock view with 3 keys: "かい", "かいぎ", "しんかんせん".
	k0, _ := encode_key_alloc("かい")
	k1, _ := encode_key_alloc("かいぎ")
	k2, _ := encode_key_alloc("しんかんせん")
	defer delete(k0)
	defer delete(k1)
	defer delete(k2)

	kb := make([dynamic]u8)
	defer delete(kb)
	koffs := [4]u32{0, u32(len(k0)), u32(len(k0) + len(k1)), u32(len(k0) + len(k1) + len(k2))}
	append(&kb, ..k0)
	append(&kb, ..k1)
	append(&kb, ..k2)
	ktoks := [4]u32{0, 1, 2, 3}

	v := View{
		compact     = false,
		key_bytes   = kb[:],
		key_offsets = koffs[:],
		key_tokens  = ktoks[:],
	}

	pref_buf: [16]u8
	pn, _ := encode_key("かい", pref_buf[:])
	it := key_prefix_iter(v, pref_buf[:pn])
	hits := 0
	for {
		ki, key_b, sp, ok := key_prefix_next(&it)
		if !ok do break
		testing.expect(t, ki == 0 || ki == 1)
		testing.expect_value(t, sp.count, u32(1))
		dec_buf: [64]u8
		dn, dok := decode_key_into(key_b, dec_buf[:])
		testing.expect(t, dok)
		testing.expect(t, strings.has_prefix(string(dec_buf[:dn]), "かい"))
		hits += 1
	}
	testing.expect_value(t, hits, 2)
}

#+test
package bpe

import "core:testing"

@(test)
test_gpt2_byte_mapping_roundtrip :: proc(t: ^testing.T) {
	seen: [512]bool
	for b in 0 ..< 256 {
		r := gpt2_byte_to_unicode(u8(b))
		testing.expect(t, int(r) >= 0 && int(r) < 512, "rune in range")
		testing.expect(t, !seen[int(r)], "unique rune per byte")
		seen[int(r)] = true
		back, ok := gpt2_unicode_to_byte(r)
		testing.expect(t, ok && back == u8(b), "roundtrip byte")
	}
}

@(test)
test_compile_and_encode :: proc(t: ^testing.T) {
	// Build a tiny vocabulary covering:
	// 0=[UNK], 1=[PAD], 2=<s>, 3=</s>
	// 4='a', 5=0xE3, 6=0x81, 7=0x82, 8=0x84
	// 9=0xE3+0x81, 10=0xE3+0x81+0x82 ("あ")
	// Note: 0x20 (' ') is absent -> must map to [UNK]=0.
	pieces := [11][]u8{
		nil, nil, nil, nil,
		{'a'},
		{0xE3},
		{0x81},
		{0x82},
		{0x84},
		{0xE3, 0x81},
		{0xE3, 0x81, 0x82},
	}
	merges_l := []u32{5, 9}
	merges_r := []u32{6, 7}
	merges_o := []u32{9, 10}

	blob, ok := compile_to_bytes(pieces[:], {0, 1, 2, 3}, merges_l, merges_r, merges_o)
	testing.expect(t, ok, "compile_to_bytes")
	defer delete(blob)

	tbl, open_ok := open_from_bytes(blob)
	testing.expect(t, open_ok, "open_from_bytes")

	// "あ" (0xE3 0x81 0x82) merges to single token 10.
	// "い" (0xE3 0x81 0x84) merges first two bytes to 9, leaving [9, 8].
	// "a " -> [4, 0].
	ids: [16]u32
	offs: [16]i32
	n, enc_ok := encode_with_offsets(&tbl, "あいa ", ids[:], offs[:])
	testing.expect(t, enc_ok, "encode_with_offsets")
	testing.expect_value(t, n, 5)
	testing.expect_value(t, ids[0], u32(10))
	testing.expect_value(t, ids[1], u32(9))
	testing.expect_value(t, ids[2], u32(8))
	testing.expect_value(t, ids[3], u32(4))
	testing.expect_value(t, ids[4], u32(0))

	testing.expect_value(t, offs[0], i32(0))
	testing.expect_value(t, offs[1], i32(3))
	testing.expect_value(t, offs[2], i32(3))
	testing.expect_value(t, offs[3], i32(6))
	testing.expect_value(t, offs[4], i32(7))

	// Check token_piece
	p10 := token_piece(&tbl, 10)
	testing.expect(t, string(p10) == "あ", "token_piece 10 == あ")
	p0 := token_piece(&tbl, 0)
	testing.expect(t, len(p0) == 0, "special token piece empty")

	// Truncated blob rejected.
	_, bad_ok := open_from_bytes(blob[:16])
	testing.expect(t, !bad_ok, "truncated rejected")
}

@(test)
test_parse_gpt2_files :: proc(t: ^testing.T) {
	// Byte 0xE3 -> 'ã' (U+00E3), 0x81 -> 'ģ' (U+0123), 0x82 -> 'Ĥ' (U+0124)
	vocab_json := `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10}`
	merges_txt := "#version: 0.2\nã ģ\nãģ Ĥ\n"

	blob, ok := parse_gpt2_files(transmute([]u8)vocab_json, transmute([]u8)merges_txt, 11)
	testing.expect(t, ok, "parse_gpt2_files")
	defer delete(blob)

	tbl, open_ok := open_from_bytes(blob)
	testing.expect(t, open_ok, "open parsed blob")

	ids: [8]u32
	n, enc_ok := encode(&tbl, "xyあ", ids[:])
	testing.expect(t, enc_ok && n == 3 && ids[0] == 4 && ids[1] == 5 && ids[2] == 10, "encode xyあ")
}

@(test)
test_parse_tokenizer_json_equivalence :: proc(t: ^testing.T) {
	vocab_json := `{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10}`
	merges_txt := "#version: 0.2\nã ģ\nãģ Ĥ\n"

	// Format 1: merges as 2-element string arrays (as in nagamochi-v1-stage2/tokenizer.json).
	tok_json_arr := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":[["ã","ģ"],["ãģ","Ĥ"]]}}`
	// Format 2: merges as space-separated strings.
	tok_json_str := `{"version":"1.0","model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5,"ã":6,"ģ":7,"Ĥ":8,"ãģ":9,"ãģĤ":10},"merges":["ã ģ","ãģ Ĥ"]}}`

	blob_gpt2, ok1 := parse_gpt2_files(transmute([]u8)vocab_json, transmute([]u8)merges_txt, 11)
	testing.expect(t, ok1, "parse_gpt2_files")
	defer delete(blob_gpt2)

	blob_arr, ok2 := parse_tokenizer_json(transmute([]u8)tok_json_arr, 11)
	testing.expect(t, ok2, "parse_tokenizer_json array merges")
	defer delete(blob_arr)

	blob_str, ok3 := parse_tokenizer_json(transmute([]u8)tok_json_str, 11)
	testing.expect(t, ok3, "parse_tokenizer_json string merges")
	defer delete(blob_str)

	// Compiled binary tables must be byte-for-byte identical.
	testing.expect_value(t, len(blob_arr), len(blob_gpt2))
	testing.expect_value(t, len(blob_str), len(blob_gpt2))
	for i in 0 ..< len(blob_gpt2) {
		testing.expect_value(t, blob_arr[i], blob_gpt2[i])
		testing.expect_value(t, blob_str[i], blob_gpt2[i])
	}

	tbl, open_ok := open_from_bytes(blob_arr)
	testing.expect(t, open_ok, "open_from_bytes tokenizer.json")
	ids: [8]u32
	n, enc_ok := encode(&tbl, "xyあ", ids[:])
	testing.expect(t, enc_ok && n == 3 && ids[0] == 4 && ids[1] == 5 && ids[2] == 10, "encode xyあ via tokenizer.json")

	// Mismatched special token id in added_tokens must be rejected.
	bad_special := `{"version":"1.0","added_tokens":[{"id":9,"content":"</s>","special":true}],"model":{"type":"BPE","vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4},"merges":[]}}`
	_, bad_ok := parse_tokenizer_json(transmute([]u8)bad_special, 5)
	testing.expect(t, !bad_ok, "mismatched added_tokens rejected")

	// model.unk_token == null drops missing bytes (matching HF tokenizer.json for nagamochi).
	tok_json_null_unk := `{"version":"1.0","added_tokens":[{"id":0,"content":"[UNK]","special":true},{"id":1,"content":"[PAD]","special":true},{"id":2,"content":"<s>","special":true},{"id":3,"content":"</s>","special":true}],"model":{"type":"BPE","unk_token":null,"vocab":{"[UNK]":0,"[PAD]":1,"<s>":2,"</s>":3,"x":4,"y":5},"merges":[]}}`
	blob_null, ok_null := parse_tokenizer_json(transmute([]u8)tok_json_null_unk, 6)
	testing.expect(t, ok_null, "parse_tokenizer_json with null unk_token")
	defer delete(blob_null)
	tbl_null, open_null := open_from_bytes(blob_null)
	testing.expect(t, open_null, "open null unk table")
	n_sp, sp_ok := encode(&tbl_null, "x y", ids[:])
	testing.expect(t, sp_ok && n_sp == 2 && ids[0] == 4 && ids[1] == 5, "null unk_token drops missing space")
}

@(test)
test_ll8_oob_token_ids_rejected :: proc(t: ^testing.T) {
	pieces := [11][]u8{
		nil, nil, nil, nil,
		{'a'},
		{0xE3},
		{0x81},
		{0x82},
		{0x84},
		{0xE3, 0x81},
		{0xE3, 0x81, 0x82},
	}
	merges_l := []u32{5, 9}
	merges_r := []u32{6, 7}
	merges_o := []u32{9, 10}

	base, ok := compile_to_bytes(pieces[:], {0, 1, 2, 3}, merges_l, merges_r, merges_o)
	testing.expect(t, ok, "compile base")
	defer delete(base)

	// 1. byte_to_token == vocab_size
	b1 := make([]u8, len(base))
	defer delete(b1)
	copy(b1, base)
	hdr1 := (^Header)(raw_data(b1))
	hdr1.byte_to_token['a'] = hdr1.vocab_size
	_, ok1 := open_from_bytes(b1)
	testing.expect(t, !ok1, "byte_to_token == vocab_size must be rejected")

	// 2. byte_to_token == 5000000
	hdr1.byte_to_token['a'] = 5_000_000
	_, ok2 := open_from_bytes(b1)
	testing.expect(t, !ok2, "byte_to_token == 5000000 must be rejected")

	// Find a populated merge slot.
	b2 := make([]u8, len(base))
	defer delete(b2)
	copy(b2, base)
	hdr2 := (^Header)(raw_data(b2))
	merges_off := size_of(Header)
	slot_idx := -1
	for i in 0 ..< int(hdr2.merge_cap) {
		e := (^Merge_Entry)(&b2[merges_off + i * size_of(Merge_Entry)])
		if e.rank != NO_TOKEN {
			slot_idx = i
			break
		}
	}
	testing.expect(t, slot_idx >= 0, "found populated merge slot")
	if slot_idx < 0 {
		return
	}

	// 3. merge.left >= vocab_size
	copy(b2, base)
	m_left := (^Merge_Entry)(&b2[merges_off + slot_idx * size_of(Merge_Entry)])
	m_left.left = hdr2.vocab_size
	_, ok_l := open_from_bytes(b2)
	testing.expect(t, !ok_l, "merge.left >= vocab_size must be rejected")

	// 4. merge.right >= vocab_size
	copy(b2, base)
	m_right := (^Merge_Entry)(&b2[merges_off + slot_idx * size_of(Merge_Entry)])
	m_right.right = hdr2.vocab_size + 5
	_, ok_r := open_from_bytes(b2)
	testing.expect(t, !ok_r, "merge.right >= vocab_size must be rejected")

	// 5. merge.merged >= vocab_size
	copy(b2, base)
	m_out := (^Merge_Entry)(&b2[merges_off + slot_idx * size_of(Merge_Entry)])
	m_out.merged = 5_000_000
	_, ok_m := open_from_bytes(b2)
	testing.expect(t, !ok_m, "merge.merged >= vocab_size must be rejected")

	// 6. hdr.vocab_size == 0xFFFFFFFF (NO_TOKEN) must NOT wrap vocab_size+1 to 0 or panic.
	copy(b2, base)
	hdr_wrap := (^Header)(raw_data(b2))
	hdr_wrap.vocab_size = NO_TOKEN
	_, ok_wrap := open_from_bytes(b2)
	testing.expect(t, !ok_wrap, "vocab_size == 0xFFFFFFFF must be rejected without panic")

	// 7. hdr.vocab_size == 0xFFFFFFFE must fail bounds check in u64 without wrapping.
	copy(b2, base)
	hdr_big := (^Header)(raw_data(b2))
	hdr_big.vocab_size = NO_TOKEN - 1
	_, ok_big := open_from_bytes(b2)
	testing.expect(t, !ok_big, "vocab_size == 0xFFFFFFFE must be rejected without panic")
}

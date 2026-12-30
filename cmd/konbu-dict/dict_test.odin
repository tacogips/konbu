#+test
package konbu_dict

import "core:bytes"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "konbu:dictfile"

@(test)
test_pattern_matcher :: proc(t: ^testing.T) {
	// Basic prefix match with alternation and wildcard
	{
		p, ok := pattern_compile("記号,(句点|読点)", false)
		testing.expect(t, ok)
		defer pattern_destroy(&p)
		testing.expect(t, pattern_match(&p, "記号,句点,*,*,*,*,*"))
		testing.expect(t, pattern_match(&p, "記号,読点,*,*,*,*,*"))
		testing.expect(t, !pattern_match(&p, "名詞,一般,*,*,*,*,*"))
	}
	// Wildcard field and end anchor
	{
		p, ok := pattern_compile("^名詞,一般,*,*,*,*,*$", false)
		testing.expect(t, ok)
		defer pattern_destroy(&p)
		testing.expect(t, pattern_match(&p, "名詞,一般,*,*,*,*,*"))
		testing.expect(t, !pattern_match(&p, "名詞,一般,*,*,*,*,*,extra"))
		testing.expect(t, !pattern_match(&p, "名詞,固有名詞,*,*,*,*,*"))
	}
	// Boundary field anchor (when pattern does not end with comma)
	{
		p, ok := pattern_compile("名詞,一般", true)
		testing.expect(t, ok)
		defer pattern_destroy(&p)
		testing.expect(t, pattern_match(&p, "名詞,一般"))
		testing.expect(t, pattern_match(&p, "名詞,一般,*,*,*,*,*"))
		testing.expect(t, !pattern_match(&p, "名詞,一般名詞,*,*,*,*,*"))
	}
	// Prefix comma disables strict field boundary
	{
		p, ok := pattern_compile("名詞,一般,", false)
		testing.expect(t, ok)
		defer pattern_destroy(&p)
		testing.expect(t, pattern_match(&p, "名詞,一般,*,*,*,*,*"))
		testing.expect(t, !pattern_match(&p, "名詞,一般"))
	}
}

@(test)
test_synthetic_build_verify_and_determinism :: proc(t: ^testing.T) {
	tmp, derr := os.make_directory_temp("", "konbu-dict-synth-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	out1, _ := filepath.join({tmp, "dict1.dict"}, context.allocator)
	defer delete(out1)
	out2, _ := filepath.join({tmp, "dict2.dict"}, context.allocator)
	defer delete(out2)

	src := "tests/data/src"
	stats1, ok1 := build_dictionary(src, out1)
	testing.expect(t, ok1)
	if !ok1 do return
	testing.expect_value(t, stats1.pos_count, u32(4))
	testing.expect_value(t, stats1.token_count, u32(9))
	testing.expect_value(t, stats1.romaji_rules, u32(8))

	stats2, ok2 := build_dictionary(src, out2)
	testing.expect(t, ok2)
	if !ok2 do return
	testing.expect_value(t, stats1.file_size, stats2.file_size)

	// Two builds must produce identical bytes.
	b1, e1 := os.read_entire_file(out1, context.allocator)
	testing.expect(t, e1 == nil)
	defer delete(b1)
	b2, e2 := os.read_entire_file(out2, context.allocator)
	testing.expect(t, e2 == nil)
	defer delete(b2)
	testing.expect(t, bytes.equal(b1, b2))

	// verify and check-source must both succeed.
	testing.expect(t, verify_dictionary(out1))
	testing.expect(t, check_against_source(src, out1))

	// Spot-check lookups through dictfile v3 compact accessors.
	f, ferr := dictfile.open(out1)
	testing.expect_value(t, ferr, dictfile.Error.None)
	defer dictfile.close(&f)
	v := dictfile.view(&f)
	testing.expect(t, v.compact && v.compact_conns && v.compact_seg)

	enc, _ := dictfile.encode_key_alloc("あい")
	defer delete(enc)
	kidx, sp, key_found := dictfile.find_key_span(v, enc)
	testing.expect(t, key_found)
	testing.expect_value(t, sp.count, u32(2))

	// Tokens sorted by cost: 藍 (400) before 愛 (500).
	t0, ok_t0 := dictfile.token_at(v, sp.start)
	t1, ok_t1 := dictfile.token_at(v, sp.start + 1)
	testing.expect(t, ok_t0 && ok_t1)
	testing.expect_value(t, t0.cost, u16(400))
	testing.expect_value(t, t1.cost, u16(500))
	vbuf0: [128]u8
	vbuf1: [128]u8
	v0, _ := dictfile.read_value(v, t0.value_idx, vbuf0[:])
	v1, _ := dictfile.read_value(v, t1.value_idx, vbuf1[:])
	testing.expect_value(t, v0, "藍")
	testing.expect_value(t, v1, "愛")

	// Reverse index lookup for "愛" via find_value + value_tok_iter.
	vidx, vfound := dictfile.find_value(v, transmute([]u8)string("愛"))
	testing.expect(t, vfound)
	it := dictfile.value_tok_iter(v, vidx)
	rev_tok, rev_ok := dictfile.value_tok_next(&it)
	testing.expect(t, rev_ok)
	_, rev_more := dictfile.value_tok_next(&it)
	testing.expect(t, !rev_more)
	owner_k, kok := dictfile.key_of_token(v, rev_tok)
	testing.expect(t, kok)
	testing.expect_value(t, owner_k, kidx)

	// Connection matrix spot-check: (rid=1, lid=2) -> index 1*4+2 = 6 -> 350.
	testing.expect_value(t, dictfile.edge_cost(v, 1, 2), i16(350))

	// Segmenter spot-check:
	testing.expect(t, !dictfile.is_segment_boundary(v, 1, 2))
	testing.expect(t, !dictfile.is_segment_boundary(v, 1, 1))
	testing.expect(t, dictfile.is_segment_boundary(v, 3, 1))
	testing.expect(t, dictfile.is_segment_boundary(v, 0, 2))

	// Penalties spot-check:
	testing.expect_value(t, dictfile.prefix_penalty(v, 2), u16(3000))
	testing.expect_value(t, dictfile.suffix_penalty(v, 1), u16(300))
	testing.expect_value(t, dictfile.suffix_penalty(v, 3), u16(500))

	// Extras spot-check: symbols ("ほし" -> ☆, ★), single_kanji ("あい" -> 愛, 藍, 合)
	enc_hoshi, _ := dictfile.encode_key_alloc("ほし")
	defer delete(enc_hoshi)
	ss, sc, sfound := dictfile.lookup_extras(v.symbols, enc_hoshi)
	testing.expect(t, sfound)
	testing.expect_value(t, sc, u32(2))
	s0, _ := dictfile.extra_item(v.symbols, ss)
	s1, _ := dictfile.extra_item(v.symbols, ss + 1)
	testing.expect_value(t, s0, "☆")
	testing.expect_value(t, s1, "★")

	ks, kc, kfound := dictfile.lookup_extras(v.single_kanji, enc)
	testing.expect(t, kfound)
	testing.expect_value(t, kc, u32(3))
	k0, _ := dictfile.extra_item(v.single_kanji, ks)
	testing.expect_value(t, k0, "愛")

	// Romaji spot-check: "kk" -> ("っ", "k")
	found_kk := false
	for i in 0 ..< len(v.romaji.entries) {
		ri, ro, rc, ok := dictfile.romaji_rule(v.romaji, i)
		testing.expect(t, ok)
		if ri == "kk" {
			testing.expect_value(t, ro, "っ")
			testing.expect_value(t, rc, "k")
			found_kk = true
		}
	}
	testing.expect(t, found_kk)
}

@(test)
test_verify_rejects_corrupted_preconditions :: proc(t: ^testing.T) {
	tmp, derr := os.make_directory_temp("", "konbu-dict-corrupt-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	good_path, _ := filepath.join({tmp, "good.dict"}, context.allocator)
	defer delete(good_path)
	_, ok := build_dictionary("tests/data/src", good_path)
	testing.expect(t, ok)
	if !ok do return

	orig, rerr := os.read_entire_file(good_path, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(orig)

	// Open via dictfile.open to read the validated header.
	gf, gerr := dictfile.open(good_path)
	testing.expect_value(t, gerr, dictfile.Error.None)
	hdr := gf.header
	dictfile.close(&gf)

	// 1. Connection cost < 0 or > 32767 (in compact row_modes) must be rejected by verify_dictionary.
	{
		bad := make([]u8, len(orig))
		defer delete(bad)
		copy(bad, orig)
		conn_off := int(hdr.sections[int(dictfile.Section_Kind_V2.Connections)].offset)
		// v3 compact layout: 16-byte header + mask (4*1*8=32) + row_bases (5*4=20) + row_modes[0] at +68.
		mode0_off := conn_off + size_of(dictfile.Conn_Compact_Header) + 4 * 8 + 5 * 4
		bad[mode0_off] = 0xFF
		bad[mode0_off + 1] = 0xFF
		bp, _ := filepath.join({tmp, "bad_conn.dict"}, context.allocator)
		defer delete(bp)
		_ = os.write_entire_file(bp, bad)
		testing.expect(t, !verify_dictionary(bp))
	}

	// 1b. Corrupt chunk_rank in compact Connections must be rejected (both at open and verify).
	{
		bad := make([]u8, len(orig))
		defer delete(bad)
		copy(bad, orig)
		conn_off := int(hdr.sections[int(dictfile.Section_Kind_V2.Connections)].offset)
		rank0_off := conn_off + size_of(dictfile.Conn_Compact_Header) + 4 * 8 + 5 * 4 + 4 * 2
		bad[rank0_off] = 1
		bp, _ := filepath.join({tmp, "bad_conn_rank.dict"}, context.allocator)
		defer delete(bp)
		_ = os.write_entire_file(bp, bad)
		testing.expect(t, !verify_dictionary(bp))
	}

	// 2. Out-of-range POS id in Token_Pos_Pairs must be rejected by verify_dictionary.
	{
		bad := make([]u8, len(orig))
		defer delete(bad)
		copy(bad, orig)
		pair_off := int(hdr.sections[int(dictfile.Section_Kind_V2.Token_Pos_Pairs)].offset)
		// Set lid bits [11:0] to 0xFFF (4095 >= pos_count=4).
		bad[pair_off] = 0xFF
		bad[pair_off + 1] |= 0x0F
		bp, _ := filepath.join({tmp, "bad_pair.dict"}, context.allocator)
		defer delete(bp)
		_ = os.write_entire_file(bp, bad)
		testing.expect(t, !verify_dictionary(bp))
	}

	// 3. Corrupt Key_Block_Dir offset beyond key_blocks bounds must be rejected.
	{
		bad := make([]u8, len(orig))
		defer delete(bad)
		copy(bad, orig)
		dir_off := int(hdr.sections[int(dictfile.Section_Kind_V2.Key_Block_Dir)].offset)
		bad[dir_off] = 0xFF
		bad[dir_off + 1] = 0xFF
		bad[dir_off + 2] = 0x00
		bad[dir_off + 3] = 0x00
		bp, _ := filepath.join({tmp, "bad_dir.dict"}, context.allocator)
		defer delete(bp)
		_ = os.write_entire_file(bp, bad)
		testing.expect(t, !verify_dictionary(bp))
	}
}

@(private = "file")
copy_synth_dict_src :: proc(src_root, dst_root: string) -> bool {
	rel_files := [?]string{
		"data/dictionary_oss/connection_single_column.txt",
		"data/dictionary_oss/dictionary00.txt",
		"data/dictionary_oss/id.def",
		"data/preedit/romanji-hiragana.tsv",
		"data/rules/boundary.def",
		"data/rules/pos_matcher_rule.def",
		"data/rules/segmenter.def",
		"data/single_kanji/single_kanji.tsv",
		"data/symbol/symbol.tsv",
	}
	for rel in rel_files {
		sp, _ := filepath.join({src_root, rel}, context.allocator)
		defer delete(sp)
		dp, _ := filepath.join({dst_root, rel}, context.allocator)
		defer delete(dp)
		dir := filepath.dir(dp)
		if !os.is_dir(dir) {
			if err := os.make_directory_all(dir); err != nil do return false
		}
		raw, rerr := os.read_entire_file(sp, context.allocator)
		if rerr != nil do return false
		defer delete(raw)
		if werr := os.write_entire_file(dp, raw); werr != nil do return false
	}
	return true
}

@(test)
test_boundary_penalty_limits_le8 :: proc(t: ^testing.T) {
	tmp, derr := os.make_directory_temp("", "konbu-dict-pen-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	// 1. Penalty 32767 (exact MAX_PENALTY) must be accepted by build and verify.
	{
		sdir, _ := filepath.join({tmp, "src_32767"}, context.allocator)
		defer delete(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		bp, _ := filepath.join({sdir, "data/rules/boundary.def"}, context.allocator)
		defer delete(bp)
		_ = os.write_entire_file(bp, transmute([]u8)string(
			"PREFIX 助詞,(格助詞|連体化) 32767\n" +
			"PREFIX 名詞,一般, 0\n" +
			"SUFFIX 名詞,一般, 32767\n" +
			"SUFFIX 記号,句点 500\n",
		))
		out_p, _ := filepath.join({tmp, "pen_32767.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, ok, "penalty 32767 must be accepted by build_dictionary")
		if ok {
			testing.expect(t, verify_dictionary(out_p), "penalty 32767 must be accepted by verify_dictionary")
		}
	}

	// 2. Penalties 32768 and 65535 must be refused by build_dictionary.
	for bad_val in ([?]string{"32768", "65535"}) {
		sdir, _ := filepath.join({tmp, "src_bad"}, context.allocator)
		defer delete(sdir)
		_ = os.remove_all(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		bp, _ := filepath.join({sdir, "data/rules/boundary.def"}, context.allocator)
		defer delete(bp)
		content := fmt.aprintf("PREFIX 助詞,(格助詞|連体化) 3000\nPREFIX 名詞,一般, 0\nSUFFIX 名詞,一般, %s\nSUFFIX 記号,句点 500\n", bad_val)
		defer delete(content)
		_ = os.write_entire_file(bp, transmute([]u8)content)
		out_p, _ := filepath.join({tmp, "pen_bad.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, !ok, "penalty > 32767 must be rejected by build_dictionary")
	}

	// 3. Binary-only corruption of penalty section to 32768 and 65535 must be refused by verify_dictionary.
	good_p, _ := filepath.join({tmp, "good.dict"}, context.allocator)
	defer delete(good_p)
	_, gok := build_dictionary("tests/data/src", good_p)
	testing.expect(t, gok)
	if !gok do return
	orig, rerr := os.read_entire_file(good_p, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(orig)
	gf, gerr := dictfile.open(good_p)
	testing.expect_value(t, gerr, dictfile.Error.None)
	hdr := gf.header
	dictfile.close(&gf)

	pen_off := int(hdr.sections[int(dictfile.Section_Kind_V2.Penalties)].offset)
	for bad_u16 in ([?]u16{32768, 65535}) {
		bad := make([]u8, len(orig))
		defer delete(bad)
		copy(bad, orig)
		// Corrupt prefix penalty of pos 1 (index 2 in []u16, byte offset +4).
		bad[pen_off + 4] = u8(bad_u16 & 0xFF)
		bad[pen_off + 5] = u8(bad_u16 >> 8)
		corrupt_p, _ := filepath.join({tmp, "corrupt_pen.dict"}, context.allocator)
		defer delete(corrupt_p)
		_ = os.write_entire_file(corrupt_p, bad)
		testing.expect(t, !verify_dictionary(corrupt_p), "corrupted penalty > 32767 must be rejected by verify_dictionary")
	}
}

@(test)
test_romaji_output_limits_lt15 :: proc(t: ^testing.T) {
	tmp, derr := os.make_directory_temp("", "konbu-dict-rom-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	// 1. Exact-fit 12-byte output (4 hiragana chars = 12 UTF-8 bytes) must pass build and verify.
	{
		sdir, _ := filepath.join({tmp, "src_fit"}, context.allocator)
		defer delete(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		rp, _ := filepath.join({sdir, "data/preedit/romanji-hiragana.tsv"}, context.allocator)
		defer delete(rp)
		_ = os.write_entire_file(rp, transmute([]u8)string("a\tあ\nu\tああああ\n"))
		out_p, _ := filepath.join({tmp, "rom_fit.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, ok, "12-byte romaji output must be accepted by build_dictionary")
		if ok {
			testing.expect(t, verify_dictionary(out_p), "12-byte romaji output must be accepted by verify_dictionary")
		}
	}

	// 2. Over-limit outputs (13 bytes and 33 bytes = 11x あ) must be refused by build_dictionary.
	for bad_out in ([?]string{"ああああa", "あああああああああああ"}) {
		sdir, _ := filepath.join({tmp, "src_over"}, context.allocator)
		defer delete(sdir)
		_ = os.remove_all(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		rp, _ := filepath.join({sdir, "data/preedit/romanji-hiragana.tsv"}, context.allocator)
		defer delete(rp)
		content := fmt.aprintf("a\tあ\nu\t%s\n", bad_out)
		defer delete(content)
		_ = os.write_entire_file(rp, transmute([]u8)content)
		out_p, _ := filepath.join({tmp, "rom_over.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, !ok, "over-limit romaji output must be rejected by build_dictionary")
	}

	// 3. Binary-only corruption of a romaji rule's out_len > 12 must be refused by verify_dictionary.
	good_p, _ := filepath.join({tmp, "good_rom.dict"}, context.allocator)
	defer delete(good_p)
	_, gok := build_dictionary("tests/data/src", good_p)
	testing.expect(t, gok)
	if !gok do return
	orig, rerr := os.read_entire_file(good_p, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(orig)
	gf, gerr := dictfile.open(good_p)
	testing.expect_value(t, gerr, dictfile.Error.None)
	hdr := gf.header
	dictfile.close(&gf)

	bad := make([]u8, len(orig))
	defer delete(bad)
	copy(bad, orig)
	rom_off := int(hdr.sections[int(dictfile.Section_Kind_V2.Romaji_Rules)].offset)
	entry0_off := rom_off + size_of(dictfile.Romaji_Header)
	bad[entry0_off + 4] = 0
	bad[entry0_off + 5] = 0
	bad[entry0_off + 6] = 0
	bad[entry0_off + 7] = 0
	bad[entry0_off + 13] = 13
	corrupt_p, _ := filepath.join({tmp, "corrupt_rom.dict"}, context.allocator)
	defer delete(corrupt_p)
	_ = os.write_entire_file(corrupt_p, bad)
	testing.expect(t, !verify_dictionary(corrupt_p), "corrupted romaji out_len > 12 must be rejected by verify_dictionary")
}

@(test)
test_v3_multiblock_escapes_high_cost_and_reverse_index :: proc(t: ^testing.T) {
	tmp, derr := os.make_directory_temp("", "konbu-dict-v3-multi-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	dict_oss, _ := filepath.join({tmp, "data", "dictionary_oss"}, context.allocator)
	rules_dir, _ := filepath.join({tmp, "data", "rules"}, context.allocator)
	sym_dir, _ := filepath.join({tmp, "data", "symbol"}, context.allocator)
	sk_dir, _ := filepath.join({tmp, "data", "single_kanji"}, context.allocator)
	pre_dir, _ := filepath.join({tmp, "data", "preedit"}, context.allocator)
	defer {
		delete(dict_oss); delete(rules_dir); delete(sym_dir); delete(sk_dir); delete(pre_dir)
	}
	_ = os.make_directory_all(dict_oss)
	_ = os.make_directory_all(rules_dir)
	_ = os.make_directory_all(sym_dir)
	_ = os.make_directory_all(sk_dir)
	_ = os.make_directory_all(pre_dir)

	write_rel :: proc(dir, name, content: string) -> bool {
		p, _ := filepath.join({dir, name}, context.allocator)
		defer delete(p)
		return os.write_entire_file(p, transmute([]u8)content) == nil
	}

	testing.expect(t, write_rel(dict_oss, "id.def", "0 BOS/EOS,*,*,*,*,*,*\n1 名詞,一般,*,*,*,*,*\n2 助詞,格助詞,*,*,*,*,*\n"))
	testing.expect(t, write_rel(dict_oss, "connection_single_column.txt", "3\n0\n10\n20\n30\n40\n50\n60\n70\n80\n"))
	testing.expect(t, write_rel(rules_dir, "segmenter.def", "* * true\n"))
	testing.expect(t, write_rel(rules_dir, "boundary.def", "PREFIX 名詞,一般 0\nSUFFIX 名詞,一般 0\n"))
	testing.expect(t, write_rel(rules_dir, "pos_matcher_rule.def", "UNKNOWN 名詞,一般\n"))
	testing.expect(t, write_rel(sym_dir, "symbol.tsv", "POS\tCHAR\tReading\n記号\t★\tほし\n"))
	testing.expect(t, write_rel(sk_dir, "single_kanji.tsv", "あい\t愛\n"))
	testing.expect(t, write_rel(pre_dir, "romanji-hiragana.tsv", "a\tあ\n"))

	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	hira := [5]string{"あ", "い", "う", "え", "お"}
	for i in 0 ..< 70 {
		a := hira[i / 25]
		b := hira[(i / 5) % 5]
		c := hira[i % 5]
		fmt.sbprintf(&sb, "ああああああああああああああああ%s%s%s\t1\t1\t%d\t試験語彙%03d\n", a, b, c, 1000 + i * 250, i)
	}
	strings.write_string(&sb, "か\t1\t2\t17500\t高値語\n")
	strings.write_string(&sb, "か\t1\t1\t500\tカタカナ長い文字列テストABC123\n")
	strings.write_string(&sb, "か\t1\t1\t500\tあいうえお\n")
	strings.write_string(&sb, "さ\t1\t1\t600\t共通表層\n")
	strings.write_string(&sb, "た\t1\t1\t700\t共通表層\n")
	strings.write_string(&sb, "な\t1\t1\t800\t共通表層\n")

	testing.expect(t, write_rel(dict_oss, "dictionary00.txt", strings.to_string(sb)))

	out_path, _ := filepath.join({tmp, "multi.dict"}, context.allocator)
	defer delete(out_path)
	stats, bok := build_dictionary(tmp, out_path)
	testing.expect(t, bok)
	if !bok do return
	testing.expect_value(t, stats.key_count, u32(74))
	testing.expect_value(t, stats.token_count, u32(76))
	testing.expect(t, verify_dictionary(out_path))
	testing.expect(t, check_against_source(tmp, out_path))

	f, ferr := dictfile.open(out_path)
	testing.expect_value(t, ferr, dictfile.Error.None)
	defer dictfile.close(&f)
	v := dictfile.view(&f)
	testing.expect_value(t, len(v.key_block_dir), 4) // 3 blocks + sentinel

	enc_ka, _ := dictfile.encode_key_alloc("か")
	defer delete(enc_ka)
	_, sp_ka, f_ka := dictfile.find_key_span(v, enc_ka)
	testing.expect(t, f_ka)
	testing.expect_value(t, sp_ka.count, u32(3))
	t0, ok0 := dictfile.token_at(v, sp_ka.start)
	t1, ok1 := dictfile.token_at(v, sp_ka.start + 1)
	t2, ok2 := dictfile.token_at(v, sp_ka.start + 2)
	testing.expect(t, ok0 && ok1 && ok2)
	testing.expect_value(t, t0.cost, u16(500))
	testing.expect_value(t, t1.cost, u16(500))
	testing.expect_value(t, t2.cost, u16(17500))
	testing.expect_value(t, t2.lid, u16(1))
	testing.expect_value(t, t2.rid, u16(2))
	vbuf: [256]u8
	s0, _ := dictfile.read_value(v, t0.value_idx, vbuf[:])
	testing.expect_value(t, s0, "あいうえお")
	s1, _ := dictfile.read_value(v, t1.value_idx, vbuf[:])
	testing.expect_value(t, s1, "カタカナ長い文字列テストABC123")
	s2, _ := dictfile.read_value(v, t2.value_idx, vbuf[:])
	testing.expect_value(t, s2, "高値語")

	vidx, vf := dictfile.find_value(v, transmute([]u8)string("共通表層"))
	testing.expect(t, vf)
	it := dictfile.value_tok_iter(v, vidx)
	cnt := 0
	for {
		ti, ok := dictfile.value_tok_next(&it)
		if !ok do break
		ki, kok := dictfile.key_of_token(v, ti)
		testing.expect(t, kok)
		kbuf: [256]u8
		kb, kbok := dictfile.read_key_bytes(v, ki, kbuf[:])
		testing.expect(t, kbok && len(kb) > 0)
		cnt += 1
	}
	testing.expect_value(t, cnt, 3)
}

@(test)
test_builder_checks_decoded_word_length :: proc(t: ^testing.T) {
	tmp, derr := os.make_directory_temp("", "konbu-dict-wordlen-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	// 170 hiragana = 510 decoded UTF-8 bytes (<= 512): accepted.
	ok_hira := strings.repeat("あ", 170)
	defer delete(ok_hira)
	// 171 hiragana = 513 decoded UTF-8 bytes (> 512, even though encoded is only 171 bytes): rejected.
	over_hira := strings.repeat("あ", 171)
	defer delete(over_hira)

	{
		sdir, _ := filepath.join({tmp, "src_ok"}, context.allocator)
		defer delete(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		dp, _ := filepath.join({sdir, "data/dictionary_oss/dictionary00.txt"}, context.allocator)
		defer delete(dp)
		line := fmt.aprintf("%s\t1\t1\t500\t%s\n", ok_hira, ok_hira)
		defer delete(line)
		_ = os.write_entire_file(dp, transmute([]u8)line)
		out_p, _ := filepath.join({tmp, "ok.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, ok, "510-byte decoded key/value must be accepted")
		if ok {
			testing.expect(t, verify_dictionary(out_p))
		}
	}
	{
		sdir, _ := filepath.join({tmp, "src_over_key"}, context.allocator)
		defer delete(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		dp, _ := filepath.join({sdir, "data/dictionary_oss/dictionary00.txt"}, context.allocator)
		defer delete(dp)
		line := fmt.aprintf("%s\t1\t1\t500\t亜\n", over_hira)
		defer delete(line)
		_ = os.write_entire_file(dp, transmute([]u8)line)
		out_p, _ := filepath.join({tmp, "over_key.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, !ok, "513-byte decoded key must be rejected by build_dictionary")
	}
	{
		sdir, _ := filepath.join({tmp, "src_over_val"}, context.allocator)
		defer delete(sdir)
		testing.expect(t, copy_synth_dict_src("tests/data/src", sdir))
		dp, _ := filepath.join({sdir, "data/dictionary_oss/dictionary00.txt"}, context.allocator)
		defer delete(dp)
		line := fmt.aprintf("あ\t1\t1\t500\t%s\n", over_hira)
		defer delete(line)
		_ = os.write_entire_file(dp, transmute([]u8)line)
		out_p, _ := filepath.join({tmp, "over_val.dict"}, context.allocator)
		defer delete(out_p)
		_, ok := build_dictionary(sdir, out_p)
		testing.expect(t, !ok, "513-byte decoded value must be rejected by build_dictionary")
	}
}

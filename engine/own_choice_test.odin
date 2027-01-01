#+test
package engine

import "base:runtime"
import "core:encoding/endian"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "konbu:core/choice"

// ---------------------------------------------------------------------------
// 1. SipHash-2-4 against all 64 official Aumasson & Bernstein (2012) vectors
// ---------------------------------------------------------------------------

@(test)
test_choice_siphash_2_4_official_vectors :: proc(t: ^testing.T) {
	key: [CHOICE_KEY_BYTES]u8
	for i in 0 ..< CHOICE_KEY_BYTES {
		key[i] = u8(i)
	}
	expected := [64]u64{
		0x726fdb47dd0e0e31, 0x74f839c593dc67fd, 0x0d6c8009d9a94f5a, 0x85676696d7fb7e2d,
		0xcf2794e0277187b7, 0x18765564cd99a68d, 0xcbc9466e58fee3ce, 0xab0200f58b01d137,
		0x93f5f5799a932462, 0x9e0082df0ba9e4b0, 0x7a5dbbc594ddb9f3, 0xf4b32f46226bada7,
		0x751e8fbc860ee5fb, 0x14ea5627c0843d90, 0xf723ca908e7af2ee, 0xa129ca6149be45e5,
		0x3f2acc7f57c29bdb, 0x699ae9f52cbe4794, 0x4bc1b3f0968dd39c, 0xbb6dc91da77961bd,
		0xbed65cf21aa2ee98, 0xd0f2cbb02e3b67c7, 0x93536795e3a33e88, 0xa80c038ccd5ccec8,
		0xb8ad50c6f649af94, 0xbce192de8a85b8ea, 0x17d835b85bbb15f3, 0x2f2e6163076bcfad,
		0xde4daaaca71dc9a5, 0xa6a2506687956571, 0xad87a3535c49ef28, 0x32d892fad841c342,
		0x7127512f72f27cce, 0xa7f32346f95978e3, 0x12e0b01abb051238, 0x15e034d40fa197ae,
		0x314dffbe0815a3b4, 0x027990f029623981, 0xcadcd4e59ef40c4d, 0x9abfd8766a33735c,
		0x0e3ea96b5304a7d0, 0xad0c42d6fc585992, 0x187306c89bc215a9, 0xd4a60abcf3792b95,
		0xf935451de4f21df2, 0xa9538f0419755787, 0xdb9acddff56ca510, 0xd06c98cd5c0975eb,
		0xe612a3cb9ecba951, 0xc766e62cfcadaf96, 0xee64435a9752fe72, 0xa192d576b245165a,
		0x0a8787bf8ecb74b2, 0x81b3e73d20b49b6f, 0x7fa8220ba3b2ecea, 0x245731c13ca42499,
		0xb78dbfaf3a8d83bd, 0xea1ad565322a1a0b, 0x60e61c23a3795013, 0x6606d7e446282b93,
		0x6ca4ecb15c5f91e1, 0x9f626da15c9625f3, 0xe51b38608ef25f57, 0x958a324ceb064572,
	}
	msg: [64]u8
	for i in 0 ..< 64 {
		msg[i] = u8(i)
	}
	for n in 0 ..< 64 {
		got := siphash_2_4(key, msg[:n])
		testing.expectf(t, got == expected[n], "SipHash-2-4 len=%d: got 0x%016x want 0x%016x", n, got, expected[n])
	}
}

// ---------------------------------------------------------------------------
// 2. choice_reduce: full §3 table + random UTF-8 property tests
// ---------------------------------------------------------------------------

@(test)
test_choice_reduce_table_and_random :: proc(t: ^testing.T) {
	Case :: struct {
		reading: string,
		surface: string,
		want_r:  string,
		want_s:  string,
	}
	cases := [?]Case{
		// §3 table
		{"はしを", "橋を", "はし", "橋"},
		{"はしで", "橋で", "はし", "橋"},
		{"はしには", "橋には", "はし", "橋"},
		{"はしで", "はしで", "はし", "はし"},
		{"かいて", "書いて", "か", "書"},
		{"かく", "書く", "か", "書"},
		{"かいて", "かいて", "かいて", "かいて"},
		{"おわった", "終わった", "お", "終"},
		{"おわった", "終った", "おわ", "終"},
		{"けいししている", "軽視している", "けいし", "軽視"},
		{"ともだち", "友達", "ともだち", "友達"},
		{"ともだち", "友だち", "とも", "友"},
		{"こども", "子供", "こども", "子供"},
		{"こども", "子ども", "こ", "子"},
		{"みつける", "見つける", "み", "見"},
		{"みつける", "見付ける", "みつ", "見付"},
		{"きがついて", "気がついて", "きがついて", "気がついて"},
		{"きがついて", "気が付いて", "きがつ", "気が付"},
		{"まってください", "待ってください", "ま", "待"},
		{"まってください", "待って下さい", "まってくだ", "待って下"},
		{"おさけ", "お酒", "さけ", "酒"},
		// §3 prefix & particle-tail exceptions
		{"おと", "おと", "おと", "おと"},
		{"ごま", "ごま", "ごま", "ごま"},
		{"いそがない", "急がない", "いそがない", "急がない"},
		{"あがった", "上がった", "あがった", "上がった"},
		{"はしです", "橋です", "はしです", "橋です"},
	}
	for c in cases {
		r, s := choice_reduce(c.reading, c.surface)
		testing.expectf(t, r == c.want_r && s == c.want_s, "reduce(%q,%q) = (%q,%q), want (%q,%q)", c.reading, c.surface, r, s, c.want_r, c.want_s)
		// Pure function check: identical on repeat call.
		r2, s2 := choice_reduce(c.reading, c.surface)
		testing.expect(t, r == r2 && s == s2)
	}

	// はしを and はしで share the exact same fingerprint.
	key := [CHOICE_KEY_BYTES]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	testing.expect_value(t, choice_fingerprint(key, "はしを", "橋を"), choice_fingerprint(key, "はしで", "橋で"))
	testing.expect_value(t, choice_fingerprint(key, "はしを", "橋を"), choice_fingerprint(key, "はし", "橋"))

	// Randomized valid UTF-8 strings: pure, non-empty, valid UTF-8.
	pool := [?]string{"あ", "い", "う", "お", "ご", "は", "し", "を", "で", "が", "の", "から", "まで", "橋", "箸", "見", "付", "ー", "々", "カ"}
	rng: u64 = 0x5eed_cafe_1234_5678
	next_rng :: proc(s: ^u64) -> u64 {
		s^ = s^ * 6364136223846793005 + 1442695040888963407
		return s^ >> 33
	}
	rbuf: [256]u8
	sbuf: [256]u8
	for _ in 0 ..< 400 {
		rn := int(next_rng(&rng) % 6) + 1
		sn := int(next_rng(&rng) % 6) + 1
		rpos, spos := 0, 0
		for _ in 0 ..< rn {
			tok := pool[int(next_rng(&rng) % u64(len(pool)))]
			if rpos + len(tok) <= len(rbuf) {
				copy(rbuf[rpos:], tok)
				rpos += len(tok)
			}
		}
		for _ in 0 ..< sn {
			tok := pool[int(next_rng(&rng) % u64(len(pool)))]
			if spos + len(tok) <= len(sbuf) {
				copy(sbuf[spos:], tok)
				spos += len(tok)
			}
		}
		r_in := string(rbuf[:rpos])
		s_in := string(sbuf[:spos])
		r1, s1 := choice_reduce(r_in, s_in)
		r2, s2 := choice_reduce(r_in, s_in)
		testing.expect(t, r1 == r2 && s1 == s2, "choice_reduce must be pure")
		testing.expect(t, len(r1) > 0 && len(s1) > 0, "choice_reduce must never return empty")
		testing.expect(t, utf8.valid_string(r1) && utf8.valid_string(s1), "choice_reduce must return valid UTF-8")
	}
}

// ---------------------------------------------------------------------------
// 3. Memory/disk size bounds (L2), KOC1 serialization, eviction & MAX_CLOCK
// ---------------------------------------------------------------------------

@(test)
test_choice_size_bounds_format_eviction_and_clock :: proc(t: ^testing.T) {
	// L2 & §5 size bounds.
	testing.expect_value(t, size_of(Choice_Note), 48)
	testing.expect(t, size_of(Choice_Record) <= CHOICE_MAX_FILE_BYTES, "Choice_Record <= 24,600 B")
	mem_64 := size_of(Choice_Record) + CHOICE_QUEUE_CAP * size_of(Choice_Note) + 64 * 3 * CHOICE_SESSION_NOTES * size_of(Choice_Note)
	mem_64_ex := mem_64 + size_of(Choice_Record)
	testing.expectf(t, mem_64 <= 99864, "64-session memory %d > 99864", mem_64)
	testing.expectf(t, mem_64_ex <= 124464 && mem_64_ex < 131072, "64-session + exchange %d >= 128 KiB", mem_64_ex)

	key := [CHOICE_KEY_BYTES]u8{0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x01}

	// Build a record with 5 entries.
	rec: Choice_Record
	for i in u64(1) ..= 5 {
		choice_record_apply(&rec, Choice_Note{chosen = i * 1000 + 7})
	}
	testing.expect_value(t, rec.count, u32(5))
	testing.expect_value(t, rec.clock, u32(5))

	buf := make([]u8, CHOICE_MAX_FILE_BYTES)
	defer delete(buf)
	n_bytes, enc_ok := choice_record_encode(&rec, key, buf)
	testing.expect(t, enc_ok)
	testing.expect_value(t, n_bytes, CHOICE_HEADER_BYTES + 5 * CHOICE_ENTRY_BYTES)

	// Exact roundtrip.
	dec: Choice_Record
	testing.expect(t, choice_record_decode(buf[:n_bytes], key, &dec), "valid decode")
	testing.expect_value(t, dec.count, rec.count)
	testing.expect_value(t, dec.clock, rec.clock)
	for i in 0 ..< int(rec.count) {
		testing.expect_value(t, dec.fps[i], rec.fps[i])
		testing.expect_value(t, dec.metas[i], rec.metas[i])
	}

	// Wrong key -> rejected.
	bad_key := key
	bad_key[0] ~= 0x01
	testing.expect(t, !choice_record_decode(buf[:n_bytes], bad_key, &dec), "wrong key rejected")

	// Every truncated length -> rejected.
	for trunc in 0 ..< n_bytes {
		testing.expectf(t, !choice_record_decode(buf[:trunc], key, &dec), "truncated len=%d must fail", trunc)
	}

	// Every header byte flipped -> rejected.
	mut := make([]u8, n_bytes)
	defer delete(mut)
	for b in 0 ..< CHOICE_HEADER_BYTES {
		copy(mut, buf[:n_bytes])
		mut[b] ~= 0x5A
		testing.expectf(t, !choice_record_decode(mut, key, &dec), "flipped header byte %d must fail", b)
	}

	// Corrupt structural fields with recomputed valid MAC tag -> still rejected by decoder validation.
	retag :: proc(data: []u8, k: [CHOICE_KEY_BYTES]u8) {
		// Recompute tag over header[0:16] + body[24:]
		tmp := make([]u8, 16 + len(data) - CHOICE_HEADER_BYTES)
		defer delete(tmp)
		copy(tmp[0:16], data[0:16])
		copy(tmp[16:], data[CHOICE_HEADER_BYTES:])
		tag := siphash_2_4(k, tmp)
		endian.unchecked_put_u64le(data[16:24], tag)
	}

	// Unsorted fps (swap entry 0 and entry 1).
	copy(mut, buf[:n_bytes])
	for k in 0 ..< CHOICE_ENTRY_BYTES {
		mut[CHOICE_HEADER_BYTES + k], mut[CHOICE_HEADER_BYTES + CHOICE_ENTRY_BYTES + k] =
			mut[CHOICE_HEADER_BYTES + CHOICE_ENTRY_BYTES + k], mut[CHOICE_HEADER_BYTES + k]
	}
	retag(mut, key)
	testing.expect(t, !choice_record_decode(mut, key, &dec), "unsorted fps rejected")

	// Bad weight = 0 and weight = 17.
	for bad_w in ([2]u32{0, 17}) {
		copy(mut, buf[:n_bytes])
		endian.unchecked_put_u32le(mut[CHOICE_HEADER_BYTES + 8 : CHOICE_HEADER_BYTES + 12], bad_w)
		retag(mut, key)
		testing.expectf(t, !choice_record_decode(mut, key, &dec), "bad weight %d rejected", bad_w)
	}

	// Clock > MAX_CLOCK.
	copy(mut, buf[:n_bytes])
	endian.unchecked_put_u32le(mut[12:16], choice.MAX_CLOCK + 1)
	retag(mut, key)
	testing.expect(t, !choice_record_decode(mut, key, &dec), "clock > MAX_CLOCK rejected")

	// Stamp > clock >> 4.
	copy(mut, buf[:n_bytes])
	bad_meta := choice.pack_meta(4, 1) // clock is 5, so clock >> 4 == 0, stamp 1 > 0
	endian.unchecked_put_u32le(mut[CHOICE_HEADER_BYTES + 8 : CHOICE_HEADER_BYTES + 12], bad_meta)
	retag(mut, key)
	testing.expect(t, !choice_record_decode(mut, key, &dec), "stamp > clock>>4 rejected")

	// Full record (2,048 entries) + deterministic eviction order (aged_weight, stamp, fp).
	full_rec: Choice_Record
	for i in u32(0) ..< choice.MAX_ENTRIES {
		// Insert with distinct fps; make fp=100 have weight 4 at stamp 0, fp=200 weight 4 at stamp 0, others weight 8.
		fp := u64(i + 1) * 100
		choice_record_apply(&full_rec, Choice_Note{chosen = fp})
		if i >= 2 {
			choice_record_apply(&full_rec, Choice_Note{chosen = fp})
		}
	}
	testing.expect_value(t, full_rec.count, choice.MAX_ENTRIES)
	// Insert a brand-new fp=999_999_999 -> must evict fp=100 (same lowest aged_weight & stamp as fp=200, lower fp).
	choice_record_apply(&full_rec, Choice_Note{chosen = 999_999_999})
	testing.expect_value(t, full_rec.count, choice.MAX_ENTRIES)
	testing.expect_value(t, choice_record_weight(&full_rec, 100), u32(0))
	testing.expect(t, choice_record_weight(&full_rec, 200) > 0)
	testing.expect_value(t, choice_record_weight(&full_rec, 999_999_999), u32(4))

	// Encode/decode full 2,048-entry record -> exact max size 24,600 B.
	fn_bytes, fenc_ok := choice_record_encode(&full_rec, key, buf)
	testing.expect(t, fenc_ok)
	testing.expect_value(t, fn_bytes, CHOICE_MAX_FILE_BYTES)
	testing.expect(t, choice_record_decode(buf[:fn_bytes], key, &dec))
	testing.expect_value(t, dec.count, choice.MAX_ENTRIES)

	// Clock at and above MAX_CLOCK saturates cleanly and pack/unpack remains exact.
	clk_rec: Choice_Record
	clk_rec.clock = choice.MAX_CLOCK - 1
	choice_record_apply(&clk_rec, Choice_Note{chosen = 42})
	testing.expect_value(t, clk_rec.clock, choice.MAX_CLOCK)
	choice_record_apply(&clk_rec, Choice_Note{chosen = 43})
	testing.expect_value(t, clk_rec.clock, choice.MAX_CLOCK)
	idx43, ok43 := choice_record_find(&clk_rec, 43)
	testing.expect(t, ok43)
	testing.expect_value(t, choice.unpack_weight(clk_rec.metas[idx43]), u32(4))
	testing.expect_value(t, choice.unpack_stamp(clk_rec.metas[idx43]), choice.clock_stamp(choice.MAX_CLOCK))
}

// ---------------------------------------------------------------------------
// 4. Kinds (§1), lookup budget (>64), decided_mixed, B!=0, generated, 29 cands, ties
// ---------------------------------------------------------------------------

@(test)
test_choice_kinds_budget_and_model_pick_edges :: proc(t: ^testing.T) {
	// Every example of §1 + ー (kana) + 々 (not kana) + both directions of ください/下さい + name one side only.
	testing.expect_value(t, choice_classify_pair("高橋", "髙橋", true, true), choice.KIND_NAME)
	testing.expect_value(t, choice_classify_pair("高橋", "髙橋", true, false), choice.KIND_OTHER)
	testing.expect_value(t, choice_classify_pair("高橋", "髙橋", false, true), choice.KIND_OTHER)
	testing.expect_value(t, choice_classify_pair("出来る", "できる", false, false), choice.KIND_FEWER_KANJI)
	testing.expect_value(t, choice_classify_pair("子供", "子ども", false, false), choice.KIND_FEWER_KANJI)
	testing.expect_value(t, choice_classify_pair("下さい", "ください", false, false), choice.KIND_FEWER_KANJI)
	testing.expect_value(t, choice_classify_pair("ください", "下さい", false, false), choice.KIND_MORE_KANJI)
	testing.expect_value(t, choice_classify_pair("体", "身体", false, false), choice.KIND_MORE_KANJI)
	testing.expect_value(t, choice_classify_pair("橋", "箸", false, false), choice.KIND_OTHER)
	testing.expect_value(t, choice_classify_pair("影", "陰", false, false), choice.KIND_OTHER)
	testing.expect_value(t, choice_classify_pair("止める", "停める", false, false), choice.KIND_OTHER)
	// ー is kana -> K("コーヒー") == [] == K("こーひー") -> fewer_kanji (empty subseq empty).
	testing.expect_value(t, choice_classify_pair("コーヒー", "こーひー", false, false), choice.KIND_FEWER_KANJI)
	// 々 is NOT kana -> K("人々") = [人, 々], K("人びと") = [人] -> fewer_kanji; K("人びと") vs K("人々") -> more_kanji; K("人々") vs K("人人") = [人, 人] -> other!
	testing.expect_value(t, choice_classify_pair("人々", "人びと", false, false), choice.KIND_FEWER_KANJI)
	testing.expect_value(t, choice_classify_pair("人びと", "人々", false, false), choice.KIND_MORE_KANJI)
	testing.expect_value(t, choice_classify_pair("人々", "人人", false, false), choice.KIND_OTHER)

	// Build a minimal session with a choice store for direct own_choice_pick unit verification.
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 900},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1000},
		{key = "たかはし", value = "高橋", lid = 4, rid = 4, cost = 800},
		{key = "たかはし", value = "髙橋", lid = 4, rid = 4, cost = 900},
	}
	rom_base := STANDARD_TEST_ROMAJI
	rom := make([dynamic]Sess_Mock_Romaji, 0, len(rom_base) + 1)
	defer delete(rom)
	append(&rom, ..rom_base[:])
	append(&rom, Sess_Mock_Romaji{"ryo", "りょ", ""})
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	store: Choice_Store
	choice_store_init(&store, context.allocator, enabled = true)
	defer choice_store_destroy(&store)
	store.key = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	store.has_key = true

	s, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&s)
	session_set_choice_store(&s, &store)

	// Helper to set up synthetic scored_cands on `s` (seg.surface slices c.surface per Candidate_Output contract).
	make_cand :: proc(reading, surf: string, start, end: u16, cost: i32, pn: bool) -> Candidate_Output {
		full := strings.clone(surf)
		segs := make([]Segment_Output, 1)
		segs[0] = Segment_Output{
			start           = start,
			end             = end,
			reading         = strings.clone(reading),
			surface         = full,
			has_proper_noun = pn,
		}
		return Candidate_Output{
			surface = full,
			cost    = cost,
			segs    = segs,
		}
	}

	// Subtest A: B not at index 0, generated candidate never qualifies, inadmissible (decided_mixed) never qualifies,
	//            replaces_name on B uses mix_plain on BOTH sides, ties pick higher gain -> lower gap -> lower idx.
	s.comp.gen = 1
	s.scored_cands_gen = 1
	s.scored_has_context = false

	// Record habit for 箸 (w=4) and 端 (w=4, lower gap loses to higher gain; tie breaks on lower gap).
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "箸")})
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "端")})
	// Generated candidate "端" if marked generated must NOT qualify, while normal "箸" DOES.
	c0 := make_cand("はし", "橋", 0, 2, 800, false)
	c1 := make_cand("はし", "端", 0, 2, 850, false) // generated = true -> excluded
	c2 := make_cand("はし", "箸", 0, 2, 900, false) // admissible_now = false -> excluded
	c3 := make_cand("はし", "箸", 0, 2, 900, false) // admissible_now = true -> wins!
	append(&s.scored_cands, Scored_Candidate{cand = c1, score = 10000, mix_plain = 10000, lp500 = 1000, generated = true, admissible_now = true})
	append(&s.scored_cands, Scored_Candidate{cand = c0, score = 9500, mix_plain = 9500, lp500 = 950, generated = false, admissible_now = true}) // B is at index 1!
	append(&s.scored_cands, Scored_Candidate{cand = c2, score = 9000, mix_plain = 9000, lp500 = 900, generated = false, admissible_now = false})
	append(&s.scored_cands, Scored_Candidate{cand = c3, score = 8800, mix_plain = 8800, lp500 = 880, generated = false, admissible_now = true})
	s.pending_model_cand = clone_candidate_output(c0, s.allocator) or_else {}
	s.has_pending_model = true

	picked := own_choice_pick(&s)
	testing.expect_value(t, picked.surface, "箸")

	// Subtest B: replaces_name on B — B has name margin subtracted from score (score != mix_plain),
	//            X is also proper noun: gap MUST use mix_plain(B) - mix_plain(X) on BOTH sides!
	clear_scored_cands(&s)
	free_candidate_output(&s.pending_model_cand, s.allocator)
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "たかはし", "髙橋")})
	// Suppose score(B) - score(X) = 35000 (7 nats > 6 nats) ONLY because B had a 10000 name margin,
	// while mix_plain(B) - mix_plain(X) = 25000 (5 nats <= 6 nats) and shift = (2000+800)-(1500+900) = 400 <= 2000! Must WIN!
	b_name := make_cand("たかはし", "高橋", 0, 4, 800, true)
	x_name := make_cand("たかはし", "髙橋", 0, 4, 900, true)
	append(&s.scored_cands, Scored_Candidate{cand = b_name, score = 50000, mix_plain = 40000, lp500 = 2000, admissible_now = true})
	append(&s.scored_cands, Scored_Candidate{cand = x_name, score = 15000, mix_plain = 15000, lp500 = 1500, admissible_now = true})
	s.scored_cands_gen = 1
	s.pending_model_cand = clone_candidate_output(b_name, s.allocator) or_else {}
	picked_name := own_choice_pick(&s)
	testing.expect_value(t, picked_name.surface, "髙橋")

	// Subtest C: 29 candidates (16 + 5 + 8) handled cleanly; >64 lookups budget caps cleanly.
	clear_scored_cands(&s)
	free_candidate_output(&s.pending_model_cand, s.allocator)
	b29 := make_cand("はし", "橋", 0, 2, 800, false)
	append(&s.scored_cands, Scored_Candidate{cand = b29, score = 10000, mix_plain = 10000, lp500 = 1000, admissible_now = true})
	for i in 1 ..< 29 {
		surf := "箸" if i == 28 else "端"
		ci := make_cand("はし", surf, 0, 2, 850, false)
		append(&s.scored_cands, Scored_Candidate{cand = ci, score = 9500 - i64(i * 10), mix_plain = 9500 - i64(i * 10), lp500 = 950, admissible_now = true})
	}
	// Make 箸 have weight 8 > 端 weight 4 -> index 28 must win!
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "箸")})
	s.scored_cands_gen = 1
	s.pending_model_cand = clone_candidate_output(b29, s.allocator) or_else {}
	picked29 := own_choice_pick(&s)
	testing.expect_value(t, picked29.surface, "箸")

	// Direct Lookup_Budget > 64 lookups test: stops at 64, deduplicates repeated keys.
	lb := Lookup_Budget{store = &store}
	for _ in 0 ..< 100 {
		// Repeated key counts only once!
		_, ok := lookup_budget_get(&lb, "はし", "橋")
		testing.expect(t, ok)
	}
	testing.expect_value(t, lb.count, 1)
	testing.expect(t, !lb.exceeded)
	// Insert 70 distinct surfaces -> first 63 succeed (total 64), 64th exceeds!
	ok_count := 0
	for i in 0 ..< 70 {
		b: [16]u8
		b[0] = 'x'
		b[1] = u8('a' + (i / 26))
		b[2] = u8('a' + (i % 26))
		if _, ok := lookup_budget_get(&lb, "てすと", string(b[:3])); ok {
			ok_count += 1
		}
	}
	testing.expect_value(t, ok_count, CHOICE_MAX_LOOKUPS - 1)
	testing.expect(t, lb.exceeded)

	// Subtest D: 2-word differing span classification (e.g. "橋を" vs "箸を" or multi-seg "見つける" vs "見付ける").
	b2_segs := [2]Segment_Output{
		{start = 0, end = 2, reading = "はし", surface = "橋"},
		{start = 2, end = 3, reading = "を", surface = "を"},
	}
	x2_segs := [2]Segment_Output{
		{start = 0, end = 2, reading = "はし", surface = "箸"},
		{start = 2, end = 3, reading = "を", surface = "を"},
	}
	spans_out: [8]Diff_Span
	sp_n, sp_ok := find_diff_spans(b2_segs[:], x2_segs[:], spans_out[:])
	testing.expect(t, sp_ok && sp_n == 1)
	k2, _, k2_ok := classify_spans(b2_segs[:], x2_segs[:], spans_out[:sp_n])
	testing.expect(t, k2_ok && k2 == choice.KIND_OTHER)
}

// ---------------------------------------------------------------------------
// 5. No-model ranking (§1), はし/箸/端, はしでごはんをたべる, determinism, live==classic, Kana==Romaji
// ---------------------------------------------------------------------------

@(test)
test_choice_nomodel_hashi_and_modes_parity :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1100},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1400},
		{key = "かわ", value = "川", lid = 3, rid = 3, cost = 800},
		{key = "かわ", value = "皮", lid = 3, rid = 3, cost = 1100},
		{key = "およぐ", value = "泳ぐ", lid = 6, rid = 6, cost = 700},
		{key = "いし", value = "医師", lid = 3, rid = 3, cost = 800},
		{key = "いし", value = "石", lid = 3, rid = 3, cost = 1100},
		{key = "の", value = "の", lid = 5, rid = 5, cost = 400},
		{key = "しんさつ", value = "診察", lid = 3, rid = 3, cost = 700},
		{key = "うける", value = "受ける", lid = 6, rid = 6, cost = 700},
		{key = "かてい", value = "家庭", lid = 3, rid = 3, cost = 800},
		{key = "かてい", value = "過程", lid = 3, rid = 3, cost = 1100},
		{key = "りょうり", value = "料理", lid = 3, rid = 3, cost = 700},
		{key = "つくる", value = "作る", lid = 6, rid = 6, cost = 700},
		{key = "で", value = "で", lid = 5, rid = 5, cost = 400},
		{key = "ごはん", value = "ご飯", lid = 3, rid = 3, cost = 700},
		{key = "を", value = "を", lid = 5, rid = 5, cost = 400},
		{key = "たべる", value = "食べる", lid = 6, rid = 6, cost = 700},
		{key = "たかはし", value = "高橋", lid = 4, rid = 4, cost = 800},
		{key = "たかはし", value = "髙橋", lid = 4, rid = 4, cost = 1200},
		{key = "さん", value = "さん", lid = 7, rid = 7, cost = 400},
		{key = "こども", value = "子供", lid = 3, rid = 3, cost = 800},
		{key = "こども", value = "子ども", lid = 3, rid = 3, cost = 1200},
		{key = "が", value = "が", lid = 5, rid = 5, cost = 400},
		{key = "いる", value = "いる", lid = 6, rid = 6, cost = 500},
	}
	rom_base := STANDARD_TEST_ROMAJI
	rom := make([dynamic]Sess_Mock_Romaji, 0, len(rom_base) + 1)
	defer delete(rom)
	append(&rom, ..rom_base[:])
	append(&rom, Sess_Mock_Romaji{"ryo", "りょ", ""})
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	store: Choice_Store
	choice_store_init(&store, context.allocator, enabled = true)
	defer choice_store_destroy(&store)
	store.key = {5, 4, 3, 2, 1, 0, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0}
	store.has_key = true

	type_and_read :: proc(eng: ^Engine, st: ^Choice_Store, live: bool, kana_input: bool, text: string) -> string {
		s, serr := session_init(eng, live = live, model_off = true)
		if serr != .None do return ""
		defer session_destroy(&s)
		session_set_choice_store(&s, st)
		last_out: Step_Output
		if kana_input {
			for r in text {
				last_out, _ = session_key(&s, Key{kind = .Char, r = r, jis_kana = true})
			}
		} else {
			for r in text {
				last_out, _ = session_key(&s, Key{kind = .Char, r = r})
			}
		}
		if !live {
			last_out, _ = session_key(&s, Key{kind = .Space})
		}
		return strings.clone(last_out.marked)
	}

	// 1. はし alone with each of 橋 / 箸 / 端 as habit.
	for habit in ([3]string{"橋", "箸", "端"}) {
		store.record = {}
		choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", habit)})
		got_live := type_and_read(&eng, &store, true, false, "hashi")
		defer delete(got_live)
		got_live2 := type_and_read(&eng, &store, true, false, "hashi")
		defer delete(got_live2)
		got_classic := type_and_read(&eng, &store, false, false, "hashi")
		defer delete(got_classic)
		got_kana := type_and_read(&eng, &store, true, true, "はし")
		defer delete(got_kana)
		testing.expect_value(t, got_live, habit)
		testing.expect_value(t, got_live, got_live2) // determinism
		testing.expect_value(t, got_live, got_classic) // live == classic
		testing.expect_value(t, got_live, got_kana) // Kana == Romaji
	}

	// 2. Without model, multi-segment sentences key-by-key in LIVE mode and LIVE == CLASSIC (REVIEW H1):
	//    Other words must NEVER carry over from the 1-segment prefix via keep_surface into the sentence!
	Other_Sent_Case :: struct {
		habit_r:  string,
		habit_s:  string,
		count:    int,
		kana:     string,
		romaji:   string,
		expected: string,
	}
	other_cases := [?]Other_Sent_Case{
		{"はし", "箸", 100, "はしでごはんをたべる", "hashidegohanwotaberu", "橋でご飯を食べる"},
		{"かわ", "皮", 1, "かわでおよぐ", "kawadeoyogu", "川で泳ぐ"},
		{"いし", "石", 1, "いしのしんさつをうける", "ishinoshinsatsuwoukeru", "医師の診察を受ける"},
		{"かてい", "過程", 1, "かていでりょうりをつくる", "kateideryouriwotsukuru", "家庭で料理を作る"},
	}
	for tc in other_cases {
		store.record = {}
		for _ in 0 ..< tc.count {
			choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, tc.habit_r, tc.habit_s)})
		}
		got_live_kana := type_and_read(&eng, &store, true, true, tc.kana)
		defer delete(got_live_kana)
		got_live_rom := type_and_read(&eng, &store, true, false, tc.romaji)
		defer delete(got_live_rom)
		got_classic := type_and_read(&eng, &store, false, true, tc.kana)
		defer delete(got_classic)
		testing.expect_value(t, got_live_kana, tc.expected)
		testing.expect_value(t, got_live_rom, tc.expected)
		testing.expect_value(t, got_classic, tc.expected)
		testing.expect_value(t, got_live_kana, got_classic) // live == classic
	}

	//    - spelling (子ども) DOES win in a multi-segment sentence in both live and classic ("こどもがいる" -> "子どもがいる").
	store.record = {}
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "こども", "子ども")})
	got_spell_live := type_and_read(&eng, &store, true, true, "こどもがいる")
	defer delete(got_spell_live)
	got_spell_classic := type_and_read(&eng, &store, false, true, "こどもがいる")
	defer delete(got_spell_classic)
	testing.expect_value(t, got_spell_live, "子どもがいる")
	testing.expect_value(t, got_spell_classic, "子どもがいる")
	testing.expect_value(t, got_spell_live, got_spell_classic)

	//    - name (髙橋) DOES win in a multi-segment sentence in both live and classic ("たかはしさん" -> "髙橋さん").
	store.record = {}
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "たかはし", "髙橋")})
	got_name_live := type_and_read(&eng, &store, true, true, "たかはしさん")
	defer delete(got_name_live)
	got_name_classic := type_and_read(&eng, &store, false, true, "たかはしさん")
	defer delete(got_name_classic)
	testing.expect_value(t, got_name_live, "髙橋さん")
	testing.expect_value(t, got_name_classic, "髙橋さん")
	testing.expect_value(t, got_name_live, got_name_classic)
}

// ---------------------------------------------------------------------------
// 6. Notes, both tables of §7, commit/undo lifecycle, secure field, queue full
// ---------------------------------------------------------------------------

@(test)
test_choice_notes_commit_undo_and_queue :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1200},
		{key = "を", value = "を", lid = 5, rid = 5, cost = 400},
		{key = "みる", value = "見る", lid = 6, rid = 6, cost = 700},
		{key = "みる", value = "観る", lid = 6, rid = 6, cost = 900},
	}
	rom_base := STANDARD_TEST_ROMAJI
	rom := make([dynamic]Sess_Mock_Romaji, 0, len(rom_base) + 1)
	defer delete(rom)
	append(&rom, ..rom_base[:])
	append(&rom, Sess_Mock_Romaji{"ryo", "りょ", ""})
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	store: Choice_Store
	choice_store_init(&store, context.allocator, enabled = true)
	defer choice_store_destroy(&store)
	store.key = {0xaa, 0xbb, 0xcc, 0xdd, 1, 2, 3, 4, 5, 6, 7, 8, 9, 0, 1, 2}
	store.has_key = true

	// Helper to type ASCII into a staged-commit session.
	type_str :: proc(s: ^Session, ascii: string) {
		for r in ascii {
			_, _ = session_key(s, Key{kind = .Char, r = r})
		}
	}

	s, serr := session_init(&eng, live = true, model_off = true, staged_commits = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&s)
	s.word_navigation = true
	session_set_choice_store(&s, &store)

	// (a) ↓ then ↑ back to proposal -> NO note!
	type_str(&s, "hashi")
	_, _ = session_key(&s, Key{kind = .Space})
	_, _ = session_key(&s, Key{kind = .Down})
	_, _ = session_key(&s, Key{kind = .Up})
	_, _ = session_key(&s, Key{kind = .Enter})
	testing.expect_value(t, s.choice.pending_batch.count, u8(0))
	session_commit_done(&s, .Confirmed)
	testing.expect_value(t, store.queue_len, u8(0))

	// (b) Digit 1 on proposal in word mode -> NO note!
	type_str(&s, "hashiwomiru")
	_, _ = session_key(&s, Key{kind = .Space, mods = {.Option}})
	_, _ = session_key(&s, Key{kind = .Char, r = '1'})
	testing.expect_value(t, s.choice.notes.count, u8(0))
	session_abort_mark(&s)
	testing.expect_value(t, s.comp.reading, u16(0))

	// (c) Pick 箸, then pick proposal 橋 again -> NO note!
	type_str(&s, "hashi")
	_, _ = session_key(&s, Key{kind = .Space})
	cands, _ := session_seg_candidates(&s)
	hashi_idx := -1
	for c, ci in cands {
		if c.surface == "箸" {
			hashi_idx = ci
			break
		}
	}
	testing.expect(t, hashi_idx > 0)
	_, _ = session_choose(&s, hashi_idx)
	testing.expect_value(t, s.choice.notes.count, u8(1))
	// Reopen and choose proposal 橋 (index 0 or find 橋).
	_, _ = session_key(&s, Key{kind = .Space})
	cands2, _ := session_seg_candidates(&s)
	bridge_idx := -1
	for c, ci in cands2 {
		if c.surface == "橋" {
			bridge_idx = ci
			break
		}
	}
	testing.expect(t, bridge_idx >= 0)
	_, _ = session_choose(&s, bridge_idx)
	testing.expect_value(t, s.choice.notes.count, u8(0))
	session_abort_mark(&s)

	// (d) Click in word mode makes ONE note (not two); Option+Left after preview makes ONE note!
	type_str(&s, "hashiwomiru")
	_, _ = session_key(&s, Key{kind = .Space, mods = {.Option}})
	wc, _ := session_seg_candidates(&s)
	w_idx := -1
	for c, ci in wc {
		if c.surface == "箸を" || c.surface == "箸" {
			w_idx = ci
			break
		}
	}
	testing.expect(t, w_idx > 0)
	_, _ = session_choose(&s, w_idx)
	testing.expect_value(t, s.choice.notes.count, u8(1))
	// Move to the `みる` column with Option+Right (split_words splits 橋を into 橋 | を | 見る).
	for s.focused_seg + 1 < len(s.display_segs) && s.display_segs[s.focused_seg].reading != "みる" {
		_, _ = session_key(&s, Key{kind = .Right, mods = {.Option}})
	}
	wc2, _ := session_seg_candidates(&s)
	miru_idx := -1
	for c, ci in wc2 {
		if c.surface == "観る" {
			miru_idx = ci
			break
		}
	}
	testing.expect(t, miru_idx > 0)
	for _ in 0 ..< miru_idx {
		_, _ = session_key(&s, Key{kind = .Down})
	}
	_, _ = session_key(&s, Key{kind = .Left, mods = {.Option}})
	testing.expect_value(t, s.choice.notes.count, u8(2))
	// Escape in .Choose closes list and keeps notes; Escape in .Edit (raw kana) drops notes!
	_, _ = session_key(&s, Key{kind = .Escape})
	testing.expect_value(t, s.choice.notes.count, u8(2))
	_, _ = session_key(&s, Key{kind = .Escape})
	testing.expect_value(t, s.choice.notes.count, u8(0))
	session_abort_mark(&s)

	// (e) Commit .Failed -> retry -> .Confirmed -> held_batch; Undo restored discards held_batch!
	type_str(&s, "hashi")
	_, _ = session_key(&s, Key{kind = .Space})
	cands3, _ := session_seg_candidates(&s)
	idx3 := -1
	for c, ci in cands3 {
		if c.surface == "箸" {
			idx3 = ci
			break
		}
	}
	testing.expect(t, idx3 > 0)
	_, _ = session_choose(&s, idx3)
	_, _ = session_key(&s, Key{kind = .Enter})
	testing.expect_value(t, s.choice.pending_batch.count, u8(1))
	// Failed commit keeps pending_batch untouched!
	session_commit_done(&s, .Failed)
	testing.expect_value(t, s.choice.pending_batch.count, u8(1))
	testing.expect_value(t, s.choice.held_batch.count, u8(0))
	// Retry succeeds -> moves to held_batch (undo window open).
	session_commit_done(&s, .Confirmed)
	testing.expect_value(t, s.choice.pending_batch.count, u8(0))
	testing.expect_value(t, s.choice.held_batch.count, u8(1))
	testing.expect_value(t, store.queue_len, u8(0))
	// Undo restored -> discards held_batch!
	session_undo_begin(&s)
	_, _ = session_undo_done(&s, true)
	testing.expect_value(t, s.choice.held_batch.count, u8(0))
	testing.expect_value(t, store.queue_len, u8(0))
	session_abort_mark(&s)

	// (f) Commit .Confirmed -> Undo refused / Still_Unknown drops held_batch via own_choice_drop_held!
	type_str(&s, "hashi")
	_, _ = session_key(&s, Key{kind = .Space})
	cands4, _ := session_seg_candidates(&s)
	idx4 := -1
	for c, ci in cands4 {
		if c.surface == "箸" {
			idx4 = ci
			break
		}
	}
	_, _ = session_choose(&s, idx4)
	_, _ = session_key(&s, Key{kind = .Enter})
	session_commit_done(&s, .Confirmed)
	testing.expect_value(t, s.choice.held_batch.count, u8(1))
	session_undo_begin(&s)
	_, _ = session_undo_done(&s, false)
	own_choice_drop_held(&s)
	testing.expect_value(t, s.choice.held_batch.count, u8(0))
	testing.expect_value(t, store.queue_len, u8(0))

	// (g) Commit .Confirmed -> Undo expired (session_clear_last_commit / own_choice_flush_held) enqueues held_batch!
	type_str(&s, "hashi")
	_, _ = session_key(&s, Key{kind = .Space})
	cands5, _ := session_seg_candidates(&s)
	idx5 := -1
	for c, ci in cands5 {
		if c.surface == "箸" {
			idx5 = ci
			break
		}
	}
	_, _ = session_choose(&s, idx5)
	_, _ = session_key(&s, Key{kind = .Enter})
	session_commit_done(&s, .Confirmed)
	testing.expect_value(t, s.choice.held_batch.count, u8(1))
	_ = own_choice_flush_held(&s)
	testing.expect_value(t, s.choice.held_batch.count, u8(0))
	testing.expect_value(t, store.queue_len, u8(1))
	testing.expect(t, choice_store_settle(&store))
	testing.expect_value(t, choice_record_weight(&store.record, choice_fingerprint(store.key, "はし", "箸")), u32(4))

	// (h) Commit .Unknown drops pending_batch.
	type_str(&s, "hashi")
	_, _ = session_key(&s, Key{kind = .Space})
	cands6, _ := session_seg_candidates(&s)
	idx6 := -1
	for c, ci in cands6 {
		if c.surface == "端" {
			idx6 = ci
			break
		}
	}
	_, _ = session_choose(&s, idx6)
	_, _ = session_key(&s, Key{kind = .Enter})
	testing.expect_value(t, s.choice.pending_batch.count, u8(1))
	session_commit_done(&s, .Unknown)
	testing.expect_value(t, s.choice.pending_batch.count, u8(0))
	testing.expect_value(t, s.choice.held_batch.count, u8(0))

	// (i) Secure field -> nothing recorded.
	session_set_secure(&s, true)
	type_str(&s, "hashi")
	testing.expect_value(t, s.choice.notes.count, u8(0))
	session_set_secure(&s, false)

	// (j) Queue full (32 capacity): oldest dropped, newest 32 kept.
	store.queue_head = 0
	store.queue_len = 0
	for i in u64(1) ..= 40 {
		choice_store_enqueue(&store, Choice_Note{chosen = i})
	}
	testing.expect_value(t, store.queue_len, u8(CHOICE_QUEUE_CAP))
	// Oldest remaining must be 9 (40 - 32 + 1).
	testing.expect_value(t, store.queue[store.queue_head].chosen, u64(9))
}

// ---------------------------------------------------------------------------
// 7. Space list & apply_word_scores (§8 + L1 10x scaling check + permutation)
// ---------------------------------------------------------------------------

@(test)
test_choice_space_list_and_word_round_l1 :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1200},
		{key = "を", value = "を", lid = 5, rid = 5, cost = 400},
		{key = "みる", value = "見る", lid = 6, rid = 6, cost = 700},
		{key = "みる", value = "観る", lid = 6, rid = 6, cost = 900},
	}
	rom_base := STANDARD_TEST_ROMAJI
	rom := make([dynamic]Sess_Mock_Romaji, 0, len(rom_base) + 1)
	defer delete(rom)
	append(&rom, ..rom_base[:])
	append(&rom, Sess_Mock_Romaji{"ryo", "りょ", ""})
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	store: Choice_Store
	choice_store_init(&store, context.allocator, enabled = true)
	defer choice_store_destroy(&store)
	store.key = {9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 9, 8, 7, 6, 5, 4}
	store.has_key = true

	// 1. Empty record: Space list and focus identical byte-for-byte to nil store.
	s_nil, serr1 := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr1, runtime.Allocator_Error.None)
	defer session_destroy(&s_nil)
	s_empty, serr2 := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr2, runtime.Allocator_Error.None)
	defer session_destroy(&s_empty)
	session_set_choice_store(&s_empty, &store)

	for ch in "hashi" {
		_, _ = session_key(&s_nil, Key{kind = .Char, r = ch})
		_, _ = session_key(&s_empty, Key{kind = .Char, r = ch})
	}
	_, _ = session_key(&s_nil, Key{kind = .Space})
	_, _ = session_key(&s_empty, Key{kind = .Space})
	c_nil, f_nil := session_seg_candidates(&s_nil)
	c_emp, f_emp := session_seg_candidates(&s_empty)
	testing.expect_value(t, f_emp, f_nil)
	testing.expect_value(t, len(c_emp), len(c_nil))
	for i in 0 ..< len(c_nil) {
		testing.expect_value(t, c_emp[i].surface, c_nil[i].surface)
	}

	// 2. With habits (箸 w=8, 端 w=4) and MODEL SCORES (design-docs/own-choices.md §8 & §11):
	//    When 箸 already won in text, Space list has 箸 at 0 with focus=0, 端 (2nd own choice) at 1, and 橋 (B) after!
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "箸")})
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "箸")})
	choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "端")})

	make_sc :: proc(reading, surf: string, start, end: u16, cost: i32) -> Candidate_Output {
		full := strings.clone(surf)
		segs := make([]Segment_Output, 1)
		segs[0] = Segment_Output{start = start, end = end, reading = strings.clone(reading), surface = full}
		return Candidate_Output{surface = full, cost = cost, segs = segs}
	}

	s_pref, serr3 := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr3, runtime.Allocator_Error.None)
	defer session_destroy(&s_pref)
	session_set_choice_store(&s_pref, &store)
	for ch in "hashi" {
		_, _ = session_key(&s_pref, Key{kind = .Char, r = ch})
	}
	// Populate scored_cands for current gen with B = 橋, X1 = 箸, X2 = 端, and apply own_choice_pick!
	clear_scored_cands(&s_pref)
	c_b := make_sc("はし", "橋", 0, 2, 800)
	c_x1 := make_sc("はし", "箸", 0, 2, 900)
	c_x2 := make_sc("はし", "端", 0, 2, 1000)
	append(&s_pref.scored_cands, Scored_Candidate{cand = c_b, score = 10000, mix_plain = 10000, lp500 = 1000, admissible_now = true})
	append(&s_pref.scored_cands, Scored_Candidate{cand = c_x1, score = 9000, mix_plain = 9000, lp500 = 900, admissible_now = true})
	append(&s_pref.scored_cands, Scored_Candidate{cand = c_x2, score = 8500, mix_plain = 8500, lp500 = 850, admissible_now = true})
	s_pref.scored_cands_gen = s_pref.comp.gen
	s_pref.scored_has_context = false
	s_pref.comp.has_result = true
	s_pref.pending_model_cand = clone_candidate_output(c_b, s_pref.allocator) or_else {}
	s_pref.has_pending_model = true
	applied_ok, applied_err := apply_pending_model_to_display(&s_pref)
	testing.expect(t, applied_ok && applied_err == .None)
	testing.expect_value(t, s_pref.display_segs[0].surface, "箸")

	_, _ = session_key(&s_pref, Key{kind = .Space})
	c_pref, f_pref := session_seg_candidates(&s_pref)
	testing.expect_value(t, f_pref, 0)
	testing.expect(t, len(c_pref) >= 3)
	testing.expect_value(t, c_pref[0].surface, "箸")
	testing.expect_value(t, c_pref[1].surface, "端")
	br_pos := -1
	for c, ci in c_pref {
		if c.surface == "橋" && br_pos < 0 do br_pos = ci
	}
	testing.expect(t, br_pos >= 2)

	// Also without model on a multi-segment sentence where 橋 is shown: Space list puts 橋 at 0, 箸 at 1, 端 at 2.
	s_nm, serr_nm := session_init(&eng, live = false, model_off = true)
	testing.expect_value(t, serr_nm, runtime.Allocator_Error.None)
	defer session_destroy(&s_nm)
	session_set_choice_store(&s_nm, &store)
	for ch in "hashiwomiru" {
		_, _ = session_key(&s_nm, Key{kind = .Char, r = ch})
	}
	_, _ = session_key(&s_nm, Key{kind = .Space}) // convert -> 橋を見る (multi-segment other word stays 橋)
	_, _ = session_key(&s_nm, Key{kind = .Space}) // open list for segment 0 (はしを)
	c_nm, f_nm := session_seg_candidates(&s_nm)
	testing.expect_value(t, f_nm, 0)
	testing.expect(t, len(c_nm) >= 3)
	testing.expect_value(t, c_nm[0].surface, "橋を")
	testing.expect_value(t, c_nm[1].surface, "箸を")
	testing.expect_value(t, c_nm[2].surface, "端を")

	// 3. REVIEW finding L1: own_choice_reorder_word_round scales lp500 diff by 10 (500/nat -> 5,000/nat).
	//    For KIND_OTHER with doc_context=true, gap limit is 1 nat = 5,000 = 500 lp500.
	//    So lp500(B) - lp500(X) = 700 (1.4 nats > 1 nat) MUST NOT put 箸 ahead of 橋!
	//    Whereas lp500(B) - lp500(X) = 400 (0.8 nats <= 1 nat) MUST put 箸 ahead of 橋!
	s_wr, serr4 := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr4, runtime.Allocator_Error.None)
	defer session_destroy(&s_wr)
	session_set_choice_store(&s_wr, &store)

	{
		sorted := [3]Seg_Candidate{
			{surface = "橋", kind = .Homophone, cost = 800, has_cost = true},
			{surface = "箸", kind = .Homophone, cost = 800, has_cost = true},
			{surface = "はし", kind = .Hiragana, has_cost = false},
		}
		lps := [3]i32{-1000, -1700, -3000} // gap = 700 lp500 = 1.4 nats > 1.0 nat with doc_context=true
		own_choice_reorder_word_round(&s_wr, "はし", sorted[:], lps[:], false, {}, 0, doc_context = true)
		// 橋 MUST remain first (not overridden by 1.4 nat gap with doc_context=true), 箸 second (wider list rule 6 nats), はし third (no cost).
		testing.expect_value(t, sorted[0].surface, "橋")
		testing.expect_value(t, sorted[1].surface, "箸")
		testing.expect_value(t, sorted[2].surface, "はし")
	}
	{
		sorted := [3]Seg_Candidate{
			{surface = "橋", kind = .Homophone, cost = 800, has_cost = true},
			{surface = "箸", kind = .Homophone, cost = 800, has_cost = true},
			{surface = "はし", kind = .Hiragana, has_cost = false},
		}
		lps := [3]i32{-1000, -1400, -3000} // gap = 400 lp500 = 0.8 nats <= 1.0 nat
		own_choice_reorder_word_round(&s_wr, "はし", sorted[:], lps[:], false, {}, 0, doc_context = true)
		testing.expect_value(t, sorted[0].surface, "箸")
		testing.expect_value(t, sorted[1].surface, "橋")
		testing.expect_value(t, sorted[2].surface, "はし")
	}
	// Permutation check when B is pinned outside `sorted`: never inserts B into `sorted`, zero duplicates!
	{
		pinned_b := Seg_Candidate{surface = "橋", kind = .Homophone, cost = 800, has_cost = true}
		sorted := [2]Seg_Candidate{
			{surface = "端", kind = .Homophone, cost = 900, has_cost = true},
			{surface = "箸", kind = .Homophone, cost = 850, has_cost = true},
		}
		lps := [2]i32{-1300, -1350}
		own_choice_reorder_word_round(&s_wr, "はし", sorted[:], lps[:], true, pinned_b, -1000, doc_context = false)
		// 箸 (w=8) wins over 端 (w=4), and pinned 橋 is NOT duplicated into `sorted`.
		testing.expect_value(t, sorted[0].surface, "箸")
		testing.expect_value(t, sorted[1].surface, "端")
	}
}

// An entry of the user dictionary stays in front of a word chosen often, in the list and in the focus.
@(test)
test_choice_user_dictionary_stays_first :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 800},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1100},
	}
	rom := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	store: Choice_Store
	choice_store_init(&store, context.allocator, enabled = true)
	defer choice_store_destroy(&store)
	store.key = {5, 4, 3, 2, 1, 0, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0}
	store.has_key = true
	for _ in 0 ..< 100 {
		choice_record_apply(&store.record, Choice_Note{chosen = choice_fingerprint(store.key, "はし", "箸")})
	}
	ud, uerr := user_dict_build([]User_Dict_Input_Entry{{"はし", "端末の略"}}, 1, context.allocator)
	testing.expect_value(t, uerr, runtime.Allocator_Error.None)
	defer user_dict_destroy(&ud)

	for live in ([2]bool{true, false}) {
		s, serr := session_init(&eng, live = live, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		session_set_choice_store(&s, &store)
		session_set_user_dict(&s, &ud)
		for r in "hashi" {
			_, _ = session_key(&s, Key{kind = .Char, r = r})
		}
		_, _ = session_key(&s, Key{kind = .Space})
		if !live {
			_, _ = session_key(&s, Key{kind = .Space})
		}
		cands, _ := session_seg_candidates(&s)
		if !testing.expect(t, len(cands) >= 3) do continue
		testing.expect_value(t, cands[0].surface, "端末の略")
		testing.expect_value(t, cands[0].kind, Seg_Candidate_Kind.User_Dict)
		testing.expect_value(t, cands[1].surface, "箸")
		testing.expect_value(t, cands[2].surface, "橋")
	}
}

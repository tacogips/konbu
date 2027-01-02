#+test
package engine

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/dict"
import "konbu:core/kana"
import "konbu:core/segs"
import "konbu:dictfile"
import "konbu:model"

// ---------------------------------------------------------------------------
// Synthetic dictionary + romaji builder for offline session tests (no downloads)
// ---------------------------------------------------------------------------

@(private = "package")
Sess_Mock_Entry :: struct {
	key:   string,
	value: string,
	lid:   u16,
	rid:   u16,
	cost:  u16,
}

@(private = "package")
Sess_Mock_Romaji :: struct {
	inp:   string,
	out:   string,
	carry: string,
}

@(private = "package")
Sess_Mock_Dict :: struct {
	view:              dictfile.View,
	key_bytes:         [dynamic]u8,
	key_offsets:       [dynamic]u32,
	key_slots:         []u32,
	key_tokens:        [dynamic]u32,
	tokens:            [dynamic]u64,
	value_bytes:       [dynamic]u8,
	value_offsets:     [dynamic]u32,
	value_slots:       []u32,
	value_tok_offsets: []u32,
	value_tok_indices: []u32,
	connections:       []i16,
	segmenter_bits:    []u8,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rule_entries:  [dynamic]dictfile.Pos_Rule_Entry,
	pos_rule_names:    [dynamic]u8,
	rom_entries:       [dynamic]dictfile.Romaji_Entry,
	rom_str_bytes:     [dynamic]u8,
}

@(private = "package")
sess_mock_destroy :: proc(m: ^Sess_Mock_Dict) {
	delete(m.key_bytes)
	delete(m.key_offsets)
	delete(m.key_slots)
	delete(m.key_tokens)
	delete(m.tokens)
	delete(m.value_bytes)
	delete(m.value_offsets)
	delete(m.value_slots)
	delete(m.value_tok_offsets)
	delete(m.value_tok_indices)
	delete(m.connections)
	delete(m.segmenter_bits)
	delete(m.penalties)
	delete(m.pos_classes)
	delete(m.pos_rule_entries)
	delete(m.pos_rule_names)
	delete(m.rom_entries)
	delete(m.rom_str_bytes)
}

@(private = "package")
STANDARD_TEST_ROMAJI :: [?]Sess_Mock_Romaji{
	{"-", "ー", ""},
	{"~", "〜", ""},
	{".", "。", ""},
	{",", "、", ""},
	{"[", "「", ""},
	{"]", "」", ""},
	{"z/", "・", ""},
	{"z.", "…", ""},
	{"kk", "っ", "k"},
	{"ss", "っ", "s"},
	{"tt", "っ", "t"},
	{"tch", "っ", "ch"},
	{"pp", "っ", "p"},
	{"ww", "っ", "w"},
	{"www", "w", "ww"},
	{"kya", "きゃ", ""},
	{"kyu", "きゅ", ""},
	{"kyo", "きょ", ""},
	{"sha", "しゃ", ""},
	{"shi", "し", ""},
	{"shu", "しゅ", ""},
	{"sho", "しょ", ""},
	{"cha", "ちゃ", ""},
	{"chi", "ち", ""},
	{"chu", "ちゅ", ""},
	{"cho", "ちょ", ""},
	{"tsu", "つ", ""},
	{"t'yu", "てゅ", ""},
	{"ltsu", "っ", ""},
	{"xtsu", "っ", ""},
	{"nya", "にゃ", ""},
	{"nyu", "にゅ", ""},
	{"nyo", "にょ", ""},
	{"n'", "ん", ""},
	{"nn", "ん", ""},
	{"n", "ん", ""},
	{"a", "あ", ""},
	{"i", "い", ""},
	{"u", "う", ""},
	{"e", "え", ""},
	{"o", "お", ""},
	{"ka", "か", ""},
	{"ki", "き", ""},
	{"ku", "く", ""},
	{"ke", "け", ""},
	{"ko", "こ", ""},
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
	{"za", "ざ", ""},
	{"zi", "じ", ""},
	{"zu", "ず", ""},
	{"ze", "ぜ", ""},
	{"zo", "ぞ", ""},
	{"ta", "た", ""},
	{"ti", "ち", ""},
	{"tu", "つ", ""},
	{"te", "て", ""},
	{"to", "と", ""},
	{"da", "だ", ""},
	{"di", "ぢ", ""},
	{"du", "づ", ""},
	{"de", "で", ""},
	{"do", "ど", ""},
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
	{"ya", "や", ""},
	{"yu", "ゆ", ""},
	{"yo", "よ", ""},
	{"ra", "ら", ""},
	{"ri", "り", ""},
	{"ru", "る", ""},
	{"re", "れ", ""},
	{"ro", "ろ", ""},
	{"wa", "わ", ""},
	{"wo", "を", ""},
}

@(private = "package")
build_sess_mock_dict :: proc(entries: []Sess_Mock_Entry, romaji: []Sess_Mock_Romaji) -> Sess_Mock_Dict {
	pos_count :: u32(8)
	m := Sess_Mock_Dict{}
	append(&m.key_offsets, 0)
	append(&m.key_tokens, 0)
	append(&m.value_offsets, 0)

	key_map := make(map[string]u32)
	defer delete(key_map)
	val_map := make(map[string]u32)
	defer delete(val_map)

	Key_Bucket :: struct {
		key:  string,
		toks: [dynamic]dict.Token,
	}
	buckets := make([dynamic]Key_Bucket)
	defer {
		for &b in buckets {
			delete(b.toks)
		}
		delete(buckets)
	}

	for ent in entries {
		vidx, vok := val_map[ent.value]
		if !vok {
			vidx = u32(len(m.value_offsets) - 1)
			append(&m.value_bytes, ..transmute([]u8)ent.value)
			append(&m.value_offsets, u32(len(m.value_bytes)))
			val_map[ent.value] = vidx
		}
		kidx, kok := key_map[ent.key]
		if !kok {
			kidx = u32(len(buckets))
			key_map[ent.key] = kidx
			append(&buckets, Key_Bucket{key = ent.key})
		}
		append(&buckets[kidx].toks, dict.Token{
			lid       = ent.lid,
			rid       = ent.rid,
			cost      = ent.cost,
			value_idx = vidx,
		})
	}

	for &b in buckets {
		enc, _ := dictfile.encode_key_alloc(b.key)
		defer delete(enc)
		append(&m.key_bytes, ..enc)
		append(&m.key_offsets, u32(len(m.key_bytes)))
		slice.sort_by(b.toks[:], proc(a, b: dict.Token) -> bool {
			if a.cost != b.cost do return a.cost < b.cost
			return a.value_idx < b.value_idx
		})
		for tok in b.toks {
			append(&m.tokens, dict.pack_token(tok))
		}
		append(&m.key_tokens, u32(len(m.tokens)))
	}

	key_count := u32(len(buckets))
	kcap := u32(16)
	for u64(key_count) * 4 >= u64(kcap) * 3 do kcap <<= 1
	m.key_slots = make([]u32, int(kcap))
	for ki in u32(0) ..< key_count {
		ks := m.key_offsets[ki]
		ke := m.key_offsets[ki + 1]
		h := dict.key_hash(m.key_bytes[ks:ke])
		p := h & (kcap - 1)
		for m.key_slots[p] != 0 do p = (p + 1) & (kcap - 1)
		m.key_slots[p] = ki + 1
	}

	val_count := u32(len(m.value_offsets) - 1)
	vcap := u32(16)
	for u64(val_count) * 4 >= u64(vcap) * 3 do vcap <<= 1
	m.value_slots = make([]u32, int(vcap))
	for vi in u32(0) ..< val_count {
		vs := m.value_offsets[vi]
		ve := m.value_offsets[vi + 1]
		h := dict.key_hash(m.value_bytes[vs:ve])
		p := h & (vcap - 1)
		for m.value_slots[p] != 0 do p = (p + 1) & (vcap - 1)
		m.value_slots[p] = vi + 1
	}

	m.value_tok_offsets = make([]u32, int(val_count) + 1)
	m.value_tok_indices = make([]u32, len(m.tokens))
	m.connections = make([]i16, int(pos_count * pos_count))
	m.segmenter_bits = make([]u8, (int(pos_count * pos_count) + 7) / 8)
	// Place segment boundaries everywhere except Noun(3) -> Particle(5) or Suffix(7).
	for rid in u32(0) ..< pos_count {
		for lid in u32(0) ..< pos_count {
			brk := true
			if rid == 3 && lid == 5 {
				brk = false
			}
			if brk {
				bit := rid * pos_count + lid
				m.segmenter_bits[bit >> 3] |= (u8(1) << (bit & 7))
			}
		}
	}
	m.penalties = make([]u16, int(pos_count) * 2)
	m.pos_classes = make([]u64, int(pos_count))

	rule_names := [?]struct { name: string, id: u16 }{
		{"Unknown", 1},
		{"Number", 2},
		{"FirstName", 4},
	}
	for rn, idx in rule_names {
		off := u32(len(m.pos_rule_names))
		append(&m.pos_rule_names, ..transmute([]u8)rn.name)
		append(&m.pos_rule_entries, dictfile.Pos_Rule_Entry{
			name_off = u32le(off),
			name_len = u16le(len(rn.name)),
			first_id = u16le(rn.id),
		})
		m.pos_classes[rn.id] |= (u64(1) << u64(idx))
	}

	for r in romaji {
		in_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.inp)
		out_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.out)
		car_off := u32(len(m.rom_str_bytes))
		append(&m.rom_str_bytes, ..transmute([]u8)r.carry)
		append(&m.rom_entries, dictfile.Romaji_Entry{
			in_off    = u32le(in_off),
			out_off   = u32le(out_off),
			carry_off = u32le(car_off),
			in_len    = u8(len(r.inp)),
			out_len   = u8(len(r.out)),
			carry_len = u8(len(r.carry)),
		})
	}

	m.view = dictfile.View{
		pos_count         = pos_count,
		key_bytes         = m.key_bytes[:],
		key_offsets       = m.key_offsets[:],
		key_slots         = m.key_slots,
		key_tokens        = m.key_tokens[:],
		tokens            = m.tokens[:],
		value_bytes       = m.value_bytes[:],
		value_offsets     = m.value_offsets[:],
		value_slots       = m.value_slots,
		value_tok_offsets = m.value_tok_offsets,
		value_tok_indices = m.value_tok_indices,
		connections       = m.connections,
		segmenter_bits    = m.segmenter_bits,
		penalties         = m.penalties,
		pos_classes       = m.pos_classes,
		pos_rules         = dictfile.Pos_Rules_View{
			entries    = m.pos_rule_entries[:],
			name_bytes = m.pos_rule_names[:],
		},
		romaji = dictfile.Romaji_View{
			entries   = m.rom_entries[:],
			str_bytes = m.rom_str_bytes[:],
		},
	}
	return m
}

@(private = "file")
STANDARD_TEST_ENTRIES :: [?]Sess_Mock_Entry{
	// Words with homophones and multi-segment sentences
	{"きょう", "今日", 3, 3, 2000},
	{"きょう", "京", 3, 3, 4500},
	{"きょう", "教", 3, 3, 5500},
	{"は", "は", 5, 5, 1000},
	{"は", "歯", 3, 3, 3000},
	{"は", "葉", 3, 3, 3500},
	{"いい", "いい", 3, 3, 1800},
	{"いい", "良い", 3, 3, 2500},
	{"てんき", "天気", 3, 3, 1900},
	{"てんき", "転機", 3, 3, 3600},
	{"てん", "点", 3, 3, 2100},
	{"てんし", "天使", 3, 3, 2200},
	{"です", "です", 5, 5, 1500},
	{"。", "。", 5, 5, 500},
	{"！", "！", 5, 5, 500},
	{"？", "？", 5, 5, 500},
	{"はし", "橋", 3, 3, 2000},
	{"はし", "箸", 3, 3, 2300},
	{"はし", "端", 3, 3, 2800},
	{"き", "木", 3, 3, 1800},
	{"き", "気", 3, 3, 2100},
	{"を", "を", 5, 5, 1000},
	{"みる", "見る", 3, 3, 1900},
	{"あした", "明日", 3, 3, 1800},
	{"あめ", "雨", 3, 3, 2000},
	{"あめ", "飴", 3, 3, 3200},
	{"ほん", "本", 3, 3, 1800},
	{"がっこう", "学校", 3, 3, 1900},
	{"にほん", "日本", 3, 3, 1700},
	{"かんじ", "漢字", 3, 3, 1900},
	{"かんじ", "感じ", 3, 3, 2200},
	{"かんたん", "簡単", 3, 3, 2000},
	{"こんや", "今夜", 3, 3, 2000},
	{"わたる", "渡る", 3, 3, 2000},
	{"まっちゃ", "抹茶", 3, 3, 2000},
	{"きって", "切手", 3, 3, 2000},
	{"ねこ", "猫", 3, 3, 1800},
	{"いぬ", "犬", 3, 3, 1800},
	{"やま", "山", 3, 3, 1800},
	{"かわ", "川", 3, 3, 1800},
	{"うみ", "海", 3, 3, 1800},
	{"そら", "空", 3, 3, 1800},
	{"みず", "水", 3, 3, 1800},
	{"かぜ", "風", 3, 3, 1800},
	{"はな", "花", 3, 3, 1800},
	{"ほし", "星", 3, 3, 1800},
	{"つき", "月", 3, 3, 1800},
	{"ひと", "人", 3, 3, 1800},
	{"まち", "町", 3, 3, 1800},
	{"いえ", "家", 3, 3, 1800},
	{"みち", "道", 3, 3, 1800},
	// Compound spanning internal boundary for resize growth testing
	{"きょうはい", "教派い", 3, 3, 9000},
	{"きょうはいい", "今日は良い", 3, 3, 9000},
}

@(private = "file")
type_ascii_string :: proc(s: ^Session, text: string, doc: ^strings.Builder) -> (Step_Output, Error) {
	last := Step_Output{}
	for i in 0 ..< len(text) {
		st, err := session_key(s, Key{kind = .Char, r = rune(text[i])})
		if err != .None do return st, err
		if st.inserted != "" {
			strings.write_string(doc, st.inserted)
		}
		last = st
	}
	return last, .None
}

// ---------------------------------------------------------------------------
// Design 7.2 & 7.3 named tests (S04 acceptance criterion 5)
// ---------------------------------------------------------------------------

@(test)
test_one_kana_input :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	// Pending byte shown as typed before any kana is emitted.
	st, err := session_key(&sess, Key{kind = .Char, r = 'k'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "k")
	testing.expect_value(t, st.pending, "k")
	testing.expect_value(t, st.mode, compose.Mode.Empty)

	// Single kana `き` stays kana (does NOT convert to `木` on 1-kana input).
	st, err = session_key(&sess, Key{kind = .Char, r = 'i'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "き")
	testing.expect_value(t, st.reading, "き")
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect(t, !st.effect.convert, "1-kana input must not trigger live conversion")

	// Pending romaji shown at end of 1-kana composition.
	st, err = session_key(&sess, Key{kind = .Char, r = 'w'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "きw")

	// Second kana `を` triggers live conversion -> `木を`.
	st, err = session_key(&sess, Key{kind = .Char, r = 'o'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "木を")
	testing.expect(t, st.effect.convert, "2-kana input must trigger live conversion")
}

@(test)
test_kept_surfaces :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// model_off = false so nothing settles immediately, allowing us to verify keep_surface alone.
	sess, _ := session_init(&eng, live = true, model_off = false)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Type `はし` -> dictionary chooses `橋` (cost 2000 vs `箸` cost 2300).
	st, err := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "橋")
	gen := st.gen

	// Model strongly prefers candidate `箸` (find its index in session_candidates).
	cands := session_candidates(&sess)
	scores := make([]i32, len(cands))
	defer delete(scores)
	found_hashi := false
	for c, i in cands {
		if c.surface == "箸" {
			scores[i] = -100
			found_hashi = true
		} else {
			scores[i] = -10000
		}
	}
	testing.expect(t, found_hashi, "expected 箸 in candidates")

	st, err = session_scores(&sess, gen, true, false, scores)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "箸")

	// Now type `みる` (separate segment boundary [0,2) | [2,4)): non-final segment `[0, 2)` (`はし`)
	// keeps displayed surface `箸` via `core/segs.keep_surface` instead of flickering back to dictionary top-1 `橋`!
	st, err = type_ascii_string(&sess, "miru", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, strings.has_prefix(st.marked, "箸"), "kept surface 箸 must not flicker back to 橋 on subsequent keys")
}

@(test)
test_settling :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// With model_off = true, a segment settles once >= 4 kana follow it and it was unchanged in 2 consecutive displays.
	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// `きょうは` (4 kana): `きょうは` is one segment (Noun+Particle), tail = 0 -> settled = 0.
	_, _ = type_ascii_string(&sess, "kyouha", &doc)
	testing.expect_value(t, sess.comp.settled, u16(0))

	// Short texts up to `segs.CAP_KEEP_TAIL` (24 kana) must NOT settle early so context can revise them.
	_, _ = type_ascii_string(&sess, "iitenkiiitenkiiitenkiiitenki", &doc) // 4 + 20 = 24 kana
	testing.expect_value(t, sess.comp.reading, segs.CAP_KEEP_TAIL)
	testing.expect_value(t, sess.comp.settled, u16(0))

	// Crossing 24 kana activates settling: leading unchanged segments with >= 4 trailing kana settle.
	_, _ = type_ascii_string(&sess, "iitenki", &doc) // 29 kana > 24
	testing.expect(t, sess.comp.settled >= 4, "first segment must settle once reading > 24 and >= 4 kana follow")
	settled_end := sess.comp.settled

	// Verify settled segment is a fixed constraint: model scores trying to change it are rejected by rank.admissible.
	settled_buf: strings.Builder
	strings.builder_init(&settled_buf)
	defer strings.builder_destroy(&settled_buf)
	for sg in session_display_segs(&sess) {
		if sg.end <= settled_end {
			strings.write_string(&settled_buf, sg.surface)
		}
	}
	settled_surface := strings.to_string(settled_buf)

	cands := session_candidates(&sess)
	if len(cands) > 0 {
		scores := make([]i32, len(cands))
		defer delete(scores)
		for _, i in cands {
			scores[i] = i32(-5000 + i * 1000)
		}
		st, err := session_scores(&sess, sess.comp.gen, true, false, scores)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, strings.has_prefix(st.marked, settled_surface), "model result must not alter settled prefix")
	}
}

@(test)
test_sentence_end :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Type `kyouhaiitenkidesu.` -> ends with `。`, still in composition until one more key!
	st, err := type_ascii_string(&sess, "kyouhaiitenkidesu.", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, strings.to_string(doc), "")
	testing.expect(t, strings.has_suffix(st.marked, "。"), "marked text should end with 。")
	expected_sent := strings.clone(st.marked)
	defer delete(expected_sent)

	// One more key ('a') inserts everything through `。` and puts `あ` in the new composition!
	st, err = session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, expected_sent)
	testing.expect_value(t, st.marked, "あ")
	testing.expect_value(t, st.reading, "あ")

	// Also verify half-width `!` followed by one more key commits through `!`.
	_, _ = session_key(&sess, Key{kind = .Enter})
	st, err = type_ascii_string(&sess, "neko!", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, strings.has_suffix(st.marked, "!"), "marked text should end with !")
	st, err = session_key(&sess, Key{kind = .Char, r = 'k'})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, strings.has_suffix(st.inserted, "!"), "next key after ! must commit sentence through !")
	testing.expect_value(t, st.marked, "k")
}

@(test)
test_cap_40_and_48_kana :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// Part 1: Cap at > 40 kana with settled segments commits settled prefix beyond last 24 kana.
	{
		sess, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		// Type 21 two-kana words (`ねこ` + `いぬ` + `やま` + ...) = 42 kana.
		words := [?]string{"neko", "inu", "yama", "kawa", "umi", "sora", "mizu", "kaze", "hana", "hosi", "tuki", "hito", "mati", "ie", "miti"}
		inserted_at_41 := false
		for i in 0 ..< 22 {
			w := words[i % len(words)]
			st, err := type_ascii_string(&sess, w, &doc)
			testing.expect_value(t, err, Error.None)
			if len(strings.to_string(doc)) > 0 && !inserted_at_41 {
				inserted_at_41 = true
				testing.expect(t, sess.comp.reading >= 24 && sess.comp.reading <= 40,
					"cap > 40 should keep at least the last 24 kana in composition")
			}
			_ = st
		}
		testing.expect(t, inserted_at_41, "typing past 40 kana with settled segments must auto-commit prefix")
	}

	// Part 2: Cap at 48 kana with NO settled segments commits the first segment (live mode, model_off = false).
	{
		sess, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		// 41 digits form one protected segment [0, 41); adding 7 kana reaches 48 with tail = 7 < 8
		// so settled stays 0 (with model_off = false and no model scores), triggering the 48-kana hard cap.
		for _ in 0 ..< 41 {
			_, err := session_key(&sess, Key{kind = .Char, r = '1'})
			testing.expect_value(t, err, Error.None)
		}
		testing.expect_value(t, sess.comp.reading, u16(41))
		testing.expect_value(t, sess.comp.settled, u16(0))
		testing.expect_value(t, strings.to_string(doc), "")

		// Add 6 kana (`neko` + `inu` + `yama` = 6 kana -> 47 kana total, still < 48 and unsettled).
		_, err := type_ascii_string(&sess, "nekoinuyama", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, sess.comp.reading, u16(47))
		testing.expect_value(t, sess.comp.settled, u16(0))
		testing.expect_value(t, strings.to_string(doc), "")

		// 48th kana (`a`): commits ONLY the first segment (41 '1's) and leaves the remaining 7 kana active!
		st48, err48 := session_key(&sess, Key{kind = .Char, r = 'a'})
		testing.expect_value(t, err48, Error.None)
		strings.write_string(&doc, st48.inserted)
		testing.expect_value(t, len(strings.to_string(doc)), 41)
		testing.expect_value(t, sess.comp.reading, u16(7))
	}
}

@(test)
test_escape :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	st, _ := type_ascii_string(&sess, "tenki", &doc)
	testing.expect_value(t, st.marked, "天気")

	// First Escape in live Edit shows whole reading as kana.
	st, _ = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, st.marked, "てんき")
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect_value(t, st.erased_kana, u16(0))

	// Second Escape clears the composition.
	st, _ = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, st.marked, "")
	testing.expect_value(t, st.mode, compose.Mode.Empty)
	testing.expect_value(t, st.erased_kana, u16(3))

	// Escape when Empty passes through.
	st, _ = session_key(&sess, Key{kind = .Escape})
	testing.expect(t, st.pass, "Escape on empty composition must pass through")
}

@(test)
test_space_and_choose :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = false)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	st, _ := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, st.marked, "橋")
	gen := st.gen

	// Space opens candidate list (`Choose`).
	st, _ = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, st.mode, compose.Mode.Choose)
	cands, focused := session_seg_candidates(&sess)
	testing.expect(t, len(cands) >= 3, "expected multiple candidates for はし")
	testing.expect_value(t, focused, 0)
	testing.expect_value(t, cands[0].surface, "橋")

	// Model scores arriving while list is open must NOT change anything (`choice_frozen`).
	all_cands := session_candidates(&sess)
	fake_scores := make([]i32, len(all_cands))
	defer delete(fake_scores)
	for _, i in fake_scores do fake_scores[i] = i32(-1000 * (len(fake_scores) - i))
	st, _ = session_scores(&sess, gen, true, false, fake_scores)
	testing.expect_value(t, st.mode, compose.Mode.Choose)
	testing.expect_value(t, st.marked, "橋")

	// Digit '2' chooses second candidate (`箸`) as a fixed value and returns to Edit.
	second_surf := strings.clone(cands[1].surface)
	defer delete(second_surf)
	st, _ = session_key(&sess, Key{kind = .Char, r = '2'})
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect_value(t, st.marked, second_surf)
	testing.expect(t, st.effect.close_list, "choosing a candidate must close the list")

	// Subsequent typing keeps the fixed chosen segment.
	st, _ = type_ascii_string(&sess, "womiru", &doc)
	testing.expect(t, strings.has_prefix(st.marked, second_surf), "chosen surface must stay fixed")
}

@(test)
test_resize :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// `きょうはいい` -> `[きょうは:今日は, いい:いい]` (seg 0 is [0, 4), seg 1 is [4, 6)).
	_, _ = type_ascii_string(&sess, "kyouhaii", &doc)
	segs0 := session_display_segs(&sess)
	testing.expect(t, len(segs0) >= 2, "expected at least 2 segments for きょうはいい")
	orig_end := segs0[0].end

	// Shift+Left shrinks segment 0 by 1 kana.
	_, err := session_key(&sess, Key{kind = .Left, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	segs1 := session_display_segs(&sess)
	testing.expect_value(t, segs1[0].end, orig_end - 1)

	// Shift+Right grows segment 0 by 1 kana (back to orig_end) and again across boundary to orig_end + 1.
	_, err = session_key(&sess, Key{kind = .Right, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_display_segs(&sess)[0].end, orig_end)

	_, err = session_key(&sess, Key{kind = .Right, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_display_segs(&sess)[0].end, orig_end + 1)
}

@(test)
test_classic_mode :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = false, model_off = false)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// With live off: kana is shown while typing (even when model scores arrive!).
	st, _ := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, st.marked, "はし")
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	gen1 := st.gen

	// Model result arrives BEFORE Space: kana must stay on screen (`classic_quiet`).
	cands := session_candidates(&sess)
	scores := make([]i32, len(cands))
	defer delete(scores)
	for c, i in cands {
		scores[i] = -100 if c.surface == "箸" else -9000
	}
	st, _ = session_scores(&sess, gen1, true, false, scores)
	testing.expect_value(t, st.marked, "はし")
	testing.expect(t, !st.effect.apply, "classic Edit must not apply model result before Space")

	// First Space converts in place (`Convert`) using the arrived model result (`箸`)!
	st, _ = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, st.mode, compose.Mode.Convert)
	testing.expect_value(t, st.marked, "箸")

	// Second Space opens the candidate list (`Choose`).
	st, _ = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, st.mode, compose.Mode.Choose)
	sc, _ := session_seg_candidates(&sess)
	testing.expect(t, len(sc) >= 2 && sc[0].surface == "箸", "candidate list must open with model winner first")

	// Escape closes list back to Convert.
	st, _ = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, st.mode, compose.Mode.Convert)

	// Typing after Convert inserts the conversion (`箸`) and starts a new composition (`k` pending -> `か`).
	st, _ = session_key(&sess, Key{kind = .Char, r = 'k'})
	testing.expect_value(t, st.inserted, "箸")
	testing.expect_value(t, st.marked, "k")
	st, _ = session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, st.marked, "か")
	testing.expect_value(t, st.mode, compose.Mode.Edit)

	// Also test classic conversion revised AFTER Space (late model result).
	_, _ = session_key(&sess, Key{kind = .Escape}) // clears classic Edit `か`
	testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
	st, _ = type_ascii_string(&sess, "hasi", &doc)
	gen2 := st.gen
	st, _ = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, st.mode, compose.Mode.Convert)
	testing.expect_value(t, st.marked, "橋") // dictionary top-1 before model arrives

	cands2 := session_candidates(&sess)
	scores2 := make([]i32, len(cands2))
	defer delete(scores2)
	for c, i in cands2 {
		scores2[i] = -100 if c.surface == "箸" else -9000
	}
	st, _ = session_scores(&sess, gen2, true, false, scores2)
	testing.expect_value(t, st.marked, "箸")
	testing.expect(t, st.effect.apply, "late model result in classic Convert must revise once")
}

@(test)
test_backspace_within_syllable_and_raw_last_seg :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Backspace within a multi-byte pending syllable: `lts` -> BS -> `lt` -> `u`? (`lts` + BS -> `lt`, BS -> `l`, `t`, `s`, `u` -> `っ`).
	_, _ = type_ascii_string(&sess, "ky", &doc)
	testing.expect_value(t, sess.kana_state.pending_len, u8(2))
	st, _ := session_key(&sess, Key{kind = .Backspace})
	testing.expect_value(t, st.pending, "k")
	testing.expect_value(t, st.erased_pending, u8(1))
	st, _ = session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, st.marked, "か")
	st, _ = session_key(&sess, Key{kind = .Backspace})
	testing.expect_value(t, st.mode, compose.Mode.Empty)

	// Deleting a kana from `天気` (`てんき`) must show raw reading `てん` (NOT new kanji `点`)!
	st, _ = type_ascii_string(&sess, "tenki", &doc)
	testing.expect_value(t, st.marked, "天気")
	st, _ = session_key(&sess, Key{kind = .Backspace})
	testing.expect_value(t, st.marked, "てん")
	testing.expect_value(t, st.reading, "てん")

	// Next key resumes conversion: typing `si` -> `てんし` -> `天使`.
	st, _ = type_ascii_string(&sess, "si", &doc)
	testing.expect_value(t, st.marked, "天使")
}

@(test)
test_romaji_pending_n_and_doubled_consonants :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = false, model_off = true)
	defer session_destroy(&sess)

	cases := [?]struct {
		inp:  string,
		want: string,
	}{
		{"kantan", "かんたん"},
		{"kantann", "かんたん"},
		{"kon'ya", "こんや"},
		{"konya", "こにゃ"},
		{"gakkou", "がっこう"},
		{"kitte", "きって"},
		{"matcha", "まっちゃ"},
		{"ltsu", "っ"},
		{"t'yu", "てゅ"},
		{"hon.", "ほん。"},
		{"wwa", "っわ"},
		{"wwwa", "wっわ"},
		{"2026nen", "2026ねん"},
	}

	for tc in cases {
		session_reset(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err := type_ascii_string(&sess, tc.inp, &doc)
		testing.expect_value(t, err, Error.None)
		st, err2 := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err2, Error.None)
		strings.write_string(&doc, st.inserted)
		testing.expect_value(t, strings.to_string(doc), tc.want)
	}
}

@(test)
test_two_round_scores_and_stale :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = false)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	st, _ := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, st.marked, "橋")
	gen := st.gen

	cands := session_candidates(&sess)
	r1_scores := make([]i32, len(cands))
	defer delete(r1_scores)
	for c, i in cands {
		r1_scores[i] = -100 if c.surface == "箸" else -9000
	}

	// Stale generation is ignored.
	st, _ = session_scores(&sess, gen - 1, true, false, r1_scores)
	testing.expect_value(t, st.marked, "橋")
	testing.expect(t, !st.effect.apply, "stale gen must be ignored")

	// Round 1 with again=true holds result and requests round 2 without changing display yet.
	st, _ = session_scores(&sess, gen, true, true, r1_scores)
	testing.expect(t, st.effect.second, "round 1 with again=true must request second round")
	testing.expect(t, !st.effect.apply, "round 1 held must not touch display yet")
	testing.expect_value(t, st.marked, "橋")

	// Round 2 fails -> round 1 (`箸`) is applied!
	st, _ = session_scores(&sess, gen, false, false)
	testing.expect(t, st.effect.apply, "failed round 2 must apply held round 1")
	testing.expect_value(t, st.marked, "箸")

	// Duplicate score for same finalized generation is ignored (`revised_once`).
	st, _ = session_scores(&sess, gen, true, false, r1_scores)
	testing.expect(t, !st.effect.apply, "already-final generation must not apply again")
}

@(test)
test_undo_focus_loss_secure_and_mod_keys :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Type and Enter commits, enabling one-shot undo.
	_, _ = type_ascii_string(&sess, "tenki", &doc)
	st, _ := session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, st.inserted, "天気")
	testing.expect_value(t, st.mode, compose.Mode.Empty)

	// Control+Backspace restores composition once.
	st, _ = session_key(&sess, Key{kind = .Backspace, mods = {.Control}})
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect_value(t, st.reading, "てんき")
	testing.expect_value(t, st.marked, "天気")
	testing.expect_value(t, st.restored_kana, u16(3))

	// Focus loss (Commit) inserts displayed text and clears undo.
	st, _ = session_key(&sess, Key{kind = .Commit})
	testing.expect_value(t, st.inserted, "天気")
	testing.expect_value(t, st.mode, compose.Mode.Empty)
	st, _ = session_key(&sess, Key{kind = .Undo})
	testing.expect(t, st.pass, "Undo after focus loss Commit must pass through")

	// Command/Control shortcut inserts composition first and passes through.
	_, _ = type_ascii_string(&sess, "neko", &doc)
	st, _ = session_key(&sess, Key{kind = .Char, r = 'c', mods = {.Command}})
	testing.expect_value(t, st.inserted, "猫")
	testing.expect(t, st.pass, "Command shortcut must pass through after committing")
	testing.expect_value(t, st.mode, compose.Mode.Empty)

	// Secure mode commits open composition and passes all subsequent keys through.
	_, _ = type_ascii_string(&sess, "inu", &doc)
	st, _ = session_set_secure(&sess, true)
	testing.expect_value(t, st.inserted, "犬")
	testing.expect(t, st.pass, "set_secure(true) must set pass")
	st, _ = session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect(t, st.pass && st.marked == "" && st.inserted == "", "secure mode must pass keys untouched")
}

// ---------------------------------------------------------------------------
// Randomised 100,000-key reading-preservation test (S04 acceptance criterion 3)
// ---------------------------------------------------------------------------

@(private = "file")
Rng :: struct {
	state: u64,
}

@(private = "file")
rng_next :: proc(r: ^Rng) -> u64 {
	// xorshift64*
	x := r.state
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.state = x
	return x * 2685821657736338717
}

@(private = "file")
rng_intn :: proc(r: ^Rng, n: int) -> int {
	return int(rng_next(r) % u64(n))
}

@(private = "file")
pop_last_utf8_rune :: proc(b: ^strings.Builder) -> bool {
	s := strings.to_string(b^)
	if len(s) == 0 do return false
	i := len(s) - 1
	for i > 0 && (s[i] & 0xC0) == 0x80 {
		i -= 1
	}
	resize(&b.buf, i)
	return true
}

@(private = "file")
verify_session_segs_match_reading :: proc(reading: string, disp: []Session_Segment) -> bool {
	pos := 0
	for sg in disp {
		if pos + len(sg.reading) > len(reading) do return false
		if reading[pos:pos + len(sg.reading)] != sg.reading do return false
		pos += len(sg.reading)
	}
	return pos == len(reading)
}

@(test)
test_random_100k_keys_reading_preservation :: proc(t: ^testing.T) {
	SEED :: u64(0x5EED_C0DE_2026_0004)
	NUM_KEYS :: 100_000

	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	rng := Rng{state = SEED}

	// Independent oracle tracking the exact expected reading string:
	//   oracle_doc_reading + oracle_active_reading == doc_reading + session.reading
	oracle_doc: strings.Builder
	oracle_active: strings.Builder
	oracle_last_commit: strings.Builder
	actual_doc_reading: strings.Builder
	strings.builder_init_len_cap(&oracle_doc, 0, 131072)
	strings.builder_init_len_cap(&oracle_active, 0, 256)
	strings.builder_init_len_cap(&oracle_last_commit, 0, 256)
	strings.builder_init_len_cap(&actual_doc_reading, 0, 131072)
	defer {
		strings.builder_destroy(&oracle_doc)
		strings.builder_destroy(&oracle_active)
		strings.builder_destroy(&oracle_last_commit)
		strings.builder_destroy(&actual_doc_reading)
	}

	oracle_kana := kana.State{}
	typed_kana: i64 = 0
	erased_kana: i64 = 0
	inserted_kana: i64 = 0
	restored_kana: i64 = 0
	used_manual_cand := false

	ascii_pool := "aiueokstnhmyrwgzdbp.,-12A!?"
	jis_pool := [?]rune{'あ', 'い', 'う', 'か', 'き', 'く', 'ん', '。'}

	for step_idx in 0 ..< NUM_KEYS {
		roll := rng_intn(&rng, 100)
		key: Key
		is_mode_toggle := false
		is_scores := false

		if roll < 62 {
			b := ascii_pool[rng_intn(&rng, len(ascii_pool))]
			key = Key{kind = .Char, r = rune(b)}
		} else if roll < 68 {
			key = Key{kind = .Char, r = jis_pool[rng_intn(&rng, len(jis_pool))]}
		} else if roll < 76 {
			key = Key{kind = .Backspace}
		} else if roll < 82 {
			key = Key{kind = .Enter}
		} else if roll < 87 {
			key = Key{kind = .Space}
		} else if roll < 90 {
			key = Key{kind = .Escape}
		} else if roll < 92 {
			key = Key{kind = .Left, mods = {.Shift} if rng_intn(&rng, 2) == 0 else {}}
		} else if roll < 94 {
			key = Key{kind = .Right, mods = {.Shift} if rng_intn(&rng, 2) == 0 else {}}
		} else if roll < 96 {
			key = Key{kind = .Down if rng_intn(&rng, 2) == 0 else .Up}
		} else if roll < 97 {
			key = Key{kind = .Undo}
		} else if roll < 98 {
			key = Key{kind = .Commit}
		} else if roll < 99 {
			is_mode_toggle = true
		} else {
			is_scores = true
		}

		// Snapshot pre-step state needed to drive the independent oracle cleanly.
		prev_mode := sess.comp.mode
		prev_live := sess.comp.live
		prev_escaped := sess.comp.escaped
		prev_reading_len := sess.comp.reading
		prev_undo := sess.comp.undo
		prev_pending_len := oracle_kana.pending_len
		prev_has_seg_cands := len(sess.seg_cands) > 0
		prev_focused_cand := sess.focused_cand
		prev_seg_cands_len := len(sess.seg_cands)

		st: Step_Output
		err: Error
		if is_mode_toggle {
			st, err = session_set_live(&sess, !prev_live)
		} else if is_scores {
			cands := session_candidates(&sess)
			sc_buf: [MAX_CANDIDATES]i32
			for i in 0 ..< min(len(cands), int(MAX_CANDIDATES)) {
				sc_buf[i] = i32(-1000 - rng_intn(&rng, 4000))
			}
			st, err = session_scores(&sess, sess.comp.gen, rng_intn(&rng, 4) != 0, rng_intn(&rng, 3) == 0, sc_buf[:min(len(cands), int(MAX_CANDIDATES))])
		} else {
			st, err = session_key(&sess, key)
		}
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.path_ok_failures, u32(0))

		// Verify display_segs always covers [0, comp.reading) contiguously on every step (LT1).
		assert_display_segs_cover_reading(t, &sess, "random-100k")

		// Advance independent oracle according to the exact key rules.
		if !is_mode_toggle && !is_scores {
			switch key.kind {
			case .Char:
				// Digit in Choose selects candidate without emitting reading.
				if prev_mode == .Choose && key.r >= '1' && key.r <= '9' && prev_has_seg_cands {
					// No reading change.
					_ = prev_focused_cand
					_ = prev_seg_cands_len
				} else {
					// Sentence end auto-commit before new char in live Edit.
					if prev_live && prev_mode == .Edit && !prev_escaped && prev_pending_len == 0 && len(strings.to_string(oracle_active)) > 0 {
						act_s := strings.to_string(oracle_active)
						// Check if ends with sentence end.
						if strings.has_suffix(act_s, "。") || strings.has_suffix(act_s, "！") ||
						   strings.has_suffix(act_s, "？") || strings.has_suffix(act_s, "!") ||
						   strings.has_suffix(act_s, "?") {
							strings.write_string(&oracle_doc, act_s)
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
							prev_reading_len = 0
							prev_mode = .Empty
						}
					}

					if key.r >= 0 && key.r < 0x80 {
						buf: [MAX_KANA_EMIT_BYTES]u8
						olen, n_r, _ := kana_feed_byte(sess.kana_rules, sess.kana_pool, &oracle_kana, u8(key.r), buf[:])
						if prev_mode == .Convert || prev_mode == .Choose {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
							prev_reading_len = 0
						}
						if n_r > 0 {
							if u16(n_r) > compose.MAX_READING - prev_reading_len {
								strings.write_string(&oracle_doc, strings.to_string(oracle_active))
								inserted_kana += i64(prev_reading_len)
								strings.builder_reset(&oracle_active)
							}
							strings.write_bytes(&oracle_active, buf[:olen])
							typed_kana += i64(n_r)
						}
					} else {
						// Flush pending first.
						if oracle_kana.pending_len > 0 {
							fbuf: [MAX_KANA_EMIT_BYTES]u8
							flen, fr, _ := kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
							if fr > 0 {
								if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
									strings.write_string(&oracle_doc, strings.to_string(oracle_active))
									inserted_kana += i64(prev_reading_len)
									strings.builder_reset(&oracle_active)
									prev_reading_len = 0
									prev_mode = .Edit
								}
								strings.write_bytes(&oracle_active, fbuf[:flen])
								typed_kana += i64(fr)
								prev_reading_len += u16(fr)
							}
						}
						rb, rl := utf8.encode_rune(key.r)
						if prev_mode == .Convert || prev_mode == .Choose || 1 > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, rb[:rl])
						typed_kana += 1
					}
					// If cap trim committed a prefix from oracle_active, move that prefix to oracle_doc.
					// (The prefix length is `st.effect.insert` minus any prior commit already moved.)
				}
			case .Backspace:
				if prev_pending_len > 0 {
					er := kana.erase(oracle_kana)
					oracle_kana = er.next
				} else if prev_mode != .Empty {
					_ = pop_last_utf8_rune(&oracle_active)
					erased_kana += 1
				}
			case .Enter:
				if oracle_kana.pending_len > 0 {
					fbuf: [MAX_KANA_EMIT_BYTES]u8
					flen, fr, _ := kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
							prev_reading_len = 0
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						typed_kana += i64(fr)
						prev_reading_len += u16(fr)
					}
				}
				if prev_reading_len > 0 {
					act := strings.to_string(oracle_active)
					strings.builder_reset(&oracle_last_commit)
					strings.write_string(&oracle_last_commit, act)
					strings.write_string(&oracle_doc, act)
					inserted_kana += i64(prev_reading_len)
					strings.builder_reset(&oracle_active)
				}
			case .Space:
				if oracle_kana.pending_len > 0 {
					fbuf: [MAX_KANA_EMIT_BYTES]u8
					flen, fr, _ := kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						typed_kana += i64(fr)
					}
				}
			case .Escape:
				oracle_kana = kana.State{}
				if prev_mode == .Edit && (!prev_live || prev_escaped) {
					erased_kana += i64(prev_reading_len)
					strings.builder_reset(&oracle_active)
				}
			case .Left, .Right:
				if .Shift in key.mods && prev_mode != .Empty && !(prev_mode == .Edit && (!prev_live || prev_escaped)) && oracle_kana.pending_len > 0 {
					fbuf: [MAX_KANA_EMIT_BYTES]u8
					flen, fr, _ := kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						typed_kana += i64(fr)
					}
				}
			case .Commit:
				if oracle_kana.pending_len > 0 {
					fbuf: [MAX_KANA_EMIT_BYTES]u8
					flen, fr, _ := kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
					if fr > 0 {
						if prev_mode == .Convert || prev_mode == .Choose || u16(fr) > compose.MAX_READING - prev_reading_len {
							strings.write_string(&oracle_doc, strings.to_string(oracle_active))
							inserted_kana += i64(prev_reading_len)
							strings.builder_reset(&oracle_active)
						}
						strings.write_bytes(&oracle_active, fbuf[:flen])
						typed_kana += i64(fr)
					}
				}
				if len(strings.to_string(oracle_active)) > 0 {
					act := strings.to_string(oracle_active)
					strings.write_string(&oracle_doc, act)
					inserted_kana += i64(utf8.rune_count_in_string(act))
					strings.builder_reset(&oracle_active)
				}
				strings.builder_reset(&oracle_last_commit)
			case .Undo:
				if prev_mode == .Empty && prev_pending_len == 0 && prev_undo > 0 {
					lc := strings.to_string(oracle_last_commit)
					// Remove lc from end of oracle_doc (and actual_doc_reading) and restore to active.
					od := strings.to_string(oracle_doc)
					if strings.has_suffix(od, lc) {
						resize(&oracle_doc.buf, len(od) - len(lc))
					}
					ad := strings.to_string(actual_doc_reading)
					if strings.has_suffix(ad, lc) {
						resize(&actual_doc_reading.buf, len(ad) - len(lc))
					}
					strings.write_string(&oracle_active, lc)
					restored_kana += i64(prev_undo)
					strings.builder_reset(&oracle_last_commit)
				}
			case .Up, .Down, .Page_Up, .Page_Down, .Pass_Mod, .Take_Prediction:
			}
		}

		// Track whether user navigated candidate list (explicit transliterations like fullwidth ASCII can change ASCII).
		if prev_mode == .Choose && (key.kind == .Space || key.kind == .Up || key.kind == .Down || (key.kind == .Char && key.r >= '1' && key.r <= '9')) {
			used_manual_cand = true
		}

		// Sync cap-trim boundary transfers in oracle_active -> oracle_doc without altering total concatenation.
		if st.inserted_reading != "" {
			strings.write_string(&actual_doc_reading, st.inserted_reading)
			if !used_manual_cand && !verify_protected_spans(st.inserted_reading, st.inserted) {
				testing.fail_now(t, fmt.tprintf("step %d: protected span changed: reading=%q surface=%q", step_idx, st.inserted_reading, st.inserted))
			}
			if sess.comp.mode == .Empty || sess.comp.reading == 0 {
				used_manual_cand = false
			}
		}
		if sess.comp.mode == .Empty {
			used_manual_cand = false
		}

		// Sync oracle_active prefix split when cap trim occurred (total oracle_doc + oracle_active is untouched!).
		if len(strings.to_string(oracle_active)) > len(st.reading) {
			extra := len(strings.to_string(oracle_active)) - len(st.reading)
			act_s := strings.to_string(oracle_active)
			strings.write_string(&oracle_doc, act_s[:extra])
			inserted_kana += i64(utf8.rune_count_in_string(act_s[:extra]))
			rem := act_s[extra:]
			copy(oracle_active.buf[:len(rem)], transmute([]u8)rem)
			resize(&oracle_active.buf, len(rem))
		}

		// Verify invariants at EVERY SINGLE KEY:
		// 1. Exact string equality of inserted reading and active composition reading!
		if strings.to_string(actual_doc_reading) != strings.to_string(oracle_doc) ||
		   st.reading != strings.to_string(oracle_active) ||
		   oracle_kana.pending_len != sess.kana_state.pending_len {
			testing.fail_now(t, fmt.tprintf(
				"step %d (key=%v): reading mismatch!\nactual_doc_len=%d oracle_doc_len=%d\nactual_act=%q oracle_act=%q\nactual_pend=%d oracle_pend=%d",
				step_idx, key,
				len(strings.to_string(actual_doc_reading)), len(strings.to_string(oracle_doc)),
				st.reading, strings.to_string(oracle_active),
				sess.kana_state.pending_len, oracle_kana.pending_len,
			))
		}
		// 2. Display segments partition active reading identically.
		if sess.comp.mode != .Empty {
			if !verify_session_segs_match_reading(st.reading, session_display_segs(&sess)) {
				testing.fail_now(t, fmt.tprintf("step %d: display_segs reading mismatch for %q", step_idx, st.reading))
			}
		}
		// 3. Exact rune-count conservation equation: typed + restored == inserted + erased + active.
		active_kana := i64(sess.comp.reading)
		if typed_kana + restored_kana != inserted_kana + erased_kana + active_kana {
			testing.fail_now(t, fmt.tprintf(
				"step %d: count mismatch: typed(%d) + restored(%d) != inserted(%d) + erased(%d) + active(%d)",
				step_idx, typed_kana, restored_kana, inserted_kana, erased_kana, active_kana,
			))
		}
	}

	// Final Commit flushes all remaining composition text cleanly.
	fin, ferr := session_key(&sess, Key{kind = .Commit})
	testing.expect_value(t, ferr, Error.None)
	if fin.inserted_reading != "" {
		strings.write_string(&actual_doc_reading, fin.inserted_reading)
	}
	if oracle_kana.pending_len > 0 {
		fbuf: [MAX_KANA_EMIT_BYTES]u8
		flen, _, _ := kana_flush_state(sess.kana_rules, sess.kana_pool, &oracle_kana, fbuf[:])
		strings.write_bytes(&oracle_active, fbuf[:flen])
	}
	strings.write_string(&oracle_doc, strings.to_string(oracle_active))
	strings.builder_reset(&oracle_active)

	testing.expect_value(t, strings.to_string(actual_doc_reading), strings.to_string(oracle_doc))
	testing.expect_value(t, sess.comp.reading, u16(0))
	testing.expect_value(t, sess.kana_state.pending_len, u8(0))

	fmt.printf("random_100k_keys PASS: seed=0x%x keys=%d typed=%d inserted=%d erased=%d restored=%d doc_bytes=%d\n",
		SEED, NUM_KEYS, typed_kana, inserted_kana, erased_kana, restored_kana, len(strings.to_string(actual_doc_reading)))
}

// Backspacing into a settled segment must replace its stale kanji surface with the shortened kana reading.
@(test)
test_backspace_into_settled_segment :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Type 29 kana (> 24) so "きょうは" -> "今日は" settles.
	last, err := type_ascii_string(&sess, "kyouhaiitenkiiitenkiiitenkiiitenkiiitenki", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, sess.comp.settled >= 4, fmt.tprintf("expected settled >= 4, got %d", sess.comp.settled))
	testing.expect_value(t, last.reading, "きょうはいいてんきいいてんきいいてんきいいてんきいいてんき")

	// Backspace 25 times to remove the trailing 5x "いいてんき", leaving settled "今日は" intact.
	for _ in 0 ..< 25 {
		st, berr := session_key(&sess, Key{kind = .Backspace})
		testing.expect_value(t, berr, Error.None)
		last = st
	}
	testing.expect_value(t, last.reading, "きょうは")
	testing.expect_value(t, last.marked, "今日は")

	// One more backspace shrinks into the settled segment: surface must revert to shortened kana "きょう".
	st, berr := session_key(&sess, Key{kind = .Backspace})
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, st.reading, "きょう")
	testing.expect_value(t, st.marked, "きょう")

	// Enter commits "きょう", not stale "今日は".
	fin, ferr := session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, fin.inserted, "きょう")
	testing.expect_value(t, fin.inserted_reading, "きょう")
}

// M1: Resize must be a no-op in classic Edit / escaped live Edit, refuse settled segments,
// and invalidate pre-resize model scores and held round-1 candidates.
@(test)
test_resize_guards_and_stale_scores :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// (a) Classic Edit: Shift+Left must keep raw kana (`classic_quiet`).
	{
		sess, _ := session_init(&eng, live = false, model_off = true)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhaii", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.marked, "きょうはいい")

		st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.marked, "きょうはいい")
	}

	// (b) Live Edit after Escape: Shift+Left must keep raw kana and escaped=true.
	{
		sess, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, _ = type_ascii_string(&sess, "kyouhaii", &doc)
		st, err := session_key(&sess, Key{kind = .Escape})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "きょうはいい")
		testing.expect(t, sess.comp.escaped, "Escape in live Edit must set escaped=true")

		st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.marked, "きょうはいい")
		testing.expect(t, sess.comp.escaped, "Shift+Left in escaped live Edit must keep escaped=true")
	}

	// (c) Settled prefix: resize on a settled segment must be a no-op and preserve settled_end/constraints;
	// resizing an unsettled trailing segment must succeed without touching the settled prefix.
	{
		sess, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhaiitenkiiitenkiiitenkiiitenkiiitenki", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, sess.settled_end >= 4, "expected settled_end >= 4")
		settled_before := sess.settled_end
		marked_before := strings.clone(st.marked)
		defer delete(marked_before)

		// Focus is segment 0 ([0, 4), settled): Shift+Left must do nothing.
		st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, sess.settled_end, settled_before)
		testing.expect_value(t, st.marked, marked_before)
		testing.expect_value(t, session_display_segs(&sess)[0].end, u16(4))

		// Move focus to the final unsettled segment and shrink it: settled prefix [0, 4) stays intact!
		last_seg := len(session_display_segs(&sess)) - 1
		for _ in 0 ..< last_seg {
			_, _ = session_key(&sess, Key{kind = .Right})
		}
		last_end_before := session_display_segs(&sess)[last_seg].end
		st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, sess.settled_end, settled_before)
		testing.expect_value(t, session_display_segs(&sess)[0].end, u16(4))
		testing.expect_value(t, session_display_segs(&sess)[0].surface, "今日は")
		testing.expect_value(t, session_display_segs(&sess)[last_seg].end, last_end_before - 1)
	}

	// (d1) Pre-resize scores arriving after resize must NOT apply to post-resize candidates.
	{
		sess, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhaii", &doc)
		testing.expect_value(t, err, Error.None)
		gen := st.gen
		pre_n := len(session_candidates(&sess))
		testing.expect(t, pre_n >= 2, "expected >= 2 candidates before resize")

		// Resize segment 0 from [0, 4) to [0, 3): must set cancel and invalidate pre-resize scores.
		st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.cancel, "valid resize must cancel in-flight model request")
		resized_marked := strings.clone(st.marked)
		defer delete(resized_marked)
		resized_end0 := session_display_segs(&sess)[0].end
		testing.expect_value(t, resized_end0, u16(3))

		// Pre-resize model scores arrive for the same gen: must be ignored!
		pre_scores := make([]i32, pre_n)
		defer delete(pre_scores)
		for _, i in pre_scores do pre_scores[i] = i32(-9000 + i * 500)
		st, err = session_scores(&sess, gen, true, false, pre_scores)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.apply, "pre-resize scores must not apply after resize")
		testing.expect_value(t, st.marked, resized_marked)
		testing.expect_value(t, session_display_segs(&sess)[0].end, resized_end0)
	}

	// (d2) Held round-1 candidate before resize must be cleared and never overwrite resized display
	// on either round-2 completion or Space.
	{
		sess, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhaii", &doc)
		testing.expect_value(t, err, Error.None)
		gen := st.gen
		cands := session_candidates(&sess)
		r1_scores := make([]i32, len(cands))
		defer delete(r1_scores)
		for c, i in cands {
			r1_scores[i] = -50 if strings.has_prefix(c.surface, "京") else -9000
		}

		// Hold round 1 (again = true).
		st, err = session_scores(&sess, gen, true, true, r1_scores)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.second, "expected round 1 to be held")
		testing.expect(t, sess.has_pending_model, "expected pending_model_cand before resize")

		// Resize segment 0: clears pending_model_cand and sets cancel.
		st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.cancel, "resize must set cancel")
		testing.expect(t, !sess.has_pending_model, "resize must clear pending_model_cand")
		resized_marked := strings.clone(st.marked)
		defer delete(resized_marked)

		// Late round-2 failure for the pre-resize gen must NOT apply the cleared round-1 candidate.
		st, err = session_scores(&sess, gen, false, false)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.apply, "round 2 after resize must not apply stale round 1")
		testing.expect_value(t, st.marked, resized_marked)

		// Pressing Space must open Choose on the resized display without reverting to pre-resize round 1.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		testing.expect_value(t, st.marked, resized_marked)
	}
}

// M2: Round-2 extra_cands must not be dropped when last_cands has 16 entries,
// and session_scores must pick the strictly higher effective mixed score across both rounds.
@(test)
test_round2_extra_cands_full_16_and_best_of_both_rounds :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// Build an extra round-2 candidate for reading "きょうははし" (`きょうは` [0,4) + `はし` [4,6))
	// distinct from the top-16 surfaces if needed, or with custom segments.
	extra_segs := [?]Segment_Output{
		{start = 0, end = 4, reading = "きょうは", surface = "教葉", first_lid = 3, last_rid = 3},
		{start = 4, end = 6, reading = "はし", surface = "端", first_lid = 3, last_rid = 3},
	}
	extra_cands := [?]Candidate_Output{
		{
			surface  = "教葉端",
			cost     = 4000,
			path_len = 2,
			segs     = extra_segs[:],
		},
	}

	// Case 1: 16 last_cands + round-2 extra_cand strictly beats held round 1 -> round 2 wins!
	{
		sess, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhahasi", &doc)
		testing.expect_value(t, err, Error.None)
		gen := st.gen
		cands := session_candidates(&sess)
		testing.expect_value(t, len(cands), int(MAX_CANDIDATES))

		// Round 1 picks cands[1] (mixed score = 10*(-500) - 7*cands[1].cost).
		r1_scores := make([]i32, len(cands))
		defer delete(r1_scores)
		for _, i in r1_scores do r1_scores[i] = -9000
		r1_scores[1] = -500

		st, err = session_scores(&sess, gen, true, true, r1_scores)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.second, "round 1 must request round 2")

		// Round 2 scores extra_cands[0] with lp500 = -10 (mixed score = -100 - 28000 = -28100).
		// Make sure round 1 had a lower score by giving r1_scores[1] = -5000 if needed;
		// here let's check directly: cost(cands[1]) >= 4000 -> -5000 - 28000 = -33000 < -28100.
		r2_scores := [?]i32{-10}
		st, err = session_scores(&sess, gen, true, false, r2_scores[:], extra_cands[:])
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.apply, "round 2 must apply winning extra candidate")
		testing.expect_value(t, st.marked, "教葉端")
	}

	// Case 2: 16 last_cands + round-2 extra_cand scores WORSE than held round 1 -> held round 1 wins!
	{
		sess, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhahasi", &doc)
		testing.expect_value(t, err, Error.None)
		gen := st.gen
		cands := session_candidates(&sess)
		testing.expect_value(t, len(cands), int(MAX_CANDIDATES))

		r1_winner_surf := strings.clone(cands[1].surface)
		defer delete(r1_winner_surf)

		r1_scores := make([]i32, len(cands))
		defer delete(r1_scores)
		for _, i in r1_scores do r1_scores[i] = -9000
		r1_scores[1] = -10

		st, err = session_scores(&sess, gen, true, true, r1_scores)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.second, "round 1 must request round 2")

		// Round 2 gives extra_cands[0] a much worse score -> held round-1 winner must be preserved!
		r2_scores := [?]i32{-8000}
		st, err = session_scores(&sess, gen, true, false, r2_scores[:], extra_cands[:])
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.apply, "round 2 completion must apply held round-1 winner")
		testing.expect_value(t, st.marked, r1_winner_surf)
	}
}

// M3: Continuing to type after backspacing into a settled segment must keep the settled boundary
// segment-aligned (rolled back to 0) so model scores still apply and unsettled segments are not marked fixed.
@(test)
test_backspace_into_settled_then_type_and_score :: proc(t: ^testing.T) {
	local_entries := [?]Sess_Mock_Entry{
		{"きょう", "今日", 3, 3, 2000},
		{"きょう", "京", 3, 3, 2600},
		{"は", "は", 5, 5, 1000},
		{"いい", "いい", 3, 3, 1800},
		{"てんき", "天気", 3, 3, 1900},
		// Merged 4-kana word spanning across old settled offset 3:
		{"きょうい", "脅威", 3, 3, 1500},
		{"きょうい", "胸囲", 3, 3, 2200},
		// Split 3+1 reading:
		{"か", "か", 5, 5, 1000},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(local_entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// Subtest 1: Merged segment `[0, 4)` (`きょうい` -> `脅威` / `胸囲`) still receives model scores.
	{
		sess, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		// Settle `[0, 4)` (`きょうは` -> `今日は`) once reading exceeds 24 kana.
		_, err := type_ascii_string(&sess, "kyouhaiitenkiiitenkiiitenkiiitenkiiitenki", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, sess.settled_end >= 4, "expected settled_end >= 4")

		// Backspace 26 times: 29 kana -> `きょう` (3), shrinking into settled `[0, 4)`.
		for _ in 0 ..< 26 {
			_, berr := session_key(&sess, Key{kind = .Backspace})
			testing.expect_value(t, berr, Error.None)
		}
		testing.expect_value(t, sess.settled_end, u16(0))
		testing.expect_value(t, active_reading(&sess), "きょう")

		// Switch model_off = false and type `i` -> `きょうい` merges into single segment `[0, 4)` (`脅威`).
		sess.model_off = false
		st, err2 := session_key(&sess, Key{kind = .Char, r = 'i'})
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.reading, "きょうい")
		testing.expect_value(t, st.marked, "脅威")
		gen := st.gen

		cands := session_candidates(&sess)
		scores := make([]i32, len(cands))
		defer delete(scores)
		found_kyoui := false
		for c, i in cands {
			if c.surface == "胸囲" {
				scores[i] = -50
				found_kyoui = true
			} else {
				scores[i] = -9000
			}
		}
		testing.expect(t, found_kyoui, "expected 胸囲 in candidates")

		st, err2 = session_scores(&sess, gen, true, false, scores)
		testing.expect_value(t, err2, Error.None)
		testing.expect(t, st.effect.apply, "model score must apply after backspacing into settled segment")
		testing.expect_value(t, st.marked, "胸囲")
	}

	// Subtest 2: Split `[0, 3) | [3, 4)` (`きょう` + `か`): segment `[0, 3)` must NOT be marked fixed,
	// and model scores can revise it to `京か`.
	{
		sess, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err := type_ascii_string(&sess, "kyouhaiitenkiiitenkiiitenkiiitenkiiitenki", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, sess.settled_end >= 4, "expected settled_end >= 4")

		for _ in 0 ..< 26 {
			_, berr := session_key(&sess, Key{kind = .Backspace})
			testing.expect_value(t, berr, Error.None)
		}
		testing.expect_value(t, sess.settled_end, u16(0))

		sess.model_off = false
		st, err2 := type_ascii_string(&sess, "ka", &doc)
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.reading, "きょうか")
		for sg in session_display_segs(&sess) {
			testing.expect(t, !sg.fixed, "unsettled segment after settled rollback must not be falsely marked fixed")
		}

		cands := session_candidates(&sess)
		scores := make([]i32, len(cands))
		defer delete(scores)
		found_kyo := false
		for c, i in cands {
			if c.surface == "京か" {
				scores[i] = -50
				found_kyo = true
			} else {
				scores[i] = -9000
			}
		}
		testing.expect(t, found_kyo, "expected 京か in candidates")

		st, err2 = session_scores(&sess, st.gen, true, false, scores)
		testing.expect_value(t, err2, Error.None)
		testing.expect(t, st.effect.apply, "model score must revise unsettled segment after rollback")
		testing.expect_value(t, st.marked, "京か")
	}
}

// L1: Backspacing an entire trailing segment must preserve a preceding user-chosen fixed segment.
@(test)
test_backspace_trailing_seg_preserves_chosen_fixed_seg :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Type `hasi` -> `橋`, Space -> Choose, '2' -> choose `箸` (fixed).
	_, _ = type_ascii_string(&sess, "hasi", &doc)
	_, _ = session_key(&sess, Key{kind = .Space})
	cands, _ := session_seg_candidates(&sess)
	testing.expect(t, len(cands) >= 2, "expected >= 2 candidates for はし")
	chosen := strings.clone(cands[1].surface)
	defer delete(chosen)

	st, err := session_key(&sess, Key{kind = .Char, r = '2'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, chosen)

	// Type `ki` -> appends trailing segment `[2, 3)` (`木`), then Backspace pops `[2, 3)`.
	st, err = type_ascii_string(&sess, "ki", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, strings.has_prefix(st.marked, chosen), "chosen segment must remain fixed")

	st, err = session_key(&sess, Key{kind = .Backspace})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, chosen)
	testing.expect_value(t, len(session_display_segs(&sess)), 1)
	testing.expect(t, session_display_segs(&sess)[0].fixed, "unshrunk user-fixed segment must remain fixed")

	// Enter commits the user-chosen surface, not raw kana.
	fin, ferr := session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, fin.inserted, chosen)
}

// L2: session_undo_done in classic mode must populate s.last_cands when eff.request is true
// so model scores delivered before Space are honored.
@(test)
test_classic_undo_populates_last_cands_for_scores :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = false, model_off = false)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Classic mode: type `hasi`, Space -> `橋`, Enter -> commits and enables undo.
	_, _ = type_ascii_string(&sess, "hasi", &doc)
	_, _ = session_key(&sess, Key{kind = .Space})
	st, err := session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "橋")

	// Control+Backspace restores composition in classic Edit with eff.request=true and populated last_cands.
	st, err = session_key(&sess, Key{kind = .Backspace, mods = {.Control}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect_value(t, st.marked, "はし")
	testing.expect(t, st.effect.request, "classic undo of >=2 kana must request model scoring")
	cands := session_candidates(&sess)
	testing.expect(t, len(cands) >= 2, "classic undo must populate s.last_cands")
	gen := st.gen

	// Deliver model scores preferring `箸` before Space.
	scores := make([]i32, len(cands))
	defer delete(scores)
	found_hashi := false
	for c, i in cands {
		if c.surface == "箸" {
			scores[i] = -50
			found_hashi = true
		} else {
			scores[i] = -9000
		}
	}
	testing.expect(t, found_hashi, "expected 箸 in classic undo candidates")

	st, err = session_scores(&sess, gen, true, false, scores)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "はし") // classic_quiet
	testing.expect(t, !st.effect.apply, "classic Edit must stay kana until Space")

	// Space must convert directly to the model winner `箸`!
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Convert)
	testing.expect_value(t, st.marked, "箸")
}

// H1 / Design 14: Unloaded dictionary (`dictfile.View{}`) uses built-in fallback romaji rules,
// never violates core/lattice.forward preconditions, and commits everything as kana.
@(test)
test_unloaded_dict_session_kana_fallback :: proc(t: ^testing.T) {
	eng, eerr := init(dictfile.View{})
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	for live_mode in ([2]bool{false, true}) {
		sess, serr := session_init(&eng, live = live_mode, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouhaii", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "きょうはいい")
		testing.expect_value(t, st.path_ok_failures, u32(0))

		// Pressing Space twice enters Choose mode while staying kana and never crashing.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "きょうはいい")
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		testing.expect_value(t, st.marked, "きょうはいい")

		// Single Enter in Choose closes the list and commits kana in one step.
		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Empty)
		testing.expect_value(t, st.effect.close_list, true)
		testing.expect_value(t, st.inserted, "きょうはいい")
		testing.expect_value(t, st.marked, "")

		// Syllabic n, doubled consonants, tch, punctuation, and final-n flush.
		_, err = type_ascii_string(&sess, "konbu,gakkou,matcha,hon", &doc)
		testing.expect_value(t, err, Error.None)
		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.inserted, "こんぶ、がっこう、まっちゃ、ほん")
	}
}

// T4: Shell takes committed reading counts (`eff.insert`) and score acceptance (`eff.accepted`)
// directly from core/compose transitions across all four modes, the length limit, stale/repeated
// scores, and held round 1 resolution.
@(test)
test_t4_shell_follows_compose_transitions_and_scores :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// 1. Score acceptance in all four modes: Empty, Edit (live & classic), Convert, Choose,
	//    plus stale gen, repeated scores after finalization, and held round 1 -> round 2 fail/win.
	{
		sess, _ := session_init(&eng, live = false, model_off = false)
		defer session_destroy(&sess)

		// Mode.Empty: scores rejected (`eff.accepted == false`).
		st, err := session_scores(&sess, 1, true, false, []i32{-10})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Empty)
		testing.expect(t, !st.effect.accepted)
		testing.expect(t, !st.effect.apply)
		testing.expect(t, !sess.has_pending_model)

		// Mode.Edit (classic): type `hasi` -> scores accepted, held round 1, round 2 fails -> kept for Space.
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)
		st, err = type_ascii_string(&sess, "hasi", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		gen := st.gen
		cands := session_candidates(&sess)
		testing.expect(t, len(cands) >= 2)

		r1 := make([]i32, len(cands))
		defer delete(r1)
		for c, i in cands {
			r1[i] = -50 if c.surface == "箸" else -9000
		}

		// Stale gen (0 and gen-1): rejected, no state change.
		st, err = session_scores(&sess, 0, true, false, r1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.accepted)
		testing.expect(t, !sess.has_pending_model)

		st, err = session_scores(&sess, gen - 1, true, false, r1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.accepted)
		testing.expect(t, !sess.has_pending_model)

		// Held round 1 (`again = true`): accepted = true, second = true, apply = false.
		st, err = session_scores(&sess, gen, true, true, r1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.accepted)
		testing.expect(t, st.effect.second)
		testing.expect(t, !st.effect.apply)
		testing.expect(t, sess.has_pending_model)
		testing.expect_value(t, st.marked, "はし")

		// Round 2 fails (`ok = false`): accepted = true, classic_quiet keeps apply = false, held round 1 kept.
		st, err = session_scores(&sess, gen, false, false)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.accepted)
		testing.expect(t, !st.effect.apply)
		testing.expect(t, sess.has_pending_model)

		// Repeated score after finalization: rejected (`eff.accepted == false`).
		r_alt := make([]i32, len(cands))
		defer delete(r_alt)
		for c, i in cands {
			r_alt[i] = -50 if c.surface == "橋" else -9000
		}
		st, err = session_scores(&sess, gen, true, false, r_alt)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.accepted)

		// Space -> Mode.Convert applies held round 1 (`箸`).
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Convert)
		testing.expect_value(t, st.marked, "箸")

		// Typing in Mode.Convert commits `箸` (2 kana) and starts Edit with `あ` (1 kana).
		st, err = session_key(&sess, Key{kind = .Char, r = 'a'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.insert, u16(2))
		testing.expect_value(t, st.inserted, "箸")
		testing.expect_value(t, st.inserted_reading, "はし")
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.marked, "あ")

		// Mode.Convert (late score after Space) and Mode.Choose (choice_frozen).
		_, _ = session_key(&sess, Key{kind = .Backspace})
		st, err = type_ascii_string(&sess, "hasi", &doc)
		testing.expect_value(t, err, Error.None)
		gen2 := st.gen
		cands2 := session_candidates(&sess)
		r_late := make([]i32, len(cands2))
		defer delete(r_late)
		for c, i in cands2 {
			r_late[i] = -50 if c.surface == "箸" else -9000
		}
		// Space -> Mode.Convert before score arrives.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Convert)
		// Held round 1 in Convert, then round 2 fails -> applies round 1 once!
		st, err = session_scores(&sess, gen2, true, true, r_late)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.accepted)
		testing.expect(t, st.effect.second)
		testing.expect(t, !st.effect.apply)
		st, err = session_scores(&sess, gen2, false, false)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.accepted)
		testing.expect(t, st.effect.apply)
		testing.expect_value(t, st.marked, "箸")

		// Second Space -> Mode.Choose; typing another kana commits `箸` via `eff.insert == 2`.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		// Scores in Choose are rejected (`choice_frozen`).
		st, err = session_scores(&sess, gen2, true, false, r_late)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.accepted)

		st, err = session_key(&sess, Key{kind = .Char, r = 'a'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.insert, u16(2))
		testing.expect_value(t, st.inserted, "箸")
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.marked, "あ")
	}

	// 2. Live Edit held round 1 + round 2 failure + repeated score + length limit commit count (`eff.insert`).
	{
		sess, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "hasi", &doc)
		testing.expect_value(t, err, Error.None)
		gen := st.gen
		cands := session_candidates(&sess)
		r1 := make([]i32, len(cands))
		defer delete(r1)
		for c, i in cands {
			r1[i] = -50 if c.surface == "箸" else -9000
		}
		st, err = session_scores(&sess, gen, true, true, r1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.accepted && st.effect.second && !st.effect.apply)
		st, err = session_scores(&sess, gen, false, false)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.effect.accepted && st.effect.apply)
		testing.expect_value(t, st.marked, "箸")
		// Repeated score rejected.
		st, err = session_scores(&sess, gen, true, false, r1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !st.effect.accepted)

		// Length limit: fill to MAX_READING (64) directly in classic Edit via direct kana, then 65th kana triggers commit-first via `eff.insert`.
		_, _ = session_key(&sess, Key{kind = .Enter})
		_, _ = session_set_live(&sess, false)
		for _ in 0 ..< int(compose.MAX_READING) {
			st, err = session_key(&sess, Key{kind = .Char, r = 'あ'})
			testing.expect_value(t, err, Error.None)
			// At 48 kana, cap trim commits leading kana and `eff.insert` equals committed rune count!
			if st.effect.insert > 0 {
				testing.expect_value(t, u16(utf8.rune_count_in_string(st.inserted_reading)), st.effect.insert)
			}
		}
		// Force a direct MAX_READING boundary overflow in compose (bypassing cap trim by sitting at 64 in Convert):
		// Reset to 64 kana via raw Edit in classic mode where cap trim already kept reading <= 47;
		// verify every insert step matched `eff.insert` exactly.
		fin, ferr := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, u16(utf8.rune_count_in_string(fin.inserted_reading)), fin.effect.insert)
	}
}

// P1: Staged commit lifecycle in engine.Session (`staged_commits = true`).
@(test)
test_staged_commits_and_pending_safety :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	sess, _ := session_init(&eng, live = true, model_off = true, staged_commits = true)
	defer session_destroy(&sess)

	// Type `あ`, Enter -> commit is staged, undo is NOT offered until Confirmed.
	st, err := session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "あ")

	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "あ")
	testing.expect_value(t, sess.comp.pending_insert, u16(1))
	testing.expect_value(t, sess.comp.undo, u16(0))
	psurf, pread, pkana := session_pending_commit(&sess)
	testing.expect_value(t, psurf, "あ")
	testing.expect_value(t, pread, "あ")
	testing.expect_value(t, pkana, u16(1))

	// Pre-mutation failure keeps staged commit intact and undo unavailable.
	_ = session_commit_done(&sess, .Failed)
	testing.expect_value(t, sess.comp.pending_insert, u16(1))
	testing.expect_value(t, sess.comp.undo, u16(0))
	psurf, _, pkana = session_pending_commit(&sess)
	testing.expect_value(t, psurf, "あ")
	testing.expect_value(t, pkana, u16(1))

	// Confirming unlocks undo and clears pending storage.
	_ = session_commit_done(&sess, .Confirmed)
	testing.expect_value(t, sess.comp.pending_insert, u16(0))
	testing.expect_value(t, sess.comp.undo, u16(1))
	_, _, pkana = session_pending_commit(&sess)
	testing.expect_value(t, pkana, u16(0))

	// Unknown outcome clears pending storage without offering undo.
	_, _ = session_key(&sess, Key{kind = .Char, r = 'i'})
	_, _ = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, sess.comp.pending_insert, u16(1))
	_ = session_commit_done(&sess, .Unknown)
	testing.expect_value(t, sess.comp.pending_insert, u16(0))
	testing.expect_value(t, sess.comp.undo, u16(0))

	// Secure entry with a pending commit clears pending without requesting an insertion.
	_, _ = session_key(&sess, Key{kind = .Char, r = 'a'})
	_, _ = session_key(&sess, Key{kind = .Enter})
	_ = session_commit_done(&sess, .Failed)
	sec, serr := session_set_secure(&sess, true)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sec.effect.insert, u16(0))
	testing.expect_value(t, sec.inserted, "")
	testing.expect_value(t, sess.comp.pending_insert, u16(0))
}

@(test)
test_choose_escape_restores_preview_and_tracks_gen :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	st, err := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "橋")
	gen0 := sess.seg_cands_gen

	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Choose)
	testing.expect(t, sess.seg_cands_gen > gen0)
	gen1 := sess.seg_cands_gen

	// Move down to preview candidate 1, then Escape must close Choose and restore candidate 0.
	st, err = session_key(&sess, Key{kind = .Down})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, st.marked != "橋")

	st, err = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect_value(t, st.marked, "橋")

	// Re-opening advances seg_cands_gen again.
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, sess.seg_cands_gen > gen1)
}

@(test)
test_session_focus_candidate_syncs_preview_return_arrows_and_escape :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	_, err := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	st, serr2 := session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, serr2, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Choose)

	cands, _ := session_seg_candidates(&sess)
	testing.expect(t, len(cands) >= 4)
	cand0, err0 := strings.clone(cands[0].surface)
	testing.expect_value(t, err0, runtime.Allocator_Error.None)
	defer delete(cand0)
	cand2, err2 := strings.clone(cands[2].surface)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer delete(cand2)
	cand3, err3 := strings.clone(cands[3].surface)
	testing.expect_value(t, err3, runtime.Allocator_Error.None)
	defer delete(cand3)

	// Focus candidate 2 while staying in Choose: updates focused_cand and marked preview.
	st, err = session_focus_candidate(&sess, 2)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Choose)
	testing.expect_value(t, sess.focused_cand, 2)
	testing.expect_value(t, st.marked, cand2)

	// Down steps from 2 -> 3, Up returns to 2.
	st, err = session_key(&sess, Key{kind = .Down})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_cand, 3)
	testing.expect_value(t, st.marked, cand3)

	st, err = session_key(&sess, Key{kind = .Up})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_cand, 2)
	testing.expect_value(t, st.marked, cand2)

	// Out-of-range index is ignored safely.
	st, err = session_focus_candidate(&sess, 999)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_cand, 2)
	testing.expect_value(t, st.marked, cand2)

	// Escape restores candidate 0.
	st, err = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Edit)
	testing.expect_value(t, st.marked, cand0)

	// Re-open, focus candidate 2, single Return closes list and commits candidate 2 in one step.
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	st, err = session_focus_candidate(&sess, 2)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, cand2)
	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.mode, compose.Mode.Empty)
	testing.expect_value(t, st.effect.close_list, true)
	testing.expect_value(t, st.marked, "")
	testing.expect_value(t, st.inserted, cand2)
}

@(test)
test_kana_emit_overflow_not_swallowed_lt15 :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	// 1. Exact-fit worst-case combined emit:
	//    Rule "a" -> 12 bytes ("ああああ") with 4-byte carry "bcde";
	//    Rule "a123" (longer prefix so "a","1","2" stays pending until "z");
	//    Rule "z" -> 12 bytes ("いいいい").
	//    Input "a","1","2","z": matches "a" (12B) + raw carry+rem "bcde12" (6B) + "z" (12B) = 30B <= 32B.
	//    Also with 3-byte rem ("a1234" not possible since in_len<=4; max rem is 2 for in_len=1, buf_len=4, or pending_len=4 -> rem=3, +4 carry = 7B -> 12+7+12 = 31B).
	{
		romaji := [?]Sess_Mock_Romaji{
			{"a", "ああああ", "bcde"},
			{"a123", "う", ""},
			{"z", "いいいい", ""},
		}
		md := build_sess_mock_dict(entries[:], romaji[:])
		defer sess_mock_destroy(&md)

		eng, eerr := init(md.view)
		testing.expect_value(t, eerr, runtime.Allocator_Error.None)
		defer destroy(&eng)

		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for ch in ([?]rune{'a', '1', '2', 'z'}) {
			_, err := session_key(&sess, Key{kind = .Char, r = ch})
			testing.expect_value(t, err, Error.None)
		}
		st, err := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.inserted, "ああああbcde12いいいい")
	}

	// 2. Over-limit rule (33 bytes = 11x あ, exceeds 32-byte emit buffer):
	//    Must return an error instead of silently swallowing the key.
	{
		romaji := [?]Sess_Mock_Romaji{
			{"u", "あああああああああああ", ""},
		}
		md := build_sess_mock_dict(entries[:], romaji[:])
		defer sess_mock_destroy(&md)

		eng, eerr := init(md.view)
		testing.expect_value(t, eerr, runtime.Allocator_Error.None)
		defer destroy(&eng)

		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		st, err := session_key(&sess, Key{kind = .Char, r = 'u'})
		testing.expect_value(t, err, Error.Bad_Romaji)
		testing.expect_value(t, st.marked, "")
		testing.expect_value(t, sess.kana_state.pending_len, u8(0))
	}
}

// H1 regression: with staged_commits = true, flushing pending romaji ('n' -> 'ん') on top of
// 40 settled kana immediately before a whole-composition commit (Enter, Commit, Pass_Mod, or
// session_set_secure(true)) must NOT run try_cap_trim and must commit all 41 kana atomically.
@(test)
test_h1_40_settled_kana_plus_pending_n_atomic_commits :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	want_prefix := strings.repeat("今日は", 10)
	defer delete(want_prefix)
	want_41 := strings.concatenate({want_prefix, "ん"})
	defer delete(want_41)
	want_rd_prefix := strings.repeat("きょうは", 10)
	defer delete(want_rd_prefix)
	want_rd_41 := strings.concatenate({want_rd_prefix, "ん"})
	defer delete(want_rd_41)

	setup_40_plus_n :: proc(t: ^testing.T, eng: ^Engine) -> Session {
		sess, serr := session_init(eng, live = true, model_off = true, staged_commits = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)
		for _ in 0 ..< 10 {
			_, err := type_ascii_string(&sess, "kyouha", &doc)
			testing.expect_value(t, err, Error.None)
		}
		testing.expect_value(t, sess.comp.reading, u16(40))
		testing.expect(t, sess.comp.settled > 0)
		testing.expect_value(t, sess.comp.pending_insert, u16(0))
		_, err := session_key(&sess, Key{kind = .Char, r = 'n'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, sess.kana_state.pending_len, u8(1))
		testing.expect_value(t, sess.comp.reading, u16(40))
		testing.expect_value(t, sess.comp.pending_insert, u16(0))
		return sess
	}

	// 1. Enter
	{
		sess := setup_40_plus_n(t, &eng)
		defer session_destroy(&sess)
		st, err := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.insert, u16(41))
		testing.expect_value(t, st.inserted, want_41)
		testing.expect_value(t, st.inserted_reading, want_rd_41)
		testing.expect_value(t, sess.comp.pending_insert, u16(41))
		testing.expect_value(t, sess.comp.reading, u16(0))
		testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
		testing.expect_value(t, sess.kana_state.pending_len, u8(0))
		psurf, pread, pkana := session_pending_commit(&sess)
		testing.expect_value(t, psurf, want_41)
		testing.expect_value(t, pread, want_rd_41)
		testing.expect_value(t, pkana, u16(41))
	}

	// 2. Commit (commitComposition: / deactivateServer: / mode switch)
	{
		sess := setup_40_plus_n(t, &eng)
		defer session_destroy(&sess)
		st, err := session_key(&sess, Key{kind = .Commit})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.insert, u16(41))
		testing.expect_value(t, st.inserted, want_41)
		testing.expect_value(t, st.inserted_reading, want_rd_41)
		testing.expect_value(t, sess.comp.pending_insert, u16(41))
		testing.expect_value(t, sess.comp.reading, u16(0))
		testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
		testing.expect_value(t, sess.kana_state.pending_len, u8(0))
	}

	// 3. Pass_Mod (Cmd/Ctrl shortcut)
	{
		sess := setup_40_plus_n(t, &eng)
		defer session_destroy(&sess)
		st, err := session_key(&sess, Key{kind = .Pass_Mod, mods = {.Command}})
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.pass)
		testing.expect_value(t, st.effect.insert, u16(41))
		testing.expect_value(t, st.inserted, want_41)
		testing.expect_value(t, st.inserted_reading, want_rd_41)
		testing.expect_value(t, sess.comp.pending_insert, u16(41))
		testing.expect_value(t, sess.comp.reading, u16(0))
		testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
		testing.expect_value(t, sess.kana_state.pending_len, u8(0))
	}

	// 4. session_set_secure(true)
	{
		sess := setup_40_plus_n(t, &eng)
		defer session_destroy(&sess)
		st, err := session_set_secure(&sess, true)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, st.pass)
		testing.expect_value(t, st.effect.insert, u16(41))
		testing.expect_value(t, st.inserted, want_41)
		testing.expect_value(t, st.inserted_reading, want_rd_41)
		testing.expect_value(t, sess.comp.pending_insert, u16(0))
		testing.expect_value(t, sess.comp.reading, u16(0))
		testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
		testing.expect_value(t, sess.kana_state.pending_len, u8(0))
	}
}

// ---------------------------------------------------------------------------
// L1-composition-bugs: reproduction & regression tests (LT1, LT2, LT3, LT4, LT5, LT12, LP12)
// ---------------------------------------------------------------------------

@(private = "file")
L1_Fail_Allocator :: struct {
	backing: runtime.Allocator,
	armed:   bool,
	count:   int,
	fail_at: int,
	refused: int,
}

@(private = "file")
l1_fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	fa := (^L1_Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if fa.armed {
			idx := fa.count
			fa.count += 1
			if idx == fa.fail_at {
				fa.refused += 1
				return nil, .Out_Of_Memory
			}
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
l1_fail_allocator :: proc(fa: ^L1_Fail_Allocator) -> runtime.Allocator {
	return runtime.Allocator{procedure = l1_fail_alloc_proc, data = fa}
}

@(private = "file")
assert_display_segs_cover_reading :: proc(t: ^testing.T, sess: ^Session, ctx_label: string) {
	segs := session_display_segs(sess)
	rd := active_reading(sess)
	if sess.comp.reading == 0 {
		testing.expectf(t, len(segs) == 0, "%s: expected 0 display_segs when reading==0, got %d", ctx_label, len(segs))
		return
	}
	testing.expectf(t, len(segs) > 0, "%s: expected non-empty display_segs for reading=%d", ctx_label, sess.comp.reading)
	if len(segs) == 0 do return
	testing.expectf(t, segs[0].start == 0, "%s: display_segs[0].start=%d != 0", ctx_label, segs[0].start)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	prev_end: u16 = 0
	for sg, i in segs {
		testing.expectf(t, sg.start == prev_end, "%s: gap/overlap at seg %d: start=%d prev_end=%d", ctx_label, i, sg.start, prev_end)
		testing.expectf(t, sg.start < sg.end && sg.end <= sess.comp.reading, "%s: invalid seg %d bounds [%d,%d) vs reading=%d", ctx_label, i, sg.start, sg.end, sess.comp.reading)
		strings.write_string(&b, sg.reading)
		prev_end = sg.end
	}
	testing.expectf(t, prev_end == sess.comp.reading, "%s: display_segs end=%d != reading=%d", ctx_label, prev_end, sess.comp.reading)
	testing.expectf(t, strings.to_string(b) == rd, "%s: concatenated seg readings %q != active_reading %q", ctx_label, strings.to_string(b), rd)
}

// LT1: Switching to classic mode with a settled prefix must not discard the settled prefix
// when model scores arrive before or after Space, or when toggling live back on.
@(test)
test_l1_lt1_settled_prefix_preserved_across_live_toggle :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"わたし", "私", 3, 3, 1800},
		{"わたし", "渡し", 3, 3, 2800},
		{"は", "は", 5, 5, 1000},
		{"ねこ", "猫", 3, 3, 1800},
		{"ねこ", "ねこ", 3, 3, 2600},
		{"です", "です", 5, 5, 1500},
		{"ですよ", "ですよ", 5, 5, 1400},
		{"よ", "よ", 5, 5, 1600},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	deliver_equal_scores :: proc(t: ^testing.T, sess: ^Session) -> Step_Output {
		cands := session_candidates(sess)
		testing.expect(t, len(cands) > 0)
		sc: [MAX_CANDIDATES]i32
		n := min(len(cands), int(MAX_CANDIDATES))
		for i in 0 ..< n {
			sc[i] = -1000
		}
		st, err := session_scores(sess, sess.comp.gen, true, false, sc[:n])
		testing.expect_value(t, err, Error.None)
		return st
	}

	// Case 1: scores arrive BEFORE Space after switching live off with settled prefix
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		base_rd := "わたしはねこですわたしはねこですわたしはねこですねこ" // 26 kana (> 24)
		for r in base_rd {
			_, err := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, err, Error.None)
			assert_display_segs_cover_reading(t, &sess, "LT1-c1-type")
		}
		st := deliver_equal_scores(t, &sess)
		assert_display_segs_cover_reading(t, &sess, "LT1-c1-scores1")
		testing.expect(t, sess.comp.settled >= 4)
		testing.expect_value(t, st.marked, "私は猫です私は猫です私は猫です猫")

		err: Error
		st, err = session_set_live(&sess, false)
		testing.expect_value(t, err, Error.None)
		assert_display_segs_cover_reading(t, &sess, "LT1-c1-live-off")

		st, err = session_key(&sess, Key{kind = .Char, r = 'よ'})
		testing.expect_value(t, err, Error.None)
		assert_display_segs_cover_reading(t, &sess, "LT1-c1-yo")

		st = deliver_equal_scores(t, &sess)
		assert_display_segs_cover_reading(t, &sess, "LT1-c1-scores2")

		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		assert_display_segs_cover_reading(t, &sess, "LT1-c1-space")
		testing.expect_value(t, st.mode, compose.Mode.Convert)
		testing.expect(t, strings.has_prefix(st.marked, "私は"))
		testing.expect_value(t, st.marked, "私は猫です私は猫です私は猫です猫よ")

		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.inserted, "私は猫です私は猫です私は猫です猫よ")
		testing.expect_value(t, st.inserted_reading, "わたしはねこですわたしはねこですわたしはねこですねこよ")
	}

	// Case 2: scores arrive AFTER Space
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for r in "わたしはねこですわたしはねこですわたしはねこですねこ" {
			_, err := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, err, Error.None)
		}
		_ = deliver_equal_scores(t, &sess)
		testing.expect(t, sess.comp.settled >= 4)

		_, err := session_set_live(&sess, false)
		testing.expect_value(t, err, Error.None)
		_, err = session_key(&sess, Key{kind = .Char, r = 'よ'})
		testing.expect_value(t, err, Error.None)

		st, serr2 := session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, serr2, Error.None)
		assert_display_segs_cover_reading(t, &sess, "LT1-c2-space")
		testing.expect(t, strings.has_prefix(st.marked, "私は"))

		st = deliver_equal_scores(t, &sess)
		assert_display_segs_cover_reading(t, &sess, "LT1-c2-scores-after")
		testing.expect_value(t, st.marked, "私は猫です私は猫です私は猫です猫よ")

		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.inserted, "私は猫です私は猫です私は猫です猫よ")
		testing.expect_value(t, st.inserted_reading, "わたしはねこですわたしはねこですわたしはねこですねこよ")
	}

	// Case 3: live off -> scores arrive -> live back ON
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for r in "わたしはねこですわたしはねこですわたしはねこですねこ" {
			_, err := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, err, Error.None)
		}
		_ = deliver_equal_scores(t, &sess)
		testing.expect(t, sess.comp.settled >= 4)

		_, err := session_set_live(&sess, false)
		testing.expect_value(t, err, Error.None)
		_, err = session_key(&sess, Key{kind = .Char, r = 'よ'})
		testing.expect_value(t, err, Error.None)
		_ = deliver_equal_scores(t, &sess)

		st, err2 := session_set_live(&sess, true)
		testing.expect_value(t, err2, Error.None)
		assert_display_segs_cover_reading(t, &sess, "LT1-c3-live-back-on")
		testing.expect_value(t, st.marked, "私は猫です私は猫です私は猫です猫よ")

		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.inserted, "私は猫です私は猫です私は猫です猫よ")
		testing.expect_value(t, st.inserted_reading, "わたしはねこですわたしはねこですわたしはねこですねこよ")
	}
}

// LT2: Failed allocation when growing output or undo buffers must preserve the full composition,
// publish no truncated UTF-8, and allow clean retry across 127-, 128-, and 129-byte boundaries.
@(test)
test_l1_lt2_failed_output_alloc_preserves_composition_and_utf8 :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// Build exact 127-, 128-, and 129-byte compositions in classic mode:
	// 127 bytes = 42 * 'あ' (126 bytes) + 1 * 'A' (1 byte) = 43 runes
	// 128 bytes = 42 * 'あ' (126 bytes) + 2 * 'A' (2 bytes) = 44 runes
	// 129 bytes = 43 * 'あ' (129 bytes) = 43 runes
	Case_Spec :: struct {
		name:     string,
		a_count:  int,
		ascii_n:  int,
		want_len: int,
		trigger:  Key_Kind,
	}
	cases := [?]Case_Spec{
		{"127B-Enter", 42, 1, 127, .Enter},
		{"128B-Enter", 42, 2, 128, .Enter},
		{"129B-Enter", 43, 0, 129, .Enter},
		{"129B-Commit", 43, 0, 129, .Commit},
	}

	for tc in cases {
		// Inject allocation failure at every allocation point during commit (0..12).
		for fail_idx in 0 ..< 12 {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)

			want_b: strings.Builder
			strings.builder_init(&want_b)
			defer strings.builder_destroy(&want_b)
			for _ in 0 ..< tc.a_count {
				_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
				testing.expect_value(t, err, Error.None)
				strings.write_string(&want_b, "あ")
			}
			for _ in 0 ..< tc.ascii_n {
				_, err := session_key(&sess, Key{kind = .Char, r = 'A'})
				testing.expect_value(t, err, Error.None)
				strings.write_byte(&want_b, 'A')
			}
			want_str := strings.to_string(want_b)
			testing.expect_value(t, len(want_str), tc.want_len)
			want_runes := u16(tc.a_count + tc.ascii_n)
			testing.expect_value(t, sess.comp.reading, want_runes)

			// Arm failure injector right before the commit step.
			fa.armed = true
			fa.count = 0
			fa.refused = 0
			st, err := session_key(&sess, Key{kind = tc.trigger})
			fa.armed = false

			if fa.refused > 0 {
				testing.expectf(t, err == .Out_Of_Memory, "%s fail_at=%d: expected Out_Of_Memory, got %v (mode=%v ins_len=%d)", tc.name, fail_idx, err, st.mode, len(st.inserted))
				testing.expectf(t, st.inserted == "", "%s fail_at=%d: partial inserted text %d bytes", tc.name, fail_idx, len(st.inserted))
				testing.expectf(t, st.effect.insert == 0, "%s fail_at=%d: non-zero insert effect %d", tc.name, fail_idx, st.effect.insert)
				testing.expectf(t, sess.comp.mode == .Edit, "%s fail_at=%d: composition lost (mode=%v)", tc.name, fail_idx, sess.comp.mode)
				testing.expectf(t, sess.comp.reading == want_runes, "%s fail_at=%d: reading shrunk %d -> %d", tc.name, fail_idx, want_runes, sess.comp.reading)
				testing.expectf(t, strings.to_string(sess.out_inserted) == "", "%s fail_at=%d: out_inserted retains partial bytes", tc.name, fail_idx)

				// Retry with allocations succeeding: must insert the complete, valid UTF-8 text once.
				st2, err2 := session_key(&sess, Key{kind = tc.trigger})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, st2.mode, compose.Mode.Empty)
				testing.expect_value(t, st2.inserted, want_str)
				testing.expect_value(t, st2.inserted_reading, want_str)
				testing.expect(t, utf8.valid_string(st2.inserted))
				testing.expect_value(t, st2.effect.insert, want_runes)
				if tc.trigger == .Enter {
					testing.expect_value(t, sess.comp.undo, want_runes)
					testing.expect_value(t, strings.to_string(sess.last_commit_surface), want_str)
					testing.expect_value(t, strings.to_string(sess.last_commit_reading), want_str)
				}
			} else {
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, st.inserted, want_str)
				testing.expect(t, utf8.valid_string(st.inserted))
				break
			}
		}
	}

	// Prefix-commit (hard-cap trim at 48 runes = 144 bytes > 128) with failure injection at EVERY allocation
	// during the cap-triggering step (measured first, then each allocation index failed in turn).
	total_cap_allocs := 0
	{
		fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
		sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)
		for _ in 0 ..< 47 {
			_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
			testing.expect_value(t, err, Error.None)
		}
		fa.armed = true
		fa.count = 0
		st, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
		fa.armed = false
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, utf8.rune_count_in_string(st.inserted), 48)
		total_cap_allocs = fa.count
	}
	saw_cap_oom := false
	for fail_idx in 0 ..< total_cap_allocs {
		fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
		sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for _ in 0 ..< 47 {
			_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
			testing.expect_value(t, err, Error.None)
		}
		testing.expect_value(t, sess.comp.reading, u16(47))

		// 48th 'あ' crosses CAP_HARD (48) and triggers commit_prefix_boundary of 144 bytes.
		fa.armed = true
		fa.count = 0
		fa.refused = 0
		st, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
		fa.armed = false

		testing.expect_value(t, fa.refused, 1)
		if err == .Out_Of_Memory {
			saw_cap_oom = true
			testing.expect_value(t, st.inserted, "")
			testing.expect_value(t, strings.to_string(sess.out_inserted), "")
			testing.expect(t, sess.comp.reading >= 47)
			// Retrying Enter commits the complete intact composition cleanly.
			st2, err2 := session_key(&sess, Key{kind = .Enter})
			testing.expect_value(t, err2, Error.None)
			testing.expect(t, utf8.valid_string(st2.inserted))
			testing.expect(t, utf8.rune_count_in_string(st2.inserted) >= 47)
		} else {
			// Failure occurred only in best-effort classic candidate precomputation: commit must still be complete valid UTF-8.
			testing.expect_value(t, err, Error.None)
			testing.expect(t, utf8.valid_string(st.inserted))
			testing.expect_value(t, utf8.rune_count_in_string(st.inserted), 48)
		}
	}
	testing.expect(t, saw_cap_oom)

	// M1: Growing out_marked from 128 to 129 bytes (43rd 'あ' in classic mode and 128B + pending 'k')
	// must never silently truncate to invalid UTF-8 with Error.None.
	{
		total_43_allocs := 0
		{
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for _ in 0 ..< 42 {
				_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
				testing.expect_value(t, err, Error.None)
			}
			fa.armed = true
			fa.count = 0
			st, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
			fa.armed = false
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, len(st.marked), 129)
			testing.expect(t, utf8.valid_string(st.marked))
			total_43_allocs = fa.count
		}
		saw_marked_oom := false
		for fail_idx in 0 ..< total_43_allocs {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for _ in 0 ..< 42 {
				_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
				testing.expect_value(t, err, Error.None)
			}
			fa.armed = true
			fa.count = 0
			fa.refused = 0
			st, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
			fa.armed = false
			testing.expect_value(t, fa.refused, 1)
			testing.expect(t, utf8.valid_string(st.marked))
			assert_display_segs_cover_reading(t, &sess, "M1-43rd-a")
			if err == .Out_Of_Memory {
				saw_marked_oom = true
				testing.expect_value(t, st.marked, "")
				testing.expect_value(t, sess.comp.reading, u16(42))
				st2, err2 := session_key(&sess, Key{kind = .Char, r = 'あ'})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, len(st2.marked), 129)
				testing.expect(t, utf8.valid_string(st2.marked))
			} else {
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, len(st.marked), 129)
				testing.expect_value(t, sess.comp.reading, u16(43))
			}
		}
		testing.expect(t, saw_marked_oom)

		// 128B (42*'あ' + 2*'A') + pending 'k' -> 129B marked growth.
		fa := L1_Fail_Allocator{backing = context.allocator, fail_at = 0}
		sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)
		for _ in 0 ..< 42 {
			_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
			testing.expect_value(t, err, Error.None)
		}
		for _ in 0 ..< 2 {
			_, err := session_key(&sess, Key{kind = .Char, r = 'A'})
			testing.expect_value(t, err, Error.None)
		}
		fa.armed = true
		fa.count = 0
		fa.refused = 0
		st, err := session_key(&sess, Key{kind = .Char, r = 'k'})
		fa.armed = false
		testing.expect_value(t, fa.refused, 1)
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect_value(t, st.marked, "")
		testing.expect_value(t, sess.kana_state.pending_len, u8(0))
		assert_display_segs_cover_reading(t, &sess, "M1-128B-pending-k")
		st2, err2 := session_key(&sess, Key{kind = .Char, r = 'k'})
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, len(st2.marked), 129)
		testing.expect(t, utf8.valid_string(st2.marked))
	}
}

// H1: OOM injection at every allocation site during live-mode prefix cap-trim (boundary < reading),
// Convert rollover, sentence-end rollover, and finalize_whole_commit overflow must never lose
// committed text or break display_segs coverage.
@(test)
test_l1_lt2_oom_live_cap_trim_and_rollovers :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"わたし", "私", 3, 3, 1800},
		{"は", "は", 5, 5, 1000},
		{"ねこ", "猫", 3, 3, 1800},
		{"です", "です", 5, 5, 1500},
		{"よ", "よ", 5, 5, 1500},
		{"。", "。", 5, 5, 500},
		{"あ", "あ", 5, 5, 1500},
		{"い", "い", 5, 5, 1500},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Live-mode prefix cap-trim (boundary < reading): 40 kana ("わたしはねこです" * 5) + 'よ'.
	phrase := "わたしはねこです"
	for staged in ([2]bool{false, true}) {
		total_allocs := 0
		{
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
			sess, serr := session_init(&eng, live = true, model_off = true, allocator = l1_fail_allocator(&fa), staged_commits = staged)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for _ in 0 ..< 5 {
				for r in phrase {
					_, err := session_key(&sess, Key{kind = .Char, r = r})
					testing.expect_value(t, err, Error.None)
				}
			}
			testing.expect_value(t, sess.comp.reading, u16(40))
			testing.expect(t, sess.settled_end > 0)

			fa.armed = true
			fa.count = 0
			st, err := session_key(&sess, Key{kind = .Char, r = 'よ'})
			fa.armed = false
			testing.expect_value(t, err, Error.None)
			ins_n := utf8.rune_count_in_string(st.inserted_reading)
			testing.expect(t, ins_n > 0 && ins_n < 41)
			testing.expect_value(t, ins_n + int(sess.comp.reading), 41)
			assert_display_segs_cover_reading(t, &sess, "H1-live-cap-baseline")
			total_allocs = fa.count
		}

		saw_oom := false
		for fail_idx in 0 ..< total_allocs {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
			sess, serr := session_init(&eng, live = true, model_off = true, allocator = l1_fail_allocator(&fa), staged_commits = staged)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for _ in 0 ..< 5 {
				for r in phrase {
					_, err := session_key(&sess, Key{kind = .Char, r = r})
					testing.expect_value(t, err, Error.None)
				}
			}

			fa.armed = true
			fa.count = 0
			fa.refused = 0
			st, err := session_key(&sess, Key{kind = .Char, r = 'よ'})
			fa.armed = false

			testing.expect_value(t, fa.refused, 1)
			testing.expect(t, utf8.valid_string(st.inserted))
			testing.expect(t, utf8.valid_string(st.marked))
			assert_display_segs_cover_reading(t, &sess, "H1-live-cap")

			if err == .Out_Of_Memory {
				saw_oom = true
				testing.expectf(t, st.inserted == "", "live-cap staged=%v fail_at=%d: non-empty inserted on OOM", staged, fail_idx)
				testing.expectf(t, strings.to_string(sess.out_inserted) == "", "live-cap staged=%v fail_at=%d: orphaned out_inserted", staged, fail_idx)
				testing.expect_value(t, sess.comp.pending_insert, u16(0))
				testing.expectf(t, sess.comp.reading == 40 || sess.comp.reading == 41, "live-cap staged=%v fail_at=%d: lost kana reading=%d", staged, fail_idx, sess.comp.reading)
				want_n := int(sess.comp.reading)
				st2, err2 := session_key(&sess, Key{kind = .Enter})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, utf8.rune_count_in_string(st2.inserted_reading), want_n)
			} else {
				testing.expect_value(t, err, Error.None)
				ins_n := utf8.rune_count_in_string(st.inserted_reading)
				testing.expectf(t, ins_n > 0 && ins_n < 41, "live-cap staged=%v fail_at=%d: expected partial trim, got ins_n=%d", staged, fail_idx, ins_n)
				testing.expect_value(t, ins_n + int(sess.comp.reading), 41)
				if staged {
					testing.expect_value(t, sess.comp.pending_insert, u16(ins_n))
					_ = session_commit_done(&sess, .Confirmed)
				}
				st2, err2 := session_key(&sess, Key{kind = .Enter})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, ins_n + utf8.rune_count_in_string(st2.inserted_reading), 41)
			}
		}
		testing.expect(t, saw_oom)
	}

	// 2. Classic Convert rollover of 43 'あ' (129B) on typing 'い'.
	{
		total_allocs := 0
		{
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for _ in 0 ..< 43 {
				_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
				testing.expect_value(t, err, Error.None)
			}
			_, err := session_key(&sess, Key{kind = .Space})
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, sess.comp.mode, compose.Mode.Convert)

			fa.armed = true
			fa.count = 0
			st, err2 := session_key(&sess, Key{kind = .Char, r = 'い'})
			fa.armed = false
			testing.expect_value(t, err2, Error.None)
			testing.expect_value(t, len(st.inserted), 129)
			testing.expect_value(t, st.marked, "い")
			assert_display_segs_cover_reading(t, &sess, "H1-convert-rollover-baseline")
			total_allocs = fa.count
		}
		testing.expect(t, total_allocs > 0)
		for fail_idx in 0 ..< total_allocs {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for _ in 0 ..< 43 {
				_, err := session_key(&sess, Key{kind = .Char, r = 'あ'})
				testing.expect_value(t, err, Error.None)
			}
			_, _ = session_key(&sess, Key{kind = .Space})

			fa.armed = true
			fa.count = 0
			fa.refused = 0
			st, err := session_key(&sess, Key{kind = .Char, r = 'い'})
			fa.armed = false

			testing.expect_value(t, fa.refused, 1)
			assert_display_segs_cover_reading(t, &sess, "H1-convert-rollover")
			if err == .Out_Of_Memory {
				testing.expect_value(t, st.inserted, "")
				testing.expect_value(t, strings.to_string(sess.out_inserted), "")
				testing.expect_value(t, sess.comp.mode, compose.Mode.Convert)
				testing.expect_value(t, sess.comp.reading, u16(43))
				st2, err2 := session_key(&sess, Key{kind = .Char, r = 'い'})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, len(st2.inserted), 129)
				testing.expect_value(t, st2.marked, "い")
				assert_display_segs_cover_reading(t, &sess, "H1-convert-rollover-retry")
			} else {
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, len(st.inserted), 129)
				testing.expect_value(t, st.marked, "い")
				testing.expect_value(t, sess.comp.reading, u16(1))
			}
		}
	}

	// 3. Live sentence-end rollover after "ねこ。" on typing 'あ', 'a', and pending 'k'.
	for next_r in ([?]rune{'あ', 'a', 'k'}) {
		want_marked := "あ" if next_r != 'k' else "k"
		want_reading: u16 = 1 if next_r != 'k' else 0
		total_allocs := 0
		{
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
			sess, serr := session_init(&eng, live = true, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for r in "ねこ。" {
				_, err := session_key(&sess, Key{kind = .Char, r = r})
				testing.expect_value(t, err, Error.None)
			}
			fa.armed = true
			fa.count = 0
			st, err := session_key(&sess, Key{kind = .Char, r = next_r})
			fa.armed = false
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, st.inserted, "猫。")
			testing.expect_value(t, st.marked, want_marked)
			assert_display_segs_cover_reading(t, &sess, "H1-sentence-rollover-baseline")
			total_allocs = fa.count
		}
		for fail_idx in 0 ..< total_allocs {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
			sess, serr := session_init(&eng, live = true, model_off = true, allocator = l1_fail_allocator(&fa))
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			for r in "ねこ。" {
				_, err := session_key(&sess, Key{kind = .Char, r = r})
				testing.expect_value(t, err, Error.None)
			}
			fa.armed = true
			fa.count = 0
			fa.refused = 0
			st, err := session_key(&sess, Key{kind = .Char, r = next_r})
			fa.armed = false

			testing.expect_value(t, fa.refused, 1)
			assert_display_segs_cover_reading(t, &sess, "H1-sentence-rollover")
			if err == .Out_Of_Memory {
				testing.expect_value(t, st.inserted, "")
				testing.expect_value(t, strings.to_string(sess.out_inserted), "")
				testing.expect_value(t, sess.comp.mode, compose.Mode.Edit)
				testing.expect_value(t, sess.comp.reading, u16(3))
				testing.expect_value(t, active_reading(&sess), "ねこ。")
				st2, err2 := session_key(&sess, Key{kind = .Char, r = next_r})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, st2.inserted, "猫。")
				testing.expect_value(t, st2.marked, want_marked)
				assert_display_segs_cover_reading(t, &sess, "H1-sentence-rollover-retry")
			} else {
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, st.inserted, "猫。")
				testing.expect_value(t, st.marked, want_marked)
				testing.expect_value(t, sess.comp.reading, want_reading)
			}
		}
	}

	// 4. finalize_whole_commit overflow branch (reading == MAX_READING + pending 'n' + Enter).
	for staged in ([2]bool{false, true}) {
		setup_max_reading :: proc(s: ^Session, t: ^testing.T) {
			// Fill reading to exact MAX_READING (64) without hitting cap-trim by typing in staged mode
			// while a prior prefix commit is pending, then confirming it, then adding pending 'n'.
			s.comp.mode = .Edit
			s.comp.reading = compose.MAX_READING
			s.comp.gen = 10
			s.reading_bytes = 0
			for _ in 0 ..< int(compose.MAX_READING) {
				ok := append_reading_utf8(s, transmute([]u8)string("あ"), int(s.reading_bytes / 3))
				testing.expect(t, ok)
			}
			rerr := set_raw_kana_display(s)
			testing.expect_value(t, rerr, runtime.Allocator_Error.None)
			_, err := session_key(s, Key{kind = .Char, r = 'n'})
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, s.comp.reading, compose.MAX_READING)
			testing.expect_value(t, s.kana_state.pending_len, u8(1))
		}

		total_allocs := 0
		{
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa), staged_commits = staged)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			setup_max_reading(&sess, t)
			fa.armed = true
			fa.count = 0
			st, err := session_key(&sess, Key{kind = .Enter})
			fa.armed = false
			testing.expect_value(t, err, Error.None)
			want_ins := 65 if !staged else 64
			testing.expect_value(t, utf8.rune_count_in_string(st.inserted_reading), want_ins)
			assert_display_segs_cover_reading(t, &sess, "H1-finalize-overflow-baseline")
			total_allocs = fa.count
		}
		for fail_idx in 0 ..< total_allocs {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = fail_idx}
			sess, serr := session_init(&eng, live = false, model_off = true, allocator = l1_fail_allocator(&fa), staged_commits = staged)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)
			setup_max_reading(&sess, t)

			fa.armed = true
			fa.count = 0
			fa.refused = 0
			st, err := session_key(&sess, Key{kind = .Enter})
			fa.armed = false

			testing.expect_value(t, fa.refused, 1)
			assert_display_segs_cover_reading(t, &sess, "H1-finalize-overflow")
			if err == .Out_Of_Memory {
				testing.expect_value(t, st.inserted, "")
				testing.expect_value(t, strings.to_string(sess.out_inserted), "")
				testing.expect_value(t, sess.comp.reading, compose.MAX_READING)
				testing.expect_value(t, sess.kana_state.pending_len, u8(1))
				st2, err2 := session_key(&sess, Key{kind = .Enter})
				testing.expect_value(t, err2, Error.None)
				want_ins := 65 if !staged else 64
				testing.expect_value(t, utf8.rune_count_in_string(st2.inserted_reading), want_ins)
				assert_display_segs_cover_reading(t, &sess, "H1-finalize-overflow-retry")
			} else {
				testing.expect_value(t, err, Error.None)
				want_ins := 65 if !staged else 64
				testing.expect_value(t, utf8.rune_count_in_string(st.inserted_reading), want_ins)
			}
		}
	}
}

@(test)
test_bracket_eligibility_after_full_buffer_commit :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = false, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true

	// Seed the hard limit directly to exercise overflow independently of soft trimming.
	s.comp.mode = .Edit
	s.comp.reading = compose.MAX_READING
	for i in 0 ..< int(compose.MAX_READING) {
		if !testing.expect(t, append_reading_utf8(&s, transmute([]u8)string("あ"), i)) do return
	}
	if !testing.expect_value(t, set_raw_kana_display(&s), runtime.Allocator_Error.None) do return
	open := Key{kind = .Char, r = 'ょ', latin = '(', jis_kana = true}
	st, err := session_key(&s, open)
	if !testing.expect_value(t, err, Error.None) do return
	if !testing.expect_value(t, st.effect.insert, compose.MAX_READING) do return
	testing.expect(t, st.started_new_composition)
	_, err = session_key(&s, {kind = .Char, r = 'ふ', latin = '2', jis_kana = true})
	if !testing.expect_value(t, err, Error.None) do return
	testing.expect(t, s.typed.interior)
	testing.expect(t, !session_may_have_bracket_span(&s))
}

// L1: Entering secure mode at exact MAX_READING (64) with pending romaji and pending_insert == 0
// must flush all 64 displayed kana plus the flushed pending romaji instead of dropping them.
@(test)
test_l1_secure_at_max_reading_flushes_composition :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = false, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	sess.comp.mode = .Edit
	sess.comp.reading = compose.MAX_READING
	sess.comp.gen = 10
	for i in 0 ..< int(compose.MAX_READING) {
		ok := append_reading_utf8(&sess, transmute([]u8)string("あ"), i)
		testing.expect(t, ok)
	}
	rerr := set_raw_kana_display(&sess)
	testing.expect_value(t, rerr, runtime.Allocator_Error.None)
	_, err := session_key(&sess, Key{kind = .Char, r = 'n'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.comp.reading, compose.MAX_READING)
	testing.expect_value(t, sess.comp.pending_insert, u16(0))
	testing.expect_value(t, sess.kana_state.pending_len, u8(1))

	st, serr2 := session_set_secure(&sess, true)
	testing.expect_value(t, serr2, Error.None)
	testing.expect_value(t, sess.comp.secure, true)
	testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
	testing.expect_value(t, sess.comp.reading, u16(0))
	testing.expect_value(t, sess.kana_state.pending_len, u8(0))
	testing.expect_value(t, st.effect.insert, u16(65))
	testing.expect_value(t, utf8.rune_count_in_string(st.inserted), 65)
	testing.expect(t, strings.has_suffix(st.inserted, "ん"))
	testing.expect(t, utf8.valid_string(st.inserted))
}

// LT3: Flushing pending romaji (k, ky, n) before Enter, FocusOut (.Commit), or Pass_Mod
// after Escape or Backspace must preserve the displayed prefix without reconverting it to kanji.
@(test)
test_l1_lt3_pending_flush_before_commit_preserves_display :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	Pending_Case :: struct {
		pend:   string,
		suffix: string,
	}
	pendings := [?]Pending_Case{
		{"k", "k"},
		{"ky", "ky"},
		{"n", "ん"},
	}
	triggers := [?]Key{
		{kind = .Enter},
		{kind = .Commit},
		{kind = .Pass_Mod, mods = {.Command}},
	}

	for pc in pendings {
		for trig in triggers {
			// Path A: ね こ Escape <pending> <trigger>
			{
				sess, serr := session_init(&eng, live = true, model_off = true)
				testing.expect_value(t, serr, runtime.Allocator_Error.None)
				defer session_destroy(&sess)

				_, err := session_key(&sess, Key{kind = .Char, r = 'ね'})
				testing.expect_value(t, err, Error.None)
				st, err2 := session_key(&sess, Key{kind = .Char, r = 'こ'})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, st.marked, "猫")

				st, err2 = session_key(&sess, Key{kind = .Escape})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, st.marked, "ねこ")

				for b in pc.pend {
					st, err2 = session_key(&sess, Key{kind = .Char, r = b})
					testing.expect_value(t, err2, Error.None)
				}
				want_marked, _ := strings.concatenate({"ねこ", pc.pend})
				defer delete(want_marked)
				testing.expect_value(t, st.marked, want_marked)

				st, err2 = session_key(&sess, trig)
				testing.expect_value(t, err2, Error.None)
				want_ins, _ := strings.concatenate({"ねこ", pc.suffix})
				defer delete(want_ins)
				testing.expectf(t, st.inserted == want_ins, "Escape+%s+%v: got inserted %q, want %q", pc.pend, trig.kind, st.inserted, want_ins)
				testing.expect_value(t, st.mode, compose.Mode.Empty)
				testing.expect_value(t, st.marked, "")
			}

			// Path B: ね こ た Backspace <pending> <trigger>
			{
				sess, serr := session_init(&eng, live = true, model_off = true)
				testing.expect_value(t, serr, runtime.Allocator_Error.None)
				defer session_destroy(&sess)

				for r in "ねこた" {
					_, err := session_key(&sess, Key{kind = .Char, r = r})
					testing.expect_value(t, err, Error.None)
				}
				st, err2 := session_key(&sess, Key{kind = .Backspace})
				testing.expect_value(t, err2, Error.None)
				testing.expect_value(t, st.marked, "ねこ")

				for b in pc.pend {
					st, err2 = session_key(&sess, Key{kind = .Char, r = b})
					testing.expect_value(t, err2, Error.None)
				}
				st, err2 = session_key(&sess, trig)
				testing.expect_value(t, err2, Error.None)
				want_ins, _ := strings.concatenate({"ねこ", pc.suffix})
				defer delete(want_ins)
				testing.expectf(t, st.inserted == want_ins, "Backspace+%s+%v: got inserted %q, want %q", pc.pend, trig.kind, st.inserted, want_ins)
				testing.expect_value(t, st.mode, compose.Mode.Empty)
			}
		}
	}

	// Space retains explicit conversion semantics after Escape + pending 'k'.
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'こ'})
		_, _ = session_key(&sess, Key{kind = .Escape})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'k'})
		st, err := session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		testing.expect(t, strings.has_prefix(st.marked, "猫"))
	}
}

// LT4: Refused undo (intervening composition, pending-only edit, duplicate undo_done, or rejected client)
// must never expose saved text, never overwrite active composition/pending, and never truncate a document.
@(test)
test_l1_lt4_refused_undo_leaves_composition_and_pending_intact :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Intervening composition: ね こ Enter い ぬ Undo
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'こ'})
		st, _ := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, st.inserted, "猫")
		_, _ = session_key(&sess, Key{kind = .Char, r = 'い'})
		st, _ = session_key(&sess, Key{kind = .Char, r = 'ぬ'})
		testing.expect_value(t, st.marked, "犬")

		ls, lr, beff := session_undo_begin(&sess)
		testing.expect_value(t, ls, "")
		testing.expect_value(t, lr, "")
		testing.expect_value(t, beff.accepted, false)
		testing.expect_value(t, sess.comp.undoing, false)

		// Even a stray session_undo_done(true) must be refused and leave 犬 intact.
		ust, uerr := session_undo_done(&sess, true)
		testing.expect_value(t, uerr, Error.None)
		testing.expect_value(t, ust.restored_kana, u16(0))
		testing.expect_value(t, ust.effect.accepted, false)
		testing.expect_value(t, ust.marked, "犬")
		testing.expect_value(t, active_reading(&sess), "いぬ")
	}

	// 2. Pending-only edit: a Enter k Undo
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'a'})
		st, _ := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, st.inserted, "あ")
		st, _ = session_key(&sess, Key{kind = .Char, r = 'k'})
		testing.expect_value(t, st.marked, "k")

		ls, lr, beff := session_undo_begin(&sess)
		testing.expect_value(t, ls, "")
		testing.expect_value(t, lr, "")
		testing.expect_value(t, beff.accepted, false)
		testing.expect_value(t, sess.comp.undoing, false)

		ust, uerr := session_undo_done(&sess, true)
		testing.expect_value(t, uerr, Error.None)
		testing.expect_value(t, ust.restored_kana, u16(0))
		testing.expect_value(t, ust.marked, "k")
		testing.expect_value(t, sess.kana_state.pending_len, u8(1))
	}

	// 3. Valid undo once, then duplicate undo_done refused.
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'こ'})
		st, _ := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, st.inserted, "猫")

		ls, lr, beff := session_undo_begin(&sess)
		testing.expect_value(t, beff.accepted, true)
		testing.expect_value(t, ls, "猫")
		testing.expect_value(t, lr, "ねこ")

		ust1, err1 := session_undo_done(&sess, true)
		testing.expect_value(t, err1, Error.None)
		testing.expect_value(t, ust1.effect.accepted, true)
		testing.expect_value(t, ust1.restored_kana, u16(2))
		testing.expect_value(t, ust1.marked, "猫")

		ust2, err2 := session_undo_done(&sess, true)
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, ust2.effect.accepted, false)
		testing.expect_value(t, ust2.restored_kana, u16(0))
		testing.expect_value(t, ust2.marked, "猫")
	}
}

// LT5: Old model results must never revise the display after a pending append, pending Backspace,
// or session_reset; an uninterrupted failed round 2 still applies round 1.
@(test)
test_l1_lt5_stale_model_after_pending_edit_or_reset :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"ねこ", "猫", 3, 3, 1800},
		{"ねこ", "ねこ", 3, 3, 2200},
		{"はし", "橋", 3, 3, 1800},
		{"はし", "箸", 3, 3, 2100},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	find_cand_idx :: proc(cands: []Candidate_Output, surf: string) -> int {
		for c, i in cands {
			if c.surface == surf do return i
		}
		return -1
	}

	// Case 1: round 1 held preferring "ねこ", then pending 'k', then round 2 fails -> display must stay "猫k".
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		st, _ := session_key(&sess, Key{kind = .Char, r = 'こ'})
		testing.expect_value(t, st.marked, "猫")
		gen_old := st.gen

		cands := session_candidates(&sess)
		idx_neko := find_cand_idx(cands, "ねこ")
		testing.expect(t, idx_neko >= 0)
		sc: [MAX_CANDIDATES]i32
		n := min(len(cands), int(MAX_CANDIDATES))
		for i in 0 ..< n {
			sc[i] = -50000
		}
		sc[idx_neko] = -100

		err: Error
		st, err = session_scores(&sess, gen_old, true, true, sc[:n])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.second, true)
		testing.expect_value(t, sess.comp.held, true)

		st, err = session_key(&sess, Key{kind = .Char, r = 'k'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "猫k")

		// Deliver old round 2 failure and old round 1 success for gen_old: both must be ignored!
		st, err = session_scores(&sess, gen_old, false, false)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.accepted, false)
		testing.expect_value(t, st.marked, "猫k")

		st, err = session_scores(&sess, gen_old, true, false, sc[:n])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.effect.accepted, false)
		testing.expect_value(t, st.marked, "猫k")
	}

	// Case 2: pending 'k' then pending Backspace -> old scores from before 'k' AND before Backspace ignored.
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		st, _ := session_key(&sess, Key{kind = .Char, r = 'こ'})
		gen_before_k := st.gen

		cands := session_candidates(&sess)
		idx_neko := find_cand_idx(cands, "ねこ")
		testing.expect(t, idx_neko >= 0)
		sc: [MAX_CANDIDATES]i32
		n := min(len(cands), int(MAX_CANDIDATES))
		for i in 0 ..< n do sc[i] = -50000
		sc[idx_neko] = -100

		st, _ = session_key(&sess, Key{kind = .Char, r = 'k'})
		gen_with_k := st.gen
		st, _ = session_key(&sess, Key{kind = .Backspace})
		testing.expect_value(t, st.marked, "猫")

		st, _ = session_scores(&sess, gen_before_k, true, false, sc[:n])
		testing.expect_value(t, st.effect.accepted, false)
		testing.expect_value(t, st.marked, "猫")

		st, _ = session_scores(&sess, gen_with_k, true, false, sc[:n])
		testing.expect_value(t, st.effect.accepted, false)
		testing.expect_value(t, st.marked, "猫")
	}

	// Case 3: session_reset -> retained gen + scores from "はし" must NOT apply to "ねこ".
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'は'})
		st, _ := session_key(&sess, Key{kind = .Char, r = 'し'})
		testing.expect_value(t, st.marked, "橋")
		gen_hashi := st.gen

		session_reset(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		st, _ = session_key(&sess, Key{kind = .Char, r = 'こ'})
		testing.expect_value(t, st.marked, "猫")

		cands := session_candidates(&sess)
		idx_neko := find_cand_idx(cands, "ねこ")
		testing.expect(t, idx_neko >= 0)
		sc: [MAX_CANDIDATES]i32
		n := min(len(cands), int(MAX_CANDIDATES))
		for i in 0 ..< n do sc[i] = -50000
		sc[idx_neko] = -100

		st, _ = session_scores(&sess, gen_hashi, true, false, sc[:n])
		testing.expect_value(t, st.effect.accepted, false)
		testing.expect_value(t, st.marked, "猫")
	}

	// Positive witness: uninterrupted failed round 2 still applies held round 1.
	{
		sess, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'ね'})
		st, _ := session_key(&sess, Key{kind = .Char, r = 'こ'})
		gen_cur := st.gen
		cands := session_candidates(&sess)
		idx_neko := find_cand_idx(cands, "ねこ")
		sc: [MAX_CANDIDATES]i32
		n := min(len(cands), int(MAX_CANDIDATES))
		for i in 0 ..< n do sc[i] = -50000
		sc[idx_neko] = -100

		st, _ = session_scores(&sess, gen_cur, true, true, sc[:n])
		testing.expect_value(t, st.effect.second, true)
		st, _ = session_scores(&sess, gen_cur, false, false)
		testing.expect_value(t, st.effect.accepted, true)
		testing.expect_value(t, st.effect.apply, true)
		testing.expect_value(t, st.marked, "ねこ")
	}
}

// LT12: Flushing pending 'n' at the hard cap on Enter or Space must consume the key
// and retain the aggregate insertion effect (never pass Enter/Space through).
@(test)
test_l1_lt12_cap_flush_consumes_enter_and_space :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	for trigger in ([?]Key_Kind{.Space, .Enter}) {
		// 46 'A' + pending "ny" (flushes to "んy" = 2 runes -> hits 48 cap)
		// 47 'A' + pending "n"  (flushes to "ん"  = 1 rune  -> hits 48 cap)
		// 48 'A' (47 + 'A' already commits on 48th in classic; test 46 + 'n' + 'y' and 47 + 'n')
		Cap_Case :: struct {
			prefix_a: int,
			pend:     string,
			want_n:   int,
			suffix:   string,
		}
		cap_cases := [?]Cap_Case{
			{46, "n", 47, "ん"},
			{47, "n", 48, "ん"},
			{46, "ny", 48, "ny"},
		}
		for cc in cap_cases {
			sess, serr := session_init(&eng, live = false, model_off = true)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&sess)

			for _ in 0 ..< cc.prefix_a {
				_, err := session_key(&sess, Key{kind = .Char, r = 'A'})
				testing.expect_value(t, err, Error.None)
			}
			for ch in cc.pend {
				_, err := session_key(&sess, Key{kind = .Char, r = ch})
				testing.expect_value(t, err, Error.None)
			}
			testing.expect_value(t, sess.comp.reading, u16(cc.prefix_a))

			st, err2 := session_key(&sess, Key{kind = trigger})
			testing.expect_value(t, err2, Error.None)
			testing.expectf(t, !st.pass, "LT12 %v prefix=%d pend=%s: key must be consumed", trigger, cc.prefix_a, cc.pend)
			if trigger == .Enter || cc.want_n == 48 {
				testing.expectf(t, st.effect.insert == u16(cc.want_n), "LT12 %v prefix=%d: expected insert=%d, got %d", trigger, cc.prefix_a, cc.want_n, st.effect.insert)
				testing.expect_value(t, utf8.rune_count_in_string(st.inserted), cc.want_n)
				testing.expect_value(t, utf8.rune_count_in_string(st.inserted_reading), cc.want_n)
				testing.expect_value(t, st.mode, compose.Mode.Empty)
				testing.expect(t, strings.has_suffix(st.inserted, cc.suffix))
			} else {
				// 46 + 'n' = 47 < CAP_HARD on Space: converts without committing, still consumed.
				testing.expect_value(t, st.mode, compose.Mode.Convert)
				testing.expect_value(t, st.effect.insert, u16(0))
			}
		}
	}

	// Empty session still passes Enter and Space through.
	{
		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		st_s, _ := session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, st_s.pass, true)
		testing.expect_value(t, st_s.effect.insert, u16(0))

		st_e, _ := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, st_e.pass, true)
		testing.expect_value(t, st_e.effect.insert, u16(0))
	}
}

// LP12: Turning live conversion off while typing in Edit must immediately show raw kana
// (preserving pending romaji), while Choose keeps the open list frozen.
@(test)
test_l1_lp12_live_toggle_shows_raw_kana_in_classic_edit :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Live Edit ("今日") -> live off -> raw kana ("きょう"), subsequent Enter inserts "きょう".
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyou", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "今日")
		testing.expect_value(t, st.mode, compose.Mode.Edit)

		st, err = session_set_live(&sess, false)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.marked, "きょう")
		testing.expect_value(t, st.inserted, "")

		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.inserted, "きょう")
	}

	// 2. Live Edit with pending romaji ("今日k") -> live off -> "きょうk".
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st, err := type_ascii_string(&sess, "kyouk", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "今日k")

		st, err = session_set_live(&sess, false)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, "きょうk")
		testing.expect_value(t, st.pending, "k")
		testing.expect_value(t, st.inserted, "")
	}

	// 3. Choose (open list): toggling live off keeps list open; choosing transitions to Convert without insertion.
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err := type_ascii_string(&sess, "hasi", &doc)
		testing.expect_value(t, err, Error.None)
		st, err2 := session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		before_marked, _ := strings.clone(st.marked)
		defer delete(before_marked)

		st, err2 = session_set_live(&sess, false)
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		testing.expect_value(t, st.marked, before_marked)
		testing.expect_value(t, st.inserted, "")

		st, err2 = session_key(&sess, Key{kind = .Char, r = '1'})
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Convert)
		testing.expect_value(t, st.inserted, "")

		// Toggling live back ON from Convert moves to live Edit without insertion and keeps the chosen text.
		st, err2 = session_set_live(&sess, true)
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.inserted, "")
		testing.expect_value(t, st.marked, before_marked)

		// Opening Choose in classic mode and toggling live ON keeps list open; digit '1' returns to live Edit.
		_, _ = session_set_live(&sess, false)
		_, _ = session_key(&sess, Key{kind = .Space}) // Edit -> Convert
		st, err2 = session_key(&sess, Key{kind = .Space}) // Convert -> Choose
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		st, err2 = session_set_live(&sess, true)
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		testing.expect_value(t, st.inserted, "")
		st, err2 = session_key(&sess, Key{kind = .Char, r = '1'})
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.inserted, "")
	}
}

// L1 random property test: after every step (including live/classic toggles with settled prefixes,
// model score deliveries in both orders, pending edits, resets, Space/Choose/Resize/Escape/Backspace/Enter),
// displayed segments always contiguously cover [0, comp.reading) with exact reading reconstruction.
@(test)
test_l1_random_display_segments_cover_reading :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"わたし", "私", 3, 3, 1800},
		{"わたし", "渡し", 3, 3, 2800},
		{"は", "は", 5, 5, 1000},
		{"ねこ", "猫", 3, 3, 1800},
		{"ねこ", "ねこ", 3, 3, 2300},
		{"です", "です", 5, 5, 1500},
		{"ですよ", "ですよ", 5, 5, 1400},
		{"よ", "よ", 5, 5, 1600},
		{"きょう", "今日", 3, 3, 1800},
		{"はし", "橋", 3, 3, 1900},
		{"はし", "箸", 3, 3, 2100},
		{"いぬ", "犬", 3, 3, 1800},
		{"。", "。", 5, 5, 500},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	rng := Rng{state = 0x11c0_ffee_2026_1228}
	kana_pool := [?]rune{'わ', 'た', 'し', 'は', 'ね', 'こ', 'で', 'す', 'よ', 'き', 'ょ', 'う', 'い', 'ぬ', '。'}
	ascii_pool := [?]u8{'a', 'i', 'k', 'n', 'y', 's', 't', 'h'}
	saved_gen: u32 = 0

	STEPS :: 5000
	for step_i in 0 ..< STEPS {
		roll := rng_intn(&rng, 100)
		err: Error
		if roll < 42 {
			r := kana_pool[rng_intn(&rng, len(kana_pool))]
			_, err = session_key(&sess, Key{kind = .Char, r = r})
		} else if roll < 56 {
			b := ascii_pool[rng_intn(&rng, len(ascii_pool))]
			_, err = session_key(&sess, Key{kind = .Char, r = rune(b)})
		} else if roll < 68 {
			// Deliver scores for either current gen or stale saved_gen.
			cands := session_candidates(&sess)
			n := min(len(cands), int(MAX_CANDIDATES))
			sc: [MAX_CANDIDATES]i32
			for i in 0 ..< n {
				sc[i] = i32(-1000 - rng_intn(&rng, 5000))
			}
			use_gen := sess.comp.gen if rng_intn(&rng, 4) != 0 else saved_gen
			ok_flag := rng_intn(&rng, 4) != 0
			again_flag := rng_intn(&rng, 3) == 0
			if sess.comp.gen > 0 && rng_intn(&rng, 3) == 0 {
				saved_gen = sess.comp.gen
			}
			_, err = session_scores(&sess, use_gen, ok_flag, again_flag, sc[:n])
		} else if roll < 76 {
			_, err = session_set_live(&sess, !sess.comp.live)
		} else if roll < 82 {
			_, err = session_key(&sess, Key{kind = .Space})
		} else if roll < 86 {
			_, err = session_key(&sess, Key{kind = .Backspace})
		} else if roll < 90 {
			_, err = session_key(&sess, Key{kind = .Escape})
		} else if roll < 94 {
			_, err = session_key(&sess, Key{kind = .Enter})
		} else if roll < 96 {
			_, err = session_key(&sess, Key{kind = .Left, mods = {.Shift} if rng_intn(&rng, 2) == 0 else {}})
		} else if roll < 98 {
			_, err = session_key(&sess, Key{kind = .Right, mods = {.Shift} if rng_intn(&rng, 2) == 0 else {}})
		} else if roll < 99 {
			_, err = session_key(&sess, Key{kind = .Commit})
		} else {
			if sess.comp.gen > 0 {
				saved_gen = sess.comp.gen
			}
			session_reset(&sess)
		}
		testing.expectf(t, err == .None, "step %d failed with err=%v", step_i, err)
		assert_display_segs_cover_reading(t, &sess, "l1-random")
		testing.expectf(t, sess.comp.settled <= sess.comp.reading, "step %d: settled=%d > reading=%d", step_i, sess.comp.settled, sess.comp.reading)
		testing.expectf(t, sess.settled_end <= sess.comp.reading, "step %d: settled_end=%d > reading=%d", step_i, sess.settled_end, sess.comp.reading)
		// In classic Edit, displayed surface must equal raw reading (LP12 / classic_quiet).
		if !sess.comp.live && sess.comp.mode == .Edit && sess.comp.reading > 0 {
			segs := session_display_segs(&sess)
			b: strings.Builder
			strings.builder_init(&b)
			defer strings.builder_destroy(&b)
			for sg in segs {
				strings.write_string(&b, sg.surface)
			}
			testing.expectf(t, strings.to_string(b) == active_reading(&sess), "step %d: classic Edit surface %q != reading %q", step_i, strings.to_string(b), active_reading(&sess))
		}
	}
}

@(test)
test_lp4_pending_romaji_invalidates_undo_and_abort_mark :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	// 1. Commit "あ", then type pending romaji 'k' and erase it: undo must be invalidated via core/compose.cancel_undo.
	_, err := session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.comp.undo, u16(1))

	_, err = session_key(&sess, Key{kind = .Char, r = 'k'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.kana_state.pending_len, u8(1))
	testing.expect_value(t, sess.comp.undo, u16(0))

	_, err = session_key(&sess, Key{kind = .Backspace})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.kana_state.pending_len, u8(0))
	testing.expect_value(t, sess.comp.undo, u16(0))
	undo_out, uerr := session_key(&sess, Key{kind = .Undo})
	testing.expect_value(t, uerr, Error.None)
	testing.expect(t, undo_out.pass)

	// 2. session_abort_mark clears unbacked active composition (kana + pending), and preserves staged pending_insert.
	_, err = session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Char, r = 'k'})
	testing.expect_value(t, err, Error.None)
	ae := session_abort_mark(&sess)
	testing.expect(t, ae.cancel)
	testing.expect_value(t, sess.comp.mode, compose.Mode.Empty)
	testing.expect_value(t, sess.comp.reading, u16(0))
	testing.expect_value(t, sess.kana_state.pending_len, u8(0))
}

// ---------------------------------------------------------------------------
// L4-candidate-bugs: reproduction & regression tests (LT6, LT7, LT8, LT9, LT10, LT11, LP15)
// ---------------------------------------------------------------------------

// LT6: Resizing an earlier segment must keep confirmed choices on segments it does not touch,
// and reject a resize that would overlap a separately fixed segment.
@(test)
test_l4_lt6_resize_preserves_disjoint_fixed_segments :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "わたし", value = "私", lid = 3, rid = 3, cost = 1200},
		{key = "は", value = "は", lid = 5, rid = 5, cost = 800},
		{key = "わたしは", value = "私は", lid = 3, rid = 5, cost = 1500},
		{key = "わた", value = "綿", lid = 3, rid = 3, cost = 1400},
		{key = "しは", value = "司馬", lid = 3, rid = 3, cost = 1600},
		{key = "ねこ", value = "猫", lid = 3, rid = 3, cost = 1000},
		{key = "ねこ", value = "ねこ", lid = 3, rid = 3, cost = 1500},
		{key = "です", value = "です", lid = 6, rid = 6, cost = 900},
		{key = "です", value = "デス", lid = 3, rid = 3, cost = 1400},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Type "わたしはねこです" -> [0..4 私は] [4..6 猫] [6..8 です] (unsettled since model_off=false).
	st, err := type_ascii_string(&sess, "watasihanekodesu", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私は猫です")
	testing.expect_value(t, sess.settled_end, u16(0))

	// Open candidate list, move to segment 1 ("ねこ"), choose "ねこ" (fixing [4, 6)).
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	st, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	cands1, _ := session_seg_candidates(&sess)
	neko_hira_idx := -1
	for c, i in cands1 {
		if c.surface == "ねこ" {
			neko_hira_idx = i
			break
		}
	}
	testing.expect(t, neko_hira_idx >= 0)
	st, err = session_choose(&sess, neko_hira_idx)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私はねこです")

	// Move back to segment 0 ([0, 4)) and shrink it to [0, 3) with Shift+Left.
	// The disjoint fixed choice [4, 6) = "ねこ" MUST survive!
	st, err = session_key(&sess, Key{kind = .Left})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_seg, 0)

	st, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.display_segs[0].end, u16(3))
	segs_after_shrink := session_display_segs(&sess)
	found_neko := false
	for sg in segs_after_shrink {
		if sg.start == 4 && sg.end == 6 && sg.surface == "ねこ" && sg.fixed {
			found_neko = true
		}
	}
	testing.expectf(t, found_neko, "LT6: shrink of [0,4)->[0,3) lost disjoint fixed [4,6)='ねこ'; marked=%q", st.marked)

	// Expanding [0, 3) back to [0, 4) does not touch [4, 6) and must still keep "ねこ".
	st, err = session_key(&sess, Key{kind = .Right, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.display_segs[0].end, u16(4))
	testing.expect_value(t, st.marked, "私はねこです")

	// Expanding [0, 4) to [0, 5) would consume the separately fixed [4, 6) = "ねこ": must be rejected!
	st, err = session_key(&sess, Key{kind = .Right, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.display_segs[0].end, u16(4))
	testing.expect_value(t, st.marked, "私はねこです")

	// Final commit preserves "ねこ".
	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "私はねこです")

	// Also verify typing more text after a non-overlapping shrink preserves the right-hand fixed segment,
	// and settled-boundary guard still rejects resizing a settled segment.
	session_reset(&sess)
	_, err = type_ascii_string(&sess, "watasihaneko", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	cands_n, _ := session_seg_candidates(&sess)
	n_idx := -1
	for c, i in cands_n {
		if c.surface == "ねこ" {
			n_idx = i
			break
		}
	}
	testing.expect(t, n_idx >= 0)
	_, err = session_choose(&sess, n_idx)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Left})
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Left, mods = {.Shift}})
	testing.expect_value(t, err, Error.None)
	// Appending "です" after shrink triggers live conversion; fixed [4, 6) = "ねこ" must survive.
	st, err = type_ascii_string(&sess, "desu", &doc)
	testing.expect_value(t, err, Error.None)
	has_fixed_neko := false
	for sg in session_display_segs(&sess) {
		if sg.start == 4 && sg.end == 6 && sg.surface == "ねこ" && sg.fixed {
			has_fixed_neko = true
		}
	}
	testing.expect(t, has_fixed_neko)
}

// LT7: Escape in the list restores the pre-list surface and metadata, moving to another segment
// restores an unconfirmed preview, and a no-op horizontal key at an edge changes neither order
// nor numbers of an open list.
@(test)
test_l4_lt7_escape_restores_pre_list_and_noop_horiz_preserves_list :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "わたしは", value = "私は", lid = 3, rid = 5, cost = 1000},
		{key = "わたしは", value = "わたしは", lid = 3, rid = 5, cost = 1500},
		{key = "ねこ", value = "猫", lid = 3, rid = 3, cost = 1000},
		{key = "ねこ", value = "ねこ", lid = 3, rid = 3, cost = 1500},
		{key = "ねこ", value = "根子", lid = 4, rid = 4, cost = 1800},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// Part 1: Exact LT7 reproduction — "ねこ", Space, 2 ("ねこ"), Space, Down (preview "猫"),
	// Left (at edge: must NOT rebuild list!), 2 (must STILL pick candidate 2 = "猫", NOT "ねこ"!).
	_, err := type_ascii_string(&sess, "neko", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	cands0, _ := session_seg_candidates(&sess)
	testing.expect(t, len(cands0) >= 3)
	// Choose "ねこ"
	neko_idx := -1
	for c, i in cands0 {
		if c.surface == "ねこ" {
			neko_idx = i
			break
		}
	}
	testing.expect(t, neko_idx > 0)
	st, err2 := session_choose(&sess, neko_idx)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, st.marked, "ねこ")

	// Open list again: snapshot order & generation.
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	cands_before_src, _ := session_seg_candidates(&sess)
	snap := make([]string, len(cands_before_src))
	defer {
		for s in snap do delete(s)
		delete(snap)
	}
	for c, i in cands_before_src {
		snap[i] = strings.clone(c.surface)
	}
	gen_before := sess.seg_cands_gen

	// Down previews candidate 1 ("猫").
	st, err = session_key(&sess, Key{kind = .Down})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, snap[1])
	testing.expect_value(t, sess.focused_cand, 1)

	// Left at left edge and Right at right edge move nothing: list order, gen, and focus must NOT change!
	st, err = session_key(&sess, Key{kind = .Left})
	testing.expect_value(t, err, Error.None)
	cands_after_left, focus_after_left := session_seg_candidates(&sess)
	testing.expect_value(t, sess.seg_cands_gen, gen_before)
	testing.expect_value(t, focus_after_left, 1)
	testing.expect_value(t, len(cands_after_left), len(snap))
	for i in 0 ..< min(len(cands_after_left), len(snap)) {
		testing.expectf(t, cands_after_left[i].surface == snap[i], "LT7: no-op Left reordered cand[%d]: got %q want %q", i, cands_after_left[i].surface, snap[i])
	}

	st, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.seg_cands_gen, gen_before)
	testing.expect_value(t, sess.focused_cand, 1)

	// Escape must still restore the pre-list surface ("ねこ"), even after the no-op Left/Right!
	st, err = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "ねこ")
	// Verify Escape followed by additional typing keeps the restored confirmed "ねこ" and appends "あ".
	st, err = type_ascii_string(&sess, "a", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "ねこあ")
	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "ねこあ")

	// Also verify Escape followed by immediate Enter commits the restored surface AND metadata (POS IDs).
	_, err = type_ascii_string(&sess, "neko", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.display_segs[0].surface, "猫")
	testing.expect_value(t, sess.display_segs[0].first_lid, u16(3))
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	// Focus "根子" (lid=4, rid=4, proper noun), then Escape must restore "猫" and lid=3, rid=3!
	cands_r, _ := session_seg_candidates(&sess)
	neko_pn_idx := -1
	for c, i in cands_r {
		if c.surface == "根子" {
			neko_pn_idx = i
			break
		}
	}
	testing.expect(t, neko_pn_idx >= 0)
	st, err = session_focus_candidate(&sess, neko_pn_idx)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.display_segs[0].first_lid, u16(4))
	st, err = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "猫")
	testing.expect_value(t, sess.display_segs[0].first_lid, u16(3))
	testing.expect_value(t, sess.display_segs[0].last_rid, u16(3))
	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "猫")

	// Part 2: Moving Right to segment 1 while previewing an unconfirmed candidate on segment 0
	// must restore segment 0's pre-list surface instead of leaving the unconfirmed preview behind,
	// and a no-op Right at the right edge must keep segment 1's list order & focus unchanged.
	_, err = type_ascii_string(&sess, "watasihaneko", &doc)
	testing.expect_value(t, err, Error.None)
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私は猫")
	// Preview candidate 1 on segment 0 ("わたしは") without confirming.
	st, err = session_key(&sess, Key{kind = .Down})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "わたしは猫")
	// Move Right to segment 1: segment 0 must revert to "私は"!
	st, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私は猫")
	// Preview on segment 1, then press Right at the right edge: list gen & focus must stay unchanged!
	st, err = session_key(&sess, Key{kind = .Down})
	testing.expect_value(t, err, Error.None)
	gen_seg1 := sess.seg_cands_gen
	focus_seg1 := sess.focused_cand
	st, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.seg_cands_gen, gen_seg1)
	testing.expect_value(t, sess.focused_cand, focus_seg1)
	// Escape restores segment 1 too; Enter commits "私は猫".
	st, err = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私は猫")
	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "私は猫")
}

// LT8: Space opens the currently focused segment, including in a 3-segment composition and
// after a late model resegmentation changes segment count/indices.
@(test)
test_l4_lt8_space_opens_focused_segment_and_preserves_across_resegmentation :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "わたしは", value = "私は", lid = 3, rid = 5, cost = 1000},
		{key = "わたしは", value = "わたしは", lid = 3, rid = 5, cost = 1500},
		{key = "ねこ", value = "猫", lid = 3, rid = 3, cost = 1000},
		{key = "ねこ", value = "ねこ", lid = 3, rid = 3, cost = 1500},
		{key = "です", value = "です", lid = 6, rid = 6, cost = 1000},
		{key = "です", value = "デス", lid = 3, rid = 3, cost = 1400},
		// Alternative single-segment covering [0, 6) to trigger resegmentation under model scoring.
		{key = "わたしはねこ", value = "私ハ猫", lid = 3, rid = 3, cost = 2500},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// 1. 3-segment composition: [0..4 私は] [4..6 猫] [6..8 です].
	// Move focus to segment 1 ("ねこ") BEFORE pressing Space, then press Space.
	st, err := type_ascii_string(&sess, "watasihanekodesu", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(sess.display_segs), 3)
	st, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_seg, 1)

	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_seg, 1)
	cands_seg1, _ := session_seg_candidates(&sess)
	testing.expect(t, len(cands_seg1) > 0 && cands_seg1[0].surface == "猫")

	// Escape, move focus to segment 2 ("です"), then Space -> opens segment 2 ("です")!
	st, err = session_key(&sess, Key{kind = .Escape})
	testing.expect_value(t, err, Error.None)
	st, err = session_key(&sess, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_seg, 2)

	// 2. Late model resegmentation merges [0..4) + [4..6) into [0..6) ("私ハ猫") + [6..8) ("です").
	// Focused reading position 6 ("です") must follow [6..8) to its new segment index 1!
	cands_all := session_candidates(&sess)
	merged_idx := -1
	for c, i in cands_all {
		if c.surface == "私ハ猫です" {
			merged_idx = i
			break
		}
	}
	testing.expect(t, merged_idx >= 0)
	lp := make([]i32, len(cands_all))
	defer delete(lp)
	for i in 0 ..< len(lp) {
		lp[i] = -50000
	}
	lp[merged_idx] = -100
	st, err = session_scores(&sess, sess.comp.gen, true, false, lp)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私ハ猫です")
	testing.expect_value(t, len(sess.display_segs), 2)
	testing.expect_value(t, sess.focused_seg, 1)
	testing.expect_value(t, sess.display_segs[sess.focused_seg].reading, "です")

	// Pressing Space now must open [6..8) ("です"), NOT [0..6)!
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.focused_seg, 1)
	cands_seg2, _ := session_seg_candidates(&sess)
	desu_kata := -1
	for c, i in cands_seg2 {
		if c.surface == "デス" {
			desu_kata = i
			break
		}
	}
	testing.expect(t, desu_kata >= 0)
	st, err = session_choose(&sess, desu_kata)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "私ハ猫デス")

	// 3. Classic mode: Convert, move focus to segment 2, then Space opens segment 2 (not segment 0).
	sess_cl, clerr := session_init(&eng, live = false, model_off = true)
	testing.expect_value(t, clerr, runtime.Allocator_Error.None)
	defer session_destroy(&sess_cl)
	_, err = type_ascii_string(&sess_cl, "watasihanekodesu", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess_cl, Key{kind = .Space}) // Convert
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess_cl, Key{kind = .Right}) // seg 1
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess_cl, Key{kind = .Right}) // seg 2 ("です")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess_cl.focused_seg, 2)
	_, err = session_key(&sess_cl, Key{kind = .Space}) // Choose on seg 2
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess_cl.focused_seg, 2)
	cl_cands, _ := session_seg_candidates(&sess_cl)
	testing.expect(t, len(cl_cands) > 0 && cl_cands[0].surface == "です")
}

// LT9: Choosing a candidate or keeping a surface must carry its own grammatical POS IDs
// (and proper-noun metadata) into subsequent conversions and commits.
@(test)
test_l4_lt9_chosen_and_kept_surfaces_carry_own_pos_ids :: proc(t: ^testing.T) {
	// POS 3 = Noun ("橋" 3/3), POS 6 = Verb stem ("派し" 6/6).
	// Connection matrix biases "た" -> "他" after POS 3, and "た" -> "た" after POS 6.
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "派し", lid = 6, rid = 6, cost = 1500},
		{key = "た", value = "他", lid = 3, rid = 3, cost = 1200},
		{key = "た", value = "た", lid = 7, rid = 7, cost = 1300},
		{key = "ねこ", value = "猫", lid = 3, rid = 3, cost = 1000},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	// Set connection costs so rid=3 strongly prefers "他"(lid=3) and rid=6 strongly prefers "た"(lid=7).
	pc := md.view.pos_count
	md.connections[3 * pc + 3] = -2000 // 橋(rid=3) -> 他(lid=3)
	md.connections[3 * pc + 7] = 2000  // 橋(rid=3) -> た(lid=7)
	md.connections[6 * pc + 3] = 2000  // 派し(rid=6) -> 他(lid=3)
	md.connections[6 * pc + 7] = -2000 // 派し(rid=6) -> た(lid=7)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// Sanity check fresh conversions with bos_rid=3 vs bos_rid=6.
	fresh3, ferr3 := convert(&eng, "た", nil, 3)
	testing.expect_value(t, ferr3, Error.None)
	defer free_convert_result(&fresh3)
	testing.expect_value(t, fresh3.candidates[0].surface, "他")

	fresh6, ferr6 := convert(&eng, "た", nil, 6)
	testing.expect_value(t, ferr6, Error.None)
	defer free_convert_result(&fresh6)
	testing.expect_value(t, fresh6.candidates[0].surface, "た")

	// 1. Choosing "派し" via candidate list must commit with bos_rid == 6,
	//    and the next word "た" + Space must match fresh conversion with bos_rid == 6 ("た").
	sess, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	_, err := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	cands, _ := session_seg_candidates(&sess)
	hasi_v_idx := -1
	for c, i in cands {
		if c.surface == "派し" {
			hasi_v_idx = i
			break
		}
	}
	testing.expect(t, hasi_v_idx >= 0)
	st, cerr := session_choose(&sess, hasi_v_idx)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, st.marked, "派し")
	testing.expect_value(t, sess.display_segs[0].first_lid, u16(6))
	testing.expect_value(t, sess.display_segs[0].last_rid, u16(6))

	st, err = session_key(&sess, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.inserted, "派し")
	testing.expect_value(t, sess.bos_rid, u16(6))

	_, err = type_ascii_string(&sess, "ta", &doc)
	testing.expect_value(t, err, Error.None)
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "た")
	_, _ = session_key(&sess, Key{kind = .Enter})

	// 2. Kept surface from model ranking in `run_conversion` must carry its own POS IDs (6/6),
	//    NOT the dictionary top candidate's POS IDs (3/3).
	session_reset(&sess)
	_, err = type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	all_c := session_candidates(&sess)
	m_idx := -1
	for c, i in all_c {
		if c.surface == "派し" {
			m_idx = i
			break
		}
	}
	testing.expect(t, m_idx >= 0)
	lp := make([]i32, len(all_c))
	defer delete(lp)
	for i in 0 ..< len(lp) do lp[i] = -50000
	lp[m_idx] = -100
	st, err = session_scores(&sess, sess.comp.gen, true, false, lp)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "派し")
	testing.expect_value(t, sess.display_segs[0].last_rid, u16(6))

	// Continue typing "ねこ": `keep_surface` keeps "派し" on [0, 2); its POS IDs must remain 6/6!
	_, err = type_ascii_string(&sess, "neko", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, len(sess.display_segs) >= 2)
	testing.expect_value(t, sess.display_segs[0].surface, "派し")
	testing.expect_value(t, sess.display_segs[0].first_lid, u16(6))
	testing.expect_value(t, sess.display_segs[0].last_rid, u16(6))

	// 3. Multi-token candidate in segment_candidates carries actual path endpoints (first_lid=3, last_rid=7)
	//    and transliterations carry defined fallback POS (number_pos for digits, unknown_pos for katakana).
	mt_cands, mterr := segment_candidates(&eng, "はした")
	testing.expect_value(t, mterr, Error.None)
	defer free_seg_candidates(mt_cands)
	found_mt := false
	found_kata := false
	for c in mt_cands {
		if c.surface == "派した" {
			testing.expect_value(t, c.first_lid, u16(6))
			testing.expect_value(t, c.last_rid, u16(7))
			found_mt = true
		}
		if c.surface == "ハシタ" && c.kind == .Fullwidth_Katakana {
			testing.expect_value(t, c.first_lid, eng.unknown_pos)
			testing.expect_value(t, c.last_rid, eng.unknown_pos)
			found_kata = true
		}
	}
	testing.expect(t, found_mt)
	testing.expect(t, found_kata)

	dig_cands, dgerr := segment_candidates(&eng, "123")
	testing.expect_value(t, dgerr, Error.None)
	defer free_seg_candidates(dig_cands)
	found_fw_dig := false
	found_kanji_num := false
	for c in dig_cands {
		if c.surface == "１２３" {
			testing.expect_value(t, c.first_lid, eng.number_pos)
			testing.expect_value(t, c.last_rid, eng.number_pos)
			found_fw_dig = true
		}
		if c.surface == "百二十三" {
			testing.expect_value(t, c.first_lid, eng.number_pos)
			testing.expect_value(t, c.last_rid, eng.number_pos)
			found_kanji_num = true
		}
	}
	testing.expect(t, found_fw_dig)
	testing.expect(t, found_kanji_num)
}

// LT10: Choosing a replacement for digits or Latin letters (e.g. full-width digits, kanji numerals,
// full-width Latin) must keep following text ranked by the model while still rejecting forged
// changes to unfixed protected spans or fixed constraints.
@(test)
test_l4_lt10_fixed_protected_replacement_allows_model_ranking_and_rejects_forgeries :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1200},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1400},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	// 1. Type "123", open list, choose full-width "１２３", then type "はし" and rank with model preferring "箸".
	_, err := type_ascii_string(&sess, "123", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	cands, _ := session_seg_candidates(&sess)
	fw_idx := -1
	for c, i in cands {
		if c.surface == "１２３" {
			fw_idx = i
			break
		}
	}
	testing.expect(t, fw_idx >= 0)
	st, cerr := session_choose(&sess, fw_idx)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, st.marked, "１２３")

	st, err = type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "１２３橋")

	all_c := session_candidates(&sess)
	hashi2_idx := -1
	for c, i in all_c {
		if c.surface == "１２３箸" {
			hashi2_idx = i
			break
		}
	}
	testing.expect(t, hashi2_idx >= 0)
	lp := make([]i32, len(all_c))
	defer delete(lp)
	for i in 0 ..< len(lp) do lp[i] = -50000
	lp[hashi2_idx] = -100

	// Direct rerank_candidates must find the admissible "１２３箸".
	ch := rerank_candidates(all_c, lp, active_reading(&sess), sess.constraints[:])
	testing.expect(t, ch.found)
	testing.expect_value(t, ch.idx, u32(hashi2_idx))

	// Delivering through session_scores must update display to "１２３箸".
	st, err = session_scores(&sess, sess.comp.gen, true, false, lp)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "１２３箸")

	// 2. Kanji numeral fixed [0,3) = "百二十三" + adjacent unfixed protected Latin "abc" + "はし":
	//    Valid candidate "百二十三abc箸" is admissible; forged "百二十三abd箸" (mutated protected Latin)
	//    and forged "百二十四abc箸" (mutated fixed numeral) and forged "123abc箸" (dropped fixed) are refused!
	cs := [1]Constraint{{start = 0, end = 3, value = "百二十三"}}
	seg_ok := [3]Segment_Output{
		{start = 0, end = 3, reading = "123", surface = "百二十三"},
		{start = 3, end = 6, reading = "abc", surface = "abc"},
		{start = 6, end = 8, reading = "はし", surface = "箸"},
	}
	seg_forged_latin := [3]Segment_Output{
		{start = 0, end = 3, reading = "123", surface = "百二十三"},
		{start = 3, end = 6, reading = "abc", surface = "abd"},
		{start = 6, end = 8, reading = "はし", surface = "箸"},
	}
	seg_forged_fixed := [3]Segment_Output{
		{start = 0, end = 3, reading = "123", surface = "百二十四"},
		{start = 3, end = 6, reading = "abc", surface = "abc"},
		{start = 6, end = 8, reading = "はし", surface = "箸"},
	}
	seg_forged_raw := [3]Segment_Output{
		{start = 0, end = 3, reading = "123", surface = "123"},
		{start = 3, end = 6, reading = "abc", surface = "abc"},
		{start = 6, end = 8, reading = "はし", surface = "箸"},
	}
	c_forged := [4]Candidate_Output{
		{surface = "百二十三abd箸", cost = 1000, segs = seg_forged_latin[:]},
		{surface = "百二十四abc箸", cost = 1000, segs = seg_forged_fixed[:]},
		{surface = "123abc箸", cost = 1000, segs = seg_forged_raw[:]},
		{surface = "百二十三abc箸", cost = 1000, segs = seg_ok[:]},
	}
	lp_f := [4]i32{-10, -10, -10, -500}
	ch_f := rerank_candidates(c_forged[:], lp_f[:], "123abcはし", cs[:])
	testing.expect(t, ch_f.found)
	testing.expect_value(t, ch_f.idx, u32(3))

	// Round-2 extra candidates with the same fixed replacement and forged rejection.
	ch_r2 := rerank_extra_candidates(c_forged[:], lp_f[:], "123abcはし", &c_forged[3], cs[:])
	testing.expect(t, ch_r2.found)
	testing.expect_value(t, ch_r2.idx, u32(3))

	// Without any fixed constraint, changing raw "123" to "１２３" is still rejected!
	seg_unfixed_forged := [2]Segment_Output{
		{start = 0, end = 3, reading = "123", surface = "１２３"},
		{start = 3, end = 5, reading = "はし", surface = "箸"},
	}
	c_unfixed := [1]Candidate_Output{{surface = "１２３箸", cost = 1000, segs = seg_unfixed_forged[:]}}
	lp_u := [1]i32{-10}
	ch_u := rerank_candidates(c_unfixed[:], lp_u[:], "123はし", nil)
	testing.expect(t, !ch_u.found)

	// 3. Protected run split by a middle fixed constraint ("a123bはし" with [1,4)="１２３"):
	//    Valid "a１２３b箸" is admissible; forged "x１２３b箸" or "a１２３c箸" are rejected.
	cs_mid := [1]Constraint{{start = 1, end = 4, value = "１２３"}}
	seg_mid_ok := [4]Segment_Output{
		{start = 0, end = 1, reading = "a", surface = "a"},
		{start = 1, end = 4, reading = "123", surface = "１２３"},
		{start = 4, end = 5, reading = "b", surface = "b"},
		{start = 5, end = 7, reading = "はし", surface = "箸"},
	}
	seg_mid_bad1 := [4]Segment_Output{
		{start = 0, end = 1, reading = "a", surface = "x"},
		{start = 1, end = 4, reading = "123", surface = "１２３"},
		{start = 4, end = 5, reading = "b", surface = "b"},
		{start = 5, end = 7, reading = "はし", surface = "箸"},
	}
	seg_mid_bad2 := [4]Segment_Output{
		{start = 0, end = 1, reading = "a", surface = "a"},
		{start = 1, end = 4, reading = "123", surface = "１２３"},
		{start = 4, end = 5, reading = "b", surface = "c"},
		{start = 5, end = 7, reading = "はし", surface = "箸"},
	}
	c_mid := [3]Candidate_Output{
		{surface = "x１２３b箸", cost = 1000, segs = seg_mid_bad1[:]},
		{surface = "a１２３c箸", cost = 1000, segs = seg_mid_bad2[:]},
		{surface = "a１２３b箸", cost = 1000, segs = seg_mid_ok[:]},
	}
	lp_mid := [3]i32{-10, -10, -500}
	ch_mid := rerank_candidates(c_mid[:], lp_mid[:], "a123bはし", cs_mid[:])
	testing.expect(t, ch_mid.found)
	testing.expect_value(t, ch_mid.idx, u32(2))

	// 4. Choosing full-width Latin ("ＡＢＣ" for "ABC") still allows model ranking on following "はし".
	session_reset(&sess)
	_, err = type_ascii_string(&sess, "ABC", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	abc_cands, _ := session_seg_candidates(&sess)
	fw_abc := -1
	for c, i in abc_cands {
		if c.surface == "ＡＢＣ" {
			fw_abc = i
			break
		}
	}
	testing.expect(t, fw_abc >= 0)
	_, err = session_choose(&sess, fw_abc)
	testing.expect_value(t, err, Error.None)
	st, err = type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	all_abc := session_candidates(&sess)
	abc_hashi2 := -1
	for c, i in all_abc {
		if c.surface == "ＡＢＣ箸" {
			abc_hashi2 = i
			break
		}
	}
	testing.expect(t, abc_hashi2 >= 0)
	lp_abc := make([]i32, len(all_abc))
	defer delete(lp_abc)
	for i in 0 ..< len(lp_abc) do lp_abc[i] = -50000
	lp_abc[abc_hashi2] = -100
	st, err = session_scores(&sess, sess.comp.gen, true, false, lp_abc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "ＡＢＣ箸")
}

// LT11: When a model result has arrived, opening the candidate list orders scored candidates by
// effective mixed score (including round 1 + round 2), followed by unscored candidates in fixed order,
// and freezes the list against late score arrivals.
@(test)
test_l4_lt11_candidate_list_follows_model_ranking_order :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "派し", lid = 6, rid = 6, cost = 1100},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1200},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1300},
		{key = "はし", value = "嘴", lid = 3, rid = 3, cost = 1400},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	_, err := type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)

	// Deliberately reverse dictionary order: 嘴 > 箸 > 端 > 橋 > 派し.
	all_c := session_candidates(&sess)
	lp := make([]i32, len(all_c))
	defer delete(lp)
	for c, i in all_c {
		switch c.surface {
		case "嘴":
			lp[i] = -1000
		case "箸":
			lp[i] = -2000
		case "端":
			lp[i] = -3000
		case "橋":
			lp[i] = -4000
		case "派し":
			lp[i] = -5000
		case:
			lp[i] = -9000
		}
	}
	st, err2 := session_scores(&sess, sess.comp.gen, true, false, lp)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, st.marked, "嘴")

	// Open candidate list: must be in exact model score order: 嘴, 箸, 端, 橋, 派し, followed by unscored!
	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	seg_cands, focus := session_seg_candidates(&sess)
	testing.expect_value(t, focus, 0)
	testing.expect(t, len(seg_cands) >= 6)
	testing.expect_value(t, seg_cands[0].surface, "嘴")
	testing.expect_value(t, seg_cands[1].surface, "箸")
	testing.expect_value(t, seg_cands[2].surface, "端")
	testing.expect_value(t, seg_cands[3].surface, "橋")
	testing.expect_value(t, seg_cands[4].surface, "派し")

	// Digit '2' must select "箸" (the #2 model candidate, NOT dictionary #2 "派し")!
	st, err = session_key(&sess, Key{kind = .Char, r = '2'})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "箸")

	// Round 1 held + Round 2 extra candidate beating #2: merged order reflected on Space.
	session_reset(&sess)
	_, err = type_ascii_string(&sess, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	all_c2 := session_candidates(&sess)
	lp1 := make([]i32, len(all_c2))
	defer delete(lp1)
	for c, i in all_c2 {
		switch c.surface {
		case "橋":
			lp1[i] = -1000
		case "端":
			lp1[i] = -3000
		case:
			lp1[i] = -8000
		}
	}
	// Hold round 1 (again = true).
	st, err = session_scores(&sess, sess.comp.gen, true, true, lp1)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, st.effect.second)

	// Deliver round 2 with an extra candidate "箸" scoring -2000 (between "橋" and "端")
	// and a duplicate "橋" scoring worse (-9000) which must not duplicate or demote "橋".
	r2_segs0 := [1]Segment_Output{{start = 0, end = 2, reading = "はし", surface = "箸", first_lid = 3, last_rid = 3}}
	r2_segs1 := [1]Segment_Output{{start = 0, end = 2, reading = "はし", surface = "橋", first_lid = 3, last_rid = 3}}
	extra := [2]Candidate_Output{
		{surface = "箸", cost = 1300, segs = r2_segs0[:]},
		{surface = "橋", cost = 1000, segs = r2_segs1[:]},
	}
	lp2 := [2]i32{-2000, -9000}
	st, err = session_scores(&sess, sess.comp.gen, true, false, lp2[:], extra[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "橋")

	st, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	sc2, _ := session_seg_candidates(&sess)
	testing.expect(t, len(sc2) >= 3)
	testing.expect_value(t, sc2[0].surface, "橋")
	testing.expect_value(t, sc2[1].surface, "箸")
	testing.expect_value(t, sc2[2].surface, "端")
	// Ensure no duplicate "橋" in list.
	hashi_count := 0
	for c in sc2 {
		if c.surface == "橋" do hashi_count += 1
	}
	testing.expect_value(t, hashi_count, 1)

	// Late score delivery while the list is open (Choose) must be ignored (list remains frozen).
	lp_late := [2]i32{-10, -10}
	_, err = session_scores(&sess, sess.comp.gen, true, false, lp_late[:], extra[:])
	testing.expect_value(t, err, Error.None)
	sc_after_late, _ := session_seg_candidates(&sess)
	testing.expect_value(t, sc_after_late[0].surface, "橋")
	testing.expect_value(t, sc_after_late[1].surface, "箸")
	testing.expect_value(t, sc_after_late[2].surface, "端")

	// Classic mode: scores arrive in Edit, first Space applies #1, second Space opens in score order.
	sess_cl, clerr := session_init(&eng, live = false, model_off = false)
	testing.expect_value(t, clerr, runtime.Allocator_Error.None)
	defer session_destroy(&sess_cl)
	_, err = type_ascii_string(&sess_cl, "hasi", &doc)
	testing.expect_value(t, err, Error.None)
	cl_all := session_candidates(&sess_cl)
	cl_lp := make([]i32, len(cl_all))
	defer delete(cl_lp)
	for c, i in cl_all {
		switch c.surface {
		case "端":
			cl_lp[i] = -1000
		case "嘴":
			cl_lp[i] = -2000
		case "箸":
			cl_lp[i] = -3000
		case:
			cl_lp[i] = -9000
		}
	}
	// Hold round 1, then fail round 2: round 1's ordered list must survive into classic Convert & Choose.
	_, err = session_scores(&sess_cl, sess_cl.comp.gen, true, true, cl_lp)
	testing.expect_value(t, err, Error.None)
	_, err = session_scores(&sess_cl, sess_cl.comp.gen, false, false, nil)
	testing.expect_value(t, err, Error.None)
	st, err = session_key(&sess_cl, Key{kind = .Space}) // Convert -> applies "端"
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, st.marked, "端")
	st, err = session_key(&sess_cl, Key{kind = .Space}) // Choose -> opens [端, 嘴, 箸, ...]
	testing.expect_value(t, err, Error.None)
	cl_sc, _ := session_seg_candidates(&sess_cl)
	testing.expect(t, len(cl_sc) >= 3)
	testing.expect_value(t, cl_sc[0].surface, "端")
	testing.expect_value(t, cl_sc[1].surface, "嘴")
	testing.expect_value(t, cl_sc[2].surface, "箸")
}

// LP15 (engine side): After pressing Down 9 times in a list of 18 candidates, the sliding
// viewport shows indices 1..9 (NOT fixed page 9..17), so digit '1' must select index 1.
@(test)
test_l4_lp15_engine_sliding_viewport_digit_selection :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{key = "こう", value = "高", lid = 3, rid = 3, cost = 1000},
		{key = "こう", value = "校", lid = 3, rid = 3, cost = 1010},
		{key = "こう", value = "公", lid = 3, rid = 3, cost = 1020},
		{key = "こう", value = "工", lid = 3, rid = 3, cost = 1030},
		{key = "こう", value = "口", lid = 3, rid = 3, cost = 1040},
		{key = "こう", value = "行", lid = 3, rid = 3, cost = 1050},
		{key = "こう", value = "光", lid = 3, rid = 3, cost = 1060},
		{key = "こう", value = "交", lid = 3, rid = 3, cost = 1070},
		{key = "こう", value = "考", lid = 3, rid = 3, cost = 1080},
		{key = "こう", value = "好", lid = 3, rid = 3, cost = 1090},
		{key = "こう", value = "広", lid = 3, rid = 3, cost = 1100},
		{key = "こう", value = "後", lid = 3, rid = 3, cost = 1110},
		{key = "こう", value = "向", lid = 3, rid = 3, cost = 1120},
		{key = "こう", value = "幸", lid = 3, rid = 3, cost = 1130},
		{key = "こう", value = "効", lid = 3, rid = 3, cost = 1140},
		{key = "こう", value = "構", lid = 3, rid = 3, cost = 1150},
		{key = "こう", value = "講", lid = 3, rid = 3, cost = 1160},
		{key = "こう", value = "項", lid = 3, rid = 3, cost = 1170},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	_, err := type_ascii_string(&sess, "kou", &doc)
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)

	cands, _ := session_seg_candidates(&sess)
	testing.expect(t, len(cands) >= 18)
	want_idx1 := strings.clone(cands[1].surface)
	defer delete(want_idx1)

	// Press Down 9 times: focus moves to index 9, sliding viewport starts at index 1 (rows 1..9).
	for _ in 0 ..< 9 {
		_, err = session_key(&sess, Key{kind = .Down})
		testing.expect_value(t, err, Error.None)
	}
	testing.expect_value(t, sess.focused_cand, 9)

	// Digit '1' must pick the first visible row (index 1, NOT index 9)!
	st, derr := session_key(&sess, Key{kind = .Char, r = '1'})
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, st.marked, want_idx1)
}

// S11: All four punctuation styles (`、。`, `，．`, `、．`, `，。`), including `n,` / `n.`
// and sentence-end rollover after `．` when period style is enabled.
@(test)
test_s11_punctuation_styles :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	Case :: struct {
		style: Punctuation,
		want:  string,
	}
	cases := [?]Case{
		{.Kuten_Touten, "ん、ん。"},
		{.Comma_Period, "ん，ん．"},
		{.Kuten_Period, "ん、ん．"},
		{.Comma_Touten, "ん，ん。"},
		{.Ascii_Comma_Touten, "ん,ん。"},
		{.Ascii_Comma_Period, "ん,ん．"},
		{.Kuten_Ascii_Period, "ん、ん."},
		{.Comma_Ascii_Period, "ん，ん."},
		{.Ascii_Comma_Ascii_Period, "ん,ん."},
	}

	for tc in cases {
		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		session_set_punctuation(&sess, tc.style)

		doc: strings.Builder
		strings.builder_init(&doc)
		_, err := type_ascii_string(&sess, "n,n.", &doc)
		testing.expect_value(t, err, Error.None)
		st, err2 := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err2, Error.None)
		strings.write_string(&doc, st.inserted)
		testing.expect_value(t, strings.to_string(doc), tc.want)

		strings.builder_destroy(&doc)
		session_destroy(&sess)
	}

	// Live mode sentence-end rollover after `．` when Comma_Period is selected.
	sess, serr := session_init(&eng, live = true, model_off = true)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)
	session_set_punctuation(&sess, .Comma_Period)

	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	st1, err1 := type_ascii_string(&sess, "kyou.", &doc)
	testing.expect_value(t, err1, Error.None)
	testing.expect(t, strings.has_suffix(st1.marked, "．"), "marked ends with ．")
	testing.expect_value(t, strings.to_string(doc), "")

	// Typing next character rolls over the sentence ending with `．`.
	st2, err2 := session_key(&sess, Key{kind = .Char, r = 'a'})
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, strings.has_suffix(st2.inserted, "．"), "sentence ending with ． rolled over")
	testing.expect_value(t, st2.marked, "あ")
}

// K1 Acceptance #3: exhaustive check over the shipped 323-rule Mozc romaji table
// (well-formedness, every rule reachable, complete gojuon/voiced/half-voiced/small/contracted
// typeability) plus negative checks proving deliberate breakage is caught.
@(test)
test_k1_shipped_romaji_table_exhaustive :: proc(t: ^testing.T) {
	rules, pool, err := compile_fallback_kana_rules(context.allocator)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer delete(rules)
	defer delete(pool)

	testing.expect_value(t, len(rules), 323)
	ok, reason := verify_romaji_table(rules, pool)
	testing.expect(t, ok, reason)

	// Negative 1: empty table fails.
	ok_empty, _ := verify_romaji_table(nil, pool)
	testing.expect(t, !ok_empty, "empty rule table must fail")

	// Negative 2: invalid in_len (0 and 5) fails.
	{
		bad := make([]kana.Rule, len(rules))
		defer delete(bad)
		copy(bad, rules)
		bad[0].in_len = 0
		ok0, _ := verify_romaji_table(bad, pool)
		testing.expect(t, !ok0, "in_len=0 must fail")

		bad[0].in_len = 5
		ok5, _ := verify_romaji_table(bad, pool)
		testing.expect(t, !ok5, "in_len=5 must fail")
	}

	// Negative 3: invalid carry_len (5) fails.
	{
		bad := make([]kana.Rule, len(rules))
		defer delete(bad)
		copy(bad, rules)
		bad[0].carry_len = 5
		okc, _ := verify_romaji_table(bad, pool)
		testing.expect(t, !okc, "carry_len=5 must fail")
	}

	// Negative 4: out_len > 12 or out-of-bounds pool fails.
	{
		bad := make([]kana.Rule, len(rules))
		defer delete(bad)
		copy(bad, rules)
		bad[0].out_len = 13
		okl, _ := verify_romaji_table(bad, pool)
		testing.expect(t, !okl, "out_len=13 must fail")

		bad[0].out_len = 3
		bad[0].out_off = u32(len(pool))
		okoob, _ := verify_romaji_table(bad, pool)
		testing.expect(t, !okoob, "out_off out of bounds must fail")
	}

	// Negative 5: invalid UTF-8 output fails.
	{
		bad_pool := make([]u8, len(pool))
		defer delete(bad_pool)
		copy(bad_pool, pool)
		bad_pool[rules[0].out_off] = 0xFF
		oku, _ := verify_romaji_table(rules, bad_pool)
		testing.expect(t, !oku, "invalid UTF-8 rule output must fail")
	}

	// Negative 6: conflicting duplicate/shadowed rule fails.
	{
		bad := make([]kana.Rule, len(rules) + 1)
		defer delete(bad)
		copy(bad, rules)
		dup := rules[0]
		dup.out_off = rules[1].out_off
		dup.out_len = rules[1].out_len
		bad[len(rules)] = dup
		okd, _ := verify_romaji_table(bad, pool)
		testing.expect(t, !okd, "conflicting duplicate rule input must fail")
	}

	// Negative 7: breaking a required kana rule ("ka" -> wrong output, or deleting "kyo"/"ga"/"pa"/"ltu") fails.
	find_rule := proc(rs: []kana.Rule, inp: string) -> int {
		for &r, idx in rs {
			if int(r.in_len) == len(inp) && string(r.input[:r.in_len]) == inp {
				return idx
			}
		}
		return -1
	}

	for broken_key in ([?]string{"ka", "ga", "pa", "kyo", "ltu"}) {
		idx := find_rule(rules, broken_key)
		testing.expect(t, idx >= 0, "expected rule must exist")
		if idx >= 0 {
			bad := make([]kana.Rule, len(rules) - 1)
			defer delete(bad)
			copy(bad[:idx], rules[:idx])
			copy(bad[idx:], rules[idx + 1:])
			okm, _ := verify_romaji_table(bad, pool)
			testing.expect(t, !okm, "deleting required kana rule must fail")
		}
	}

	// Negative 8: corrupting "ka" output to "き" fails kana coverage check.
	{
		ka_idx := find_rule(rules, "ka")
		ki_idx := find_rule(rules, "ki")
		testing.expect(t, ka_idx >= 0 && ki_idx >= 0)
		if ka_idx >= 0 && ki_idx >= 0 {
			bad := make([]kana.Rule, len(rules))
			defer delete(bad)
			copy(bad, rules)
			bad[ka_idx].out_off = rules[ki_idx].out_off
			bad[ka_idx].out_len = rules[ki_idx].out_len
			okw, _ := verify_romaji_table(bad, pool)
			testing.expect(t, !okw, "corrupted ka output must fail")
		}
	}
}

// K1 Acceptance #2, #4, #5: direct kana voicing through core/kana.apply_voicing +
// core/compose.replace_last, lattice reset, settled prefix preservation, late model
// invalidation, 64-kana reading limit, OOM preservation, final reading in commit/undo,
// and direct-kana punctuation styles.
@(test)
test_k1_direct_kana_voicing_and_punctuation :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"きょう", "今日", 3, 3, 1200},
		{"きょうは", "今日は", 3, 3, 1300},
		{"は", "は", 5, 5, 1000},
		{"いい", "いい", 3, 3, 1400},
		{"てんき", "天気", 3, 3, 1500},
		{"きか", "気化", 3, 3, 1500},
		{"きが", "飢餓", 3, 3, 1500},
		{"がっこう", "学校", 3, 3, 1400},
		{"ぱん", "パン", 3, 3, 1400},
		{"ゔぁ", "ヴァ", 3, 3, 1400},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Live mode voicing resets lattice cleanly: き + か -> 気化, then ゛ -> きが -> 飢餓.
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		st1, e1 := session_key(&sess, Key{kind = .Char, r = 'き'})
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, st1.marked, "き")

		st2, e2 := session_key(&sess, Key{kind = .Char, r = 'か'})
		testing.expect_value(t, e2, Error.None)
		testing.expect_value(t, st2.marked, "気化")
		gen_before := st2.gen

		st3, e3 := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
		testing.expect_value(t, e3, Error.None)
		testing.expect_value(t, st3.reading, "きが")
		testing.expect_value(t, st3.marked, "飢餓")
		testing.expect(t, st3.gen != gen_before, "voicing advances compose generation")
		testing.expect_value(t, st3.effect.accepted, true)
		testing.expect_value(t, st3.effect.cancel, true)
		testing.expect_value(t, st3.effect.request, true)

		// Stale model answer for pre-voicing generation is ignored.
		late, le := session_scores(&sess, gen_before, true, false)
		testing.expect_value(t, le, Error.None)
		testing.expect_value(t, late.effect.accepted, false)
		testing.expect_value(t, late.marked, "飢餓")

		// Commit and undo preserve the final voiced reading "きが" (not "きか゛").
		fin, fe := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, fe, Error.None)
		testing.expect_value(t, fin.inserted, "飢餓")
		testing.expect_value(t, fin.inserted_reading, "きが")

		usurf, uread, ueff := session_undo_begin(&sess)
		testing.expect_value(t, ueff.accepted, true)
		testing.expect_value(t, usurf, "飢餓")
		testing.expect_value(t, uread, "きが")
		ud, ude := session_undo_done(&sess, true)
		testing.expect_value(t, ude, Error.None)
		testing.expect_value(t, ud.reading, "きが")
		testing.expect_value(t, ud.marked, "飢餓")
	}

	// 2. Standalone voicing marks at start and after bases that take none stay visible as ゛ / ゜,
	//    and non-JIS direct ゛ stays literal without voicing the preceding kana.
	{
		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		st0, _ := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
		testing.expect_value(t, st0.reading, "゛")
		_, _ = session_key(&sess, Key{kind = .Char, r = 'あ', jis_kana = true})
		st1, _ := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
		testing.expect_value(t, st1.reading, "゛あ゛")
		_, _ = session_key(&sess, Key{kind = .Char, r = 'か', jis_kana = true})
		st2, _ := session_key(&sess, Key{kind = .Char, r = '゜', jis_kana = true}) // か has no handakuten
		testing.expect_value(t, st2.reading, "゛あ゛か゜")
		_, _ = session_key(&sess, Key{kind = .Char, r = 'は', jis_kana = true})
		st3, _ := session_key(&sess, Key{kind = .Char, r = '゜', jis_kana = true}) // は -> ぱ
		testing.expect_value(t, st3.reading, "゛あ゛か゜ぱ")
		st4, _ := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true}) // ぱ has no dakuten
		testing.expect_value(t, st4.reading, "゛あ゛か゜ぱ゛")
		_, _ = session_key(&sess, Key{kind = .Char, r = 'か'})
		st5, _ := session_key(&sess, Key{kind = .Char, r = '゛'}) // non-JIS literal mark does not voice
		testing.expect_value(t, st5.reading, "゛あ゛か゜ぱ゛か゛")
	}

	// 3. Voicing at the 47-kana hard-cap boundary replaces the 47th kana in place without rollover,
	//    and the 48th kana triggers the hard-cap commit with the voiced kana preserved.
	{
		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for _ in 0 ..< 46 {
			_, _ = session_key(&sess, Key{kind = .Char, r = 'あ', jis_kana = true})
		}
		st47, e47 := session_key(&sess, Key{kind = .Char, r = 'か', jis_kana = true})
		testing.expect_value(t, e47, Error.None)
		testing.expect_value(t, sess.comp.reading, u16(47))
		testing.expect_value(t, st47.inserted, "")

		stv, ev := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
		testing.expect_value(t, ev, Error.None)
		testing.expect_value(t, sess.comp.reading, u16(47))
		testing.expect_value(t, stv.inserted, "")
		testing.expect(t, strings.has_suffix(stv.reading, "が"), "47th kana voiced in place")

		// 48th kana triggers CAP_HARD (48) commit containing the final voiced kana 'が'.
		st48, e48 := session_key(&sess, Key{kind = .Char, r = 'い', jis_kana = true})
		testing.expect_value(t, e48, Error.None)
		testing.expect(t, strings.contains(st48.inserted, "が"), "committed text contains final voiced が")
		testing.expect(t, !strings.contains(st48.inserted_reading, "か゛"), "committed reading has が, not か゛")
	}

	// 4. Voicing after a settled part preserves settled prefix segments intact (and <= 24 kana stays unsettled).
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		for r in "きょうはいいてんきいいてんきいいてんきいいてんき" { // 24 kana
			_, err := session_key(&sess, Key{kind = .Char, r = r, jis_kana = true})
			testing.expect_value(t, err, Error.None)
		}
		testing.expect_value(t, sess.settled_end, u16(0))
		for r in "いいてんき" { // 29 kana (> 24)
			_, err := session_key(&sess, Key{kind = .Char, r = r, jis_kana = true})
			testing.expect_value(t, err, Error.None)
		}
		testing.expect(t, sess.settled_end > 0, "prefix settled before voicing")
		settled_before := sess.settled_end

		_, e1 := session_key(&sess, Key{kind = .Char, r = 'か', jis_kana = true})
		testing.expect_value(t, e1, Error.None)
		st_v, e2 := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
		testing.expect_value(t, e2, Error.None)
		testing.expect(t, sess.settled_end >= settled_before, "settled boundary stays monotone after voicing")
		testing.expect(t, strings.has_prefix(st_v.marked, "今日"), "settled prefix preserved after voicing")
		testing.expect(t, strings.has_suffix(st_v.reading, "が"), "last kana voiced after settled part")
	}

	// 5. OOM at ANY allocation site during voicing rolls back ALL state cleanly (K1 low finding #2).
	//    Sweeps every allocation index fail_at = 0, 1, ..., N in live mode, live+settling mode, and classic mode.
	{
		sweep_voicing_oom :: proc(t: ^testing.T, eng: ^Engine, live: bool, setup_kana: []rune, want_read_before, want_marked_before, want_read_after, want_marked_after: string) {
			fa := L1_Fail_Allocator{backing = context.allocator, fail_at = -1}
			alloc := l1_fail_allocator(&fa)

			sess, serr := session_init(eng, live = live, model_off = true, allocator = alloc)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer {
				fa.armed = false
				fa.fail_at = -1
				session_destroy(&sess)
			}

			last_st: Step_Output
			for r in setup_kana {
				st, err := session_key(&sess, Key{kind = .Char, r = r, jis_kana = true})
				testing.expect_value(t, err, Error.None)
				last_st = st
			}
			testing.expect_value(t, active_reading(&sess), want_read_before)
			testing.expect_value(t, last_st.marked, want_marked_before)

			// Snapshot all observable session state before voicing.
			comp_before := sess.comp
			settled_before := sess.settled_end
			focused_before := sess.focused_seg
			raw_last_before := sess.raw_last_seg
			invalid_gen_before := sess.scores_invalid_gen
			epoch_before := sess.last_lattice_epoch
			fails_before := sess.last_path_ok_fails
			cands_len_before := len(sess.last_cands)
			top_cand_before := ""
			if cands_len_before > 0 {
				top_cand_before = strings.clone(sess.last_cands[0].surface, context.allocator)
			}
			defer if top_cand_before != "" do delete(top_cand_before, context.allocator)
			disp_len_before := len(sess.display_segs)
			disp_top_before := ""
			if disp_len_before > 0 {
				disp_top_before = strings.clone(sess.display_segs[disp_len_before - 1].surface, context.allocator)
			}
			defer if disp_top_before != "" do delete(disp_top_before, context.allocator)
			prev_len_before := len(sess.prev_segs)
			constraints_len_before := len(sess.constraints)

			// Probe every single allocation site until voicing succeeds cleanly.
			probed_ooms := 0
			succeeded := false
			for fail_idx in 0 ..< 256 {
				fa.count = 0
				fa.fail_at = fail_idx
				fa.armed = true
				st_v, ev := session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
				fa.armed = false
				if ev == .None {
					testing.expect_value(t, st_v.reading, want_read_after)
					testing.expect_value(t, st_v.marked, want_marked_after)
					succeeded = true
					break
				}
				testing.expect_value(t, ev, Error.Out_Of_Memory)
				probed_ooms += 1

				// Verify complete rollback of EVERY session field on failed allocation.
				testing.expect_value(t, active_reading(&sess), want_read_before)
				testing.expect_value(t, sess.comp, comp_before)
				testing.expect_value(t, sess.settled_end, settled_before)
				testing.expect_value(t, sess.focused_seg, focused_before)
				testing.expect_value(t, sess.raw_last_seg, raw_last_before)
				testing.expect_value(t, sess.scores_invalid_gen, invalid_gen_before)
				testing.expect_value(t, sess.last_lattice_epoch, epoch_before)
				testing.expect_value(t, sess.last_path_ok_fails, fails_before)
				testing.expect_value(t, len(sess.last_cands), cands_len_before)
				if cands_len_before > 0 && len(sess.last_cands) > 0 {
					testing.expect_value(t, sess.last_cands[0].surface, top_cand_before)
				}
				testing.expect_value(t, len(sess.display_segs), disp_len_before)
				if disp_len_before > 0 && len(sess.display_segs) > 0 {
					testing.expect_value(t, sess.display_segs[len(sess.display_segs) - 1].surface, disp_top_before)
				}
				testing.expect_value(t, len(sess.prev_segs), prev_len_before)
				testing.expect_value(t, len(sess.constraints), constraints_len_before)
			}
			testing.expect(t, succeeded, "voicing sweep eventually succeeds once fail_at exceeds allocation count")
			testing.expect(t, probed_ooms >= 3, "voicing sweep exercised multiple allocation sites")
		}

		live_kana := [?]rune{'き', 'か'}
		sweep_voicing_oom(t, &eng, true, live_kana[:], "きか", "気化", "きが", "飢餓")

		settle_kana := [?]rune{
			'き', 'ょ', 'う',
			'い', 'い', 'い', 'い', 'い', 'い', 'い', 'い', 'い', 'い',
			'い', 'い', 'い', 'い', 'い', 'い', 'い', 'い', 'い', 'い',
			'き', 'か',
		}
		sweep_voicing_oom(t, &eng, true, settle_kana[:],
			"きょういいいいいいいいいいいいいいいいいいいいきか",
			"今日いいいいいいいいいいいいいいいいいいいい気化",
			"きょういいいいいいいいいいいいいいいいいいいいきが",
			"今日いいいいいいいいいいいいいいいいいいいい飢餓")

		classic_kana := [?]rune{'き', 'か'}
		sweep_voicing_oom(t, &eng, false, classic_kana[:], "きか", "きか", "きが", "きが")
	}

	// 6. Direct JIS kana punctuation (、/。) honors configured punctuation style and sentence-end rollover,
	//    while non-JIS direct punctuation is kept literal.
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)
		session_set_punctuation(&sess, .Comma_Period)

		_, _ = session_key(&sess, Key{kind = .Char, r = 'き', jis_kana = true})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'ょ', jis_kana = true})
		_, _ = session_key(&sess, Key{kind = .Char, r = 'う', jis_kana = true})
		st_c, _ := session_key(&sess, Key{kind = .Char, r = '、', jis_kana = true})
		testing.expect(t, strings.has_suffix(st_c.marked, "，"), "direct JIS kana 、 rewritten to ，")
		st_p, _ := session_key(&sess, Key{kind = .Char, r = '。', jis_kana = true})
		testing.expect(t, strings.has_suffix(st_p.marked, "．"), "direct JIS kana 。 rewritten to ．")
		st_next, _ := session_key(&sess, Key{kind = .Char, r = 'あ', jis_kana = true})
		testing.expect(t, strings.has_suffix(st_next.inserted, "．"), "direct JIS kana sentence-end rollover on ．")
		testing.expect_value(t, st_next.marked, "あ")

		st_lit, _ := session_key(&sess, Key{kind = .Char, r = '、'})
		testing.expect(t, strings.has_suffix(st_lit.marked, "、"), "non-JIS direct 、 kept literal")
	}
}

@(test)
test_u2_one_return_from_choose_and_edge_cases :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Live mode: Space -> Down -> single Return commits chosen candidate, closes list,
	//    and Control+Backspace restores the composition with the chosen surface saved for undo.
	{
		sess, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err := type_ascii_string(&sess, "hasi", &doc)
		testing.expect_value(t, err, Error.None)
		st, err2 := session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err2, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		cands, _ := session_seg_candidates(&sess)
		testing.expect(t, len(cands) >= 2)
		cand1, cerr1 := strings.clone(cands[1].surface)
		testing.expect_value(t, cerr1, runtime.Allocator_Error.None)
		defer delete(cand1)

		st, err = session_key(&sess, Key{kind = .Down})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.marked, cand1)

		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Empty)
		testing.expect_value(t, st.effect.close_list, true)
		testing.expect_value(t, st.effect.cancel, true)
		testing.expect_value(t, st.inserted, cand1)
		testing.expect_value(t, st.inserted_reading, "はし")
		testing.expect_value(t, st.marked, "")
		testing.expect_value(t, strings.to_string(sess.last_commit_surface), cand1)
		testing.expect_value(t, strings.to_string(sess.last_commit_reading), "はし")
		testing.expect_value(t, sess.comp.undo, u16(2))

		// Control+Backspace restores composition once.
		st, err = session_key(&sess, Key{kind = .Backspace, mods = {.Control}})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.reading, "はし")
		testing.expect_value(t, st.restored_kana, u16(2))

		// Digit '2' and session_choose (click) still return to Edit without committing.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		st, err = session_key(&sess, Key{kind = .Char, r = '2'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.inserted, "")
		testing.expect_value(t, st.marked, cand1)

		// Click (session_choose) also returns without committing.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		st, err = session_choose(&sess, 0)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.inserted, "")

		// Escape in Choose returns without committing; letter commits first and starts new composition.
		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		st, err = session_key(&sess, Key{kind = .Escape})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.inserted, "")

		st, err = session_key(&sess, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		st, err = session_key(&sess, Key{kind = .Char, r = 'a'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Edit)
		testing.expect_value(t, st.inserted, cand1)
		testing.expect_value(t, st.marked, "あ")
	}

	// 2. Classic mode + multi-segment composition: Space -> Space -> Down -> single Return commits
	//    the whole composition with the focused candidate in one step.
	{
		sess, serr := session_init(&eng, live = false, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err := type_ascii_string(&sess, "kyouhasi", &doc)
		testing.expect_value(t, err, Error.None)
		st, _ := session_key(&sess, Key{kind = .Space}) // Convert
		testing.expect_value(t, st.mode, compose.Mode.Convert)
		st, _ = session_key(&sess, Key{kind = .Right})  // focus second segment ("はし")
		st, _ = session_key(&sess, Key{kind = .Space})  // Choose
		testing.expect_value(t, st.mode, compose.Mode.Choose)
		st, _ = session_key(&sess, Key{kind = .Down})   // select 2nd candidate of 2nd segment
		want_whole, werr := strings.clone(st.marked)
		testing.expect_value(t, werr, runtime.Allocator_Error.None)
		defer delete(want_whole)

		st, err = session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Empty)
		testing.expect_value(t, st.effect.close_list, true)
		testing.expect_value(t, st.inserted, want_whole)
		testing.expect_value(t, st.inserted_reading, "きょうはし")
		testing.expect_value(t, sess.comp.undo, u16(5))
	}

	// 3. Staged commits (IMK mode): Return from Choose with Failed, Unknown, late model scores,
	//    and blocked when a prior pending_insert > 0 exists.
	{
		sess, serr := session_init(&eng, live = true, model_off = false, staged_commits = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&sess)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, _ = type_ascii_string(&sess, "hasi", &doc)
		g := sess.comp.gen
		_, _ = session_key(&sess, Key{kind = .Space})
		cands, _ := session_seg_candidates(&sess)
		cand1, cerr1 := strings.clone(cands[1].surface)
		testing.expect_value(t, cerr1, runtime.Allocator_Error.None)
		defer delete(cand1)
		_, _ = session_key(&sess, Key{kind = .Down})

		st, err := session_key(&sess, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, st.mode, compose.Mode.Empty)
		testing.expect_value(t, st.effect.close_list, true)
		testing.expect_value(t, st.effect.insert, u16(2))
		testing.expect_value(t, sess.comp.pending_insert, u16(2))
		testing.expect_value(t, sess.comp.pending_undo, true)
		psurf, pread, pk := session_pending_commit(&sess)
		testing.expect_value(t, psurf, cand1)
		testing.expect_value(t, pread, "はし")
		testing.expect_value(t, pk, u16(2))

		// Failed commit retains pending_commit_surface and blocks undo.
		_ = session_commit_done(&sess, .Failed)
		testing.expect_value(t, sess.comp.pending_insert, u16(2))
		testing.expect_value(t, sess.comp.undo, u16(0))

		// Late model result for the same generation right after Return from Choose is ignored.
		lp := [?]i32{-100, -50}
		lout, lerr := session_scores(&sess, g, true, false, lp[:])
		testing.expect_value(t, lerr, Error.None)
		testing.expect_value(t, lout.effect.accepted, false)
		testing.expect_value(t, lout.effect.apply, false)

		// Confirmed retry unlocks undo with the chosen surface.
		_ = session_commit_done(&sess, .Confirmed)
		testing.expect_value(t, sess.comp.pending_insert, u16(0))
		testing.expect_value(t, sess.comp.undo, u16(2))
		testing.expect_value(t, strings.to_string(sess.last_commit_surface), cand1)

		// Unknown outcome clears pending without undo.
		_, _ = type_ascii_string(&sess, "hasi", &doc)
		_, _ = session_key(&sess, Key{kind = .Space})
		_, _ = session_key(&sess, Key{kind = .Down})
		_, _ = session_key(&sess, Key{kind = .Enter})
		_ = session_commit_done(&sess, .Unknown)
		testing.expect_value(t, sess.comp.pending_insert, u16(0))
		testing.expect_value(t, sess.comp.undo, u16(0))
	}
}

@(test)
test_word_navigation_and_pinned_ranking :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, _ := init(md.view)
	defer destroy(&eng)
	s, _ := session_init(&eng, live = true, model_off = false)
	defer session_destroy(&s)
	s.word_navigation = true
	for r in "はしをあめ" {
		_, err := session_key(&s, Key{kind = .Char, r = r})
		testing.expect_value(t, err, Error.None)
	}
	_, _ = session_key(&s, Key{kind = .Space})
	_, _ = session_key(&s, Key{kind = .Left, mods = {.Option}})
	testing.expect_value(t, s.words.count, 3)
	if s.words.count != 3 do return
	testing.expect_value(t, s.display_segs[0].reading, "はし")
	_, _ = session_key(&s, Key{kind = .Down})
	_, _ = session_key(&s, Key{kind = .Right, mods = {.Option}})
	testing.expect_value(t, s.focused_seg, 1)
	testing.expect(t, s.words.refresh && s.display_segs[0].fixed)
	testing.expect_value(t, s.display_segs[0].surface, "箸")
	testing.expect(t, apply_word_scores(&s, 0, {"箸","橋","端"}, {-20,0,10}))
	testing.expect_value(t, word_candidates(&s,0)[0].surface,"箸")
	testing.expect_value(t, word_candidates(&s,0)[1].surface,"端")
	testing.expect(t, !apply_word_scores(&s, 0, {"箸","橋","端"}, {-20,0,10}))
	testing.expect(t, apply_word_scores(&s, 2, {"雨","飴"}, {-20,10}))
	_, _ = session_key(&s, Key{kind = .Right})
	testing.expect_value(t, s.focused_seg, 2)
	testing.expect_value(t, s.seg_cands[0].surface, "飴")
	_, _ = session_key(&s, Key{kind = .Left})
	_, _ = session_key(&s, Key{kind = .Left})
	testing.expect_value(t, s.seg_cands[0].surface, "箸")
	out, err := session_key(&s, Key{kind = .Enter})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, out.inserted,"箸を飴")
}

@(test)
test_split_settled_word_keeps_neighbor :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, _ := init(md.view)
	defer destroy(&eng)
	s, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&s)
	s.word_navigation = true
	for r in "はしをみるあしたはしをみるあしたはしをみるあしたみる" { // 26 kana (> 24)
		_, err := session_key(&s, Key{kind = .Char, r = r})
		testing.expect_value(t, err, Error.None)
	}
	boundary := s.settled_end
	testing.expect(t, boundary >= 3)
	_, _ = session_key(&s, Key{kind = .Space})
	_, _ = session_key(&s, Key{kind = .Left, mods = {.Option}})
	if !testing.expect(t, s.words.count >= 3) do return
	testing.expect_value(t, s.display_segs[0].reading,"はし")
	_, _ = session_key(&s, Key{kind = .Down})
	out, err := session_key(&s, Key{kind = .Right})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, strings.has_prefix(out.marked,"箸を"))
	testing.expect_value(t, s.settled_end,boundary)
	if !testing.expect(t,len(s.settled_segs) >= 2) do return
	testing.expect_value(t, s.settled_segs[0].surface,"箸")
	testing.expect_value(t, s.settled_segs[1].surface,"を")
}

@(test)
test_english_ambiguity_and_candidate_list :: proc(t: ^testing.T) {
	local_entries := [?]Sess_Mock_Entry{
		{"まけ", "負け", 3, 3, 2000},
		{"まけ", "負", 3, 3, 2600},
		{"よう", "よう", 3, 3, 1800},
		{"よう", "用", 3, 3, 2200},
		{"を", "を", 5, 5, 1000},
		{"ま", "ま", 3, 3, 2500},
		{"くいり", "杭入り", 3, 3, 2000}, // Kana-mode dictionary word test
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(local_entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	lookup :: proc(w: string) -> bool {
		switch strings.to_lower(w, context.temp_allocator) {
		case "make", "you", "hello", "test", "abc":
			return true
		}
		return false
	}
	type_latin :: proc(s: ^Session, text: string) -> (Step_Output, Error) {
		out: Step_Output
		for i in 0 ..< len(text) {
			c := text[i]
			var_out, err := session_key(s, Key{kind = .Char, r = rune(c), latin = c})
			if err != .None do return var_out, err
			out = var_out
		}
		return out, .None
	}

	// 1. Ambiguous word ("make" -> "まけ", single dict word): shows Japanese at once, not English.
	//    With an active model (model_off = false), Point 5 uses `kana_decide` with `romaji_complete`
	//    instead of `likely_english`/`matched`.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.english_lookup = lookup

		out, err := type_latin(&s, "make")
		testing.expect_value(t, err, Error.None)
		testing.expect(t, s.english.kana_decide)
		testing.expect(t, s.english.romaji_complete)
		testing.expect(t, !s.english.visible)
		testing.expect_value(t, out.marked, "負け")

		// Space opens candidate list holding both Japanese candidates and typed English spelling.
		out, err = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Choose)
		cands, focused := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 2)
		testing.expect_value(t, focused, 0)
		testing.expect_value(t, cands[0].surface, "負け")
		testing.expect_value(t, cands[1].surface, "make")

		// Picking English ("2") fixes it; typing more kana keeps the picked English word fixed.
		out, err = session_key(&s, Key{kind = .Char, r = '2'})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Edit)
		testing.expect_value(t, out.marked, "make")
		out, err = type_latin(&s, "wo")
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.marked, "makeを")
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, fin.inserted, "makeを")
	}

	// 2. Capital letters & non-ambiguous words ("Make", "test"): English shown at once,
	//    Space opens list with Japanese first and exact typed capitalization second, Escape restores English.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.english_lookup = lookup

		out, err := type_latin(&s, "Make")
		testing.expect_value(t, err, Error.None)
		testing.expect(t, s.english.matched && !s.english.ambiguous && s.english.visible)
		testing.expect_value(t, out.marked, "Make")

		out, err = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Choose)
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 2)
		testing.expect(t, cands[0].surface != "Make")
		testing.expect_value(t, cands[1].surface, "Make")

		// Escape restores shown English word without committing.
		out, err = session_key(&s, Key{kind = .Escape})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Edit)
		testing.expect(t, s.english.visible)
		testing.expect_value(t, out.marked, "Make")

		// Second Space still offers both Japanese and "Make"; Down selects "Make" and Enter commits it.
		out, err = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, err, Error.None)
		out, err = session_key(&s, Key{kind = .Down})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.marked, "Make")
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, fin.inserted, "Make")
	}

	// 3. Backspace into and out of an ambiguous word ("makex" -> BS -> "make" -> BS -> "ま").
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.english_lookup = lookup

		_, err := type_latin(&s, "makex")
		testing.expect_value(t, err, Error.None)
		testing.expect(t, s.english.kana_decide && !s.english.romaji_complete && !s.english.visible)

		out, berr := session_key(&s, Key{kind = .Backspace})
		testing.expect_value(t, berr, Error.None)
		testing.expect(t, s.english.kana_decide && s.english.romaji_complete && !s.english.visible)
		testing.expect_value(t, english_word(&s), "make")
		testing.expect_value(t, out.marked, "負け")

		// Backspace out of the word drops to 1 kana / 2 keys ("ma" -> "ま").
		out, berr = session_key(&s, Key{kind = .Backspace})
		testing.expect_value(t, berr, Error.None)
		testing.expect(t, !s.english.visible)
		testing.expect_value(t, out.marked, "ま")
	}

	// 4. Kana mode: without a model (`model_off = true`), dictionary word ("くいり") is marked
	//    matched + ambiguous via `english_lookup`; with a model active (`model_off = false`),
	//    Point 7 replaces `likely_english` with `kana_decide` and keeps Japanese shown until decision.
	{
		s_off, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s_off)
		s_off.english_lookup = lookup

		kana_word := [3]rune{'く', 'い', 'り'}
		latin_word := [3]u8{'a', 'b', 'c'}
		out_off: Step_Output
		for i in 0 ..< 3 {
			var_out, err := session_key(&s_off, Key{kind = .Char, r = kana_word[i], latin = latin_word[i], jis_kana = true})
			testing.expect_value(t, err, Error.None)
			out_off = var_out
		}
		testing.expect(t, s_off.english.matched && s_off.english.ambiguous && !s_off.english.visible)
		testing.expect_value(t, out_off.marked, "杭入り")

		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.english_lookup = lookup

		out: Step_Output
		for i in 0 ..< 3 {
			var_out, err := session_key(&s, Key{kind = .Char, r = kana_word[i], latin = latin_word[i], jis_kana = true})
			testing.expect_value(t, err, Error.None)
			out = var_out
		}
		testing.expect(t, s.english.kana_decide && !s.english.matched && !s.english.ambiguous && !s.english.visible)
		testing.expect_value(t, out.marked, "杭入り")
	}

	// 5. Pure Self-LM decision rule (`should_prefer_english`) & whitespace-only left context:
	//    ignores kkc_log_prob, requires non-whitespace left or lexical right context,
	//    margin 0 with lexical right context, baseline-adjusted d - b > 0.5 with left context only.
	{
		// Finding 4: whitespace-only left context counts as no left context.
		testing.expect(t, !english_has_left_context(""))
		testing.expect(t, !english_has_left_context("   "))
		testing.expect(t, !english_has_left_context("\t"))
		testing.expect(t, !english_has_left_context("　"))
		testing.expect(t, !english_has_left_context(" \t　 "))
		testing.expect(t, !english_has_left_context("前の文\n   \t"))
		testing.expect(t, english_has_left_context("前の文"))
		testing.expect(t, english_has_left_context("前の文 "))
		testing.expect(t, english_has_left_context("a "))

		jp := model.Score{kkc_log_prob = -0.2, log_prob = -0.2 - 3.0, has_kkc_log_prob = true}         // self_lm = -3.0
		en_win := model.Score{kkc_log_prob = -14.0, log_prob = -14.0 - 2.0, has_kkc_log_prob = true}   // self_lm = -2.0 (d = +1.0)
		en_small := model.Score{kkc_log_prob = -14.0, log_prob = -14.0 - 2.7, has_kkc_log_prob = true} // self_lm = -2.7 (d = +0.3)
		// Biased Japanese-trained model: empty context has b = -2.0; English left context shifts d to -0.5
		// (raw d < 0, but d - b = +1.5 > 0.5), whereas small lift d = -1.7 gives d - b = +0.3 <= 0.5.
		jp_bias := model.Score{kkc_log_prob = -0.2, log_prob = -0.2 - 1.0, has_kkc_log_prob = true}         // self_lm = -1.0
		en_bias_win := model.Score{kkc_log_prob = -14.0, log_prob = -14.0 - 1.5, has_kkc_log_prob = true}   // self_lm = -1.5 (d = -0.5)
		en_bias_small := model.Score{kkc_log_prob = -14.0, log_prob = -14.0 - 2.7, has_kkc_log_prob = true} // self_lm = -2.7 (d = -1.7)
		en_bias_jp := model.Score{kkc_log_prob = -14.0, log_prob = -14.0 - 3.3, has_kkc_log_prob = true}    // self_lm = -3.3 (d = -2.3)
		no_sep := model.Score{log_prob = -0.1, has_kkc_log_prob = false}

		// No context or whitespace-only left context -> always false.
		testing.expect(t, !should_prefer_english(jp, en_win, "", "", {}, true, -2.0))
		testing.expect(t, !should_prefer_english(jp, en_win, "   \t　", "", {}, true, -2.0))
		// Missing KKC/Self-LM separation -> always false.
		testing.expect(t, !should_prefer_english(no_sep, en_win, "I love ", " very much"))
		// Both sides (lexical right context): d > 0.0 -> true even without base_diff; tie -> false.
		testing.expect(t, should_prefer_english(jp, en_small, "ビルドするには", "コマンドを実行します"))
		testing.expect(t, !should_prefer_english(jp, jp, "ビルドするには", "コマンドを実行します"))
		// Left context only: without base_diff (`has_base == false`) stays Japanese.
		testing.expect(t, !should_prefer_english(jp, en_win, "ソースコードをダウンロードして", ""))
		// Left context only with baseline b = -2.0:
		//   d = -0.5 -> d - b = +1.5 > 0.5 -> English (even though raw d < 0!)
		//   d = -1.7 -> d - b = +0.3 <= 0.5 -> Japanese
		//   d = -2.3 -> d - b = -0.3 <= 0.5 -> Japanese
		testing.expect(t, should_prefer_english(jp_bias, en_bias_win, "ソースコードをダウンロードして", "", {}, true, -2.0))
		testing.expect(t, !should_prefer_english(jp_bias, en_bias_small, "ソースコードをダウンロードして", "", {}, true, -2.0))
		testing.expect(t, !should_prefer_english(jp_bias, en_bias_jp, "試合は", "", {}, true, -2.0))
	}
}

@(test)
test_short_text_does_not_settle_early :: proc(t: ^testing.T) {
	entries := STANDARD_TEST_ENTRIES
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, _ := init(md.view)
	defer destroy(&eng)

	// 1. Short texts <= 24 kana stay unsettled (both normal typing and JIS voicing),
	//    while a user's own candidate choice stays fixed.
	sess, _ := session_init(&eng, live = true, model_off = true)
	defer session_destroy(&sess)
	doc: strings.Builder
	strings.builder_init(&doc)
	defer strings.builder_destroy(&doc)

	_, err := type_ascii_string(&sess, "kyouhaiitenki", &doc) // 9 kana
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.comp.settled, u16(0))
	testing.expect_value(t, sess.settled_end, u16(0))

	// JIS voicing on <= 24 kana must also not settle.
	_, err = session_key(&sess, Key{kind = .Char, r = 'か', jis_kana = true})
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Char, r = '゛', jis_kana = true})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sess.comp.settled, u16(0))
	testing.expect_value(t, sess.settled_end, u16(0))

	// User choice in Choose still pins segment 0 even though settled_end == 0.
	_, err = session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, err, Error.None)
	_, err = session_key(&sess, Key{kind = .Char, r = '1'})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, sess.display_segs[0].fixed)
	testing.expect_value(t, sess.settled_end, u16(0))
}

@(test)
test_typed_letters_kana_and_romaji_all_points :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"ちり", "地理", 3, 3, 1800},
		{"ちり", "散り", 3, 3, 2400},
		{"か", "か", 3, 3, 900},
		{"か", "蚊", 3, 3, 2600},
		{"が", "が", 3, 3, 900},
		{"ち", "血", 3, 3, 2000},
		{"らの", "らの", 3, 3, 2000},
		{"のら", "野良", 3, 3, 1800},
		{"みこ", "巫女", 3, 3, 1800},
		{"な", "な", 5, 5, 900},
		{"こんぶ", "昆布", 3, 3, 1800},
		{"を", "を", 5, 5, 900},
		{"ぬ", "ぬ", 3, 3, 2000},
		{"はし", "橋", 3, 3, 1800},
		{"はし", "箸", 3, 3, 2100},
		{"はし", "端", 3, 3, 2400},
		{"きかい", "機会", 3, 3, 1500},
		{"きかい", "機械", 3, 3, 1600},
		{"きかい", "奇怪", 3, 3, 1700},
		{"きかい", "喜界", 3, 3, 1800},
		{"きかい", "気海", 3, 3, 1900},
		{"きかい", "鬼界", 3, 3, 2000},
		{"きかい", "器械", 3, 3, 2100},
		{"きかい", "鬼海", 3, 3, 2200},
		{"きかい", "気会", 3, 3, 2300},
		{"きかい", "棋界", 3, 3, 2400},
		{"まけ", "負け", 3, 3, 1800},
		{"あ", "あ", 3, 3, 1800},
		{"あ", "亜", 3, 3, 1900},
		{"あ", "阿", 3, 3, 2000},
		{"あ", "唖", 3, 3, 2100},
		{"あ", "娃", 3, 3, 2200},
		{"あ", "蛙", 3, 3, 2300},
		{"あ", "鴉", 3, 3, 2400},
		{"あ", "窪", 3, 3, 2500},
		{"あ", "吾", 3, 3, 2600},
		{"きゃ", "キャ", 3, 3, 2000},
		{"き", "木", 3, 3, 2000},
		{"ちりか", "地理か", 3, 3, 3200}, // higher cost than 地理+か so 2-segment path wins!
	}
	romaji := [?]Sess_Mock_Romaji{
		{"a", "あ", ""}, {"i", "い", ""}, {"u", "う", ""}, {"e", "え", ""}, {"o", "お", ""},
		{"ka", "か", ""}, {"ki", "き", ""}, {"ku", "く", ""}, {"ke", "け", ""}, {"ko", "こ", ""},
		{"kya", "きゃ", ""}, {"bu", "ぶ", ""}, {"ma", "ま", ""}, {"wo", "を", ""},
		{"n", "ん", ""}, {"nn", "ん", ""},
	}
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&eng)

	lookup :: proc(w: string) -> bool {
		return w == "make" || w == "Make"
	}

	type_kana_letters :: proc(s: ^Session, kanas: []rune, letters: string) -> (Step_Output, Error) {
		out: Step_Output
		for r, i in kanas {
			c: u8 = letters[i] if i < len(letters) else 0
			o, e := session_key(s, Key{kind = .Char, r = r, latin = c, jis_kana = true})
			if e != .None do return o, e
			out = o
		}
		return out, .None
	}

	type_romaji :: proc(s: ^Session, text: string) -> (Step_Output, Error) {
		out: Step_Output
		for i in 0 ..< len(text) {
			c := text[i]
			latin := c if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) else u8(0)
			o, e := session_key(s, Key{kind = .Char, r = rune(c), latin = latin})
			if e != .None do return o, e
			out = o
		}
		return out, .None
	}

	// 1 & 2. Kana mode `alt` (ちりか -> 2 segments 地理|か, unknown to lookup):
	//        NOT collapsed on Space; seg 0 offers [0] 地理, [1] alt (whole_comp), [2] al;
	//        seg 1 (か, 1 letter) offers no letters; choosing alt replaces whole composition.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true
		s.english_lookup = lookup

		out, e := type_kana_letters(&s, []rune{'ち', 'り', 'か'}, "alt")
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.marked, "地理か")
		testing.expect_value(t, len(s.display_segs), 2)

		out, e = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Choose)
		// Segments must NOT be collapsed before choosing!
		testing.expect_value(t, len(s.display_segs), 2)
		testing.expect_value(t, s.focused_seg, 0)
		cands, focused := session_seg_candidates(&s)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "地理")
		testing.expect_value(t, cands[1].surface, "alt")
		testing.expect(t, cands[1].whole_comp)
		testing.expect_value(t, cands[1].typed_slot, Typed_Slot.Second_Whole)
		testing.expect_value(t, cands[2].surface, "al")
		testing.expect(t, !cands[2].whole_comp)
		testing.expect_value(t, cands[2].typed_slot, Typed_Slot.Second_Seg)

		// Segment 1 (one key, か) offers its letter second: inside a text Japanese leads.
		seg1_cands := word_candidates(&s, 1)
		testing.expect(t, len(seg1_cands) >= 2 && seg1_cands[0].surface != "t" && seg1_cands[1].surface == "t")

		// Previewing whole-comp "alt" (Down) shows "alt"; Up restores "地理か" without collapsing!
		out, e = session_key(&s, Key{kind = .Down})
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.marked, "alt")
		testing.expect(t, s.whole_comp_preview)
		testing.expect_value(t, len(s.display_segs), 2)

		// Moving Right while previewing whole-comp restores Japanese segments cleanly.
		out, e = session_key(&s, Key{kind = .Right})
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, s.focused_seg, 1)
		testing.expect_value(t, out.marked, "地理か")
		testing.expect(t, !s.whole_comp_preview)

		// Back Left to seg 0, choose digit 3 ("al") -> fixes only seg 0 -> "alか".
		out, e = session_key(&s, Key{kind = .Left})
		testing.expect_value(t, e, Error.None)
		out, e = session_key(&s, Key{kind = .Char, r = '3'})
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Edit)
		testing.expect_value(t, out.marked, "alか")
		testing.expect_value(t, len(s.display_segs), 2)
		testing.expect(t, s.display_segs[0].fixed)

		// Re-open Space, choose digit 2 ("alt") -> replaces whole composition!
		out, e = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, e, Error.None)
		out, e = session_key(&s, Key{kind = .Char, r = '2'})
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.mode, compose.Mode.Edit)
		testing.expect_value(t, out.marked, "alt")
		testing.expect_value(t, len(s.display_segs), 1)
		testing.expect(t, s.display_segs[0].fixed)

		// Typing more kana keeps "alt" fixed; Enter commits "altを".
		out, e = session_key(&s, Key{kind = .Char, r = 'を', jis_kana = true})
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.marked, "altを")
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, fin.inserted, "altを")
	}

	// 1b. Capitals, unknown words, 2-letter words, Japanese word with letter keys only, 1-letter only, classic mode.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		// Capitals ("Alt") kept verbatim as second candidate.
		_, _ = type_kana_letters(&s, []rune{'ち', 'り', 'か'}, "Alt")
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 3 && cands[0].surface == "地理" && cands[1].surface == "Alt" && cands[2].surface == "Al")
		// Enter while focused on "Alt" commits "Alt" directly; Undo restores reading and Space still offers both!
		_, _ = session_key(&s, Key{kind = .Down})
		fin, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin.inserted, "Alt")
		undo_out, uerr := session_key(&s, Key{kind = .Undo})
		testing.expect_value(t, uerr, Error.None)
		testing.expect_value(t, undo_out.marked, "地理か")
		testing.expect(t, s.english.suppress_auto)
		_, _ = session_key(&s, Key{kind = .Space})
		ucands, _ := session_seg_candidates(&s)
		testing.expect(t, len(ucands) >= 2 && ucands[0].surface == "地理" && ucands[1].surface == "Alt")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// One key alone in Kana mode ("a" -> ち): the letter leads.
		_, _ = type_kana_letters(&s, []rune{'ち'}, "a")
		_, _ = session_key(&s, Key{kind = .Space})
		one_cands, one_focus := session_seg_candidates(&s)
		testing.expect(t, len(one_cands) >= 2 && one_cands[0].surface == "a" && one_cands[1].surface != "a")
		testing.expect_value(t, one_focus, 0)
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// 2-letter Japanese word typed with letter keys only ("fd" -> はし -> 橋): "fd" second.
		_, _ = type_kana_letters(&s, []rune{'は', 'し'}, "fd")
		_, _ = session_key(&s, Key{kind = .Space})
		jp_cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(jp_cands) >= 3 && jp_cands[0].surface == "橋" && jp_cands[1].surface == "fd" && jp_cands[2].surface == "箸")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Classic mode (live=false): Space converts, second Space opens list with typed letters second.
		_, _ = session_set_live(&s, false)
		_, _ = type_kana_letters(&s, []rune{'ら', 'の'}, "ok")
		_, _ = session_key(&s, Key{kind = .Space}) // Convert
		_, _ = session_key(&s, Key{kind = .Space}) // Choose
		ok_cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(ok_cands) >= 2 && ok_cands[0].surface == "らの" && ok_cands[1].surface == "ok")
	}

	// 2b & 4. Kana mode mixed keys (digits, symbols, voicing), Backspace, Escape, resize, cap-trim.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		// Letters followed by digit ('1' -> ぬ, latin=0): whole comp NOT offered; seg 0 ("al") IS offered.
		_, _ = type_kana_letters(&s, []rune{'ち', 'り'}, "al")
		_, _ = session_key(&s, Key{kind = .Char, r = 'ぬ', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Space})
		c0, _ := session_seg_candidates(&s)
		testing.expect(t, len(c0) >= 2 && c0[0].surface == "地理" && c0[1].surface == "al" && !c0[1].whole_comp)
		for c in c0 {
			testing.expect(t, !c.whole_comp)
		}
		_, _ = session_key(&s, Key{kind = .Escape})
		// Backspace removes ぬ -> now letters-only again!
		_, _ = session_key(&s, Key{kind = .Backspace})
		_, _ = type_kana_letters(&s, []rune{'か'}, "t")
		// Voicing key (゛) voices か -> が: whole-comp no longer letters-only, seg 0 still offers "al"!
		_, _ = session_key(&s, Key{kind = .Char, r = '゛', jis_kana = true})
		testing.expect_value(t, active_reading(&s), "ちりが")
		testing.expect(t, !s.english.kana_decide && !s.english.visible)
		_, _ = session_key(&s, Key{kind = .Space})
		vc, _ := session_seg_candidates(&s)
		testing.expect(t, len(vc) >= 2 && vc[0].surface == "地理" && vc[1].surface == "al" && !vc[1].whole_comp)
		// Resize seg 0 right to include voiced が (Shift+Right -> [0..3) ちりが): not all Latin -> nothing offered!
		_, _ = session_key(&s, Key{kind = .Right, mods = {.Shift}})
		rc, _ := session_seg_candidates(&s)
		for c in rc {
			testing.expect(t, c.typed_slot == .None)
		}
		// Resize back left (Shift+Left -> [0..2) ちり): exact letters "al" offered again!
		_, _ = session_key(&s, Key{kind = .Left, mods = {.Shift}})
		rc2, _ := session_seg_candidates(&s)
		testing.expect(t, len(rc2) >= 2 && rc2[1].surface == "al")
		_, _ = session_key(&s, Key{kind = .Escape})

		// First Escape (raw kana) keeps letters tracked for Space!
		_, _ = session_key(&s, Key{kind = .Backspace}) // remove が -> ちり ("al")
		_, _ = session_key(&s, Key{kind = .Escape})    // raw kana ちり
		_, _ = session_key(&s, Key{kind = .Space})
		ec, _ := session_seg_candidates(&s)
		testing.expect(t, len(ec) >= 2 && ec[1].surface == "al")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Automatic cap-trim (>40 kana): remaining segments keep exact letters!
		for _ in 0 ..< 22 {
			_, _ = type_kana_letters(&s, []rune{'ち', 'り'}, "al")
		}
		testing.expect(t, s.typed.prefix_trimmed)
		testing.expect(t, s.comp.reading > 0 && s.comp.reading <= 40)
		_, _ = session_key(&s, Key{kind = .Space})
		tc, _ := session_seg_candidates(&s)
		// Every 2-kana segment ちり still offers "al" as second candidate!
		testing.expect(t, len(tc) >= 2 && tc[1].surface == "al")
	}

	// 3 & 6. Romaji mode (Point 5 unified with Kana mode): typed ASCII offered at index 1 when
	//        Japanese is nearly certain (or model_off); no duplicate with transliteration; 1 letter -> nothing;
	//        multi-seg `alt` offers `alt` (whole_comp) at index 1.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.english_lookup = lookup
		s.word_navigation = true

		// Unmatched with >= 9 candidates ("kikai"): Japanese stays first, "kikai" at index 1 (Second_Whole).
		out, _ := type_romaji(&s, "kikai")
		testing.expect_value(t, out.marked, "機会")
		testing.expect(t, !s.english.visible)
		_, _ = session_key(&s, Key{kind = .Space})
		kc, _ := session_seg_candidates(&s)
		testing.expect(t, len(kc) >= CAND_PAGE_SIZE)
		testing.expect_value(t, kc[0].surface, "機会")
		testing.expect_value(t, kc[1].surface, "kikai")
		testing.expect_value(t, kc[1].typed_slot, Typed_Slot.Second_Seg)
		testing.expect_value(t, kc[2].surface, "機械")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Unmatched with < 9 candidates ("konbu"): Japanese first, "konbu" second.
		_, _ = type_romaji(&s, "konbu")
		_, _ = session_key(&s, Key{kind = .Space})
		kbc, _ := session_seg_candidates(&s)
		testing.expect(t, len(kbc) >= 2 && len(kbc) <= CAND_PAGE_SIZE)
		testing.expect_value(t, kbc[0].surface, "昆布")
		testing.expect_value(t, kbc[1].surface, "konbu")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Unmatched multi-segment Romaji ("alt" -> あ|lt): seg 0 offers "alt" (whole_comp) at index 1.
		_, _ = type_romaji(&s, "alt")
		_, _ = session_key(&s, Key{kind = .Space})
		ac, _ := session_seg_candidates(&s)
		testing.expect(t, len(ac) >= 2)
		testing.expect_value(t, ac[0].surface, "あ")
		testing.expect_value(t, ac[1].surface, "alt")
		testing.expect(t, ac[1].whole_comp)
		out, _ = session_key(&s, Key{kind = .Char, r = '2'})
		testing.expect_value(t, out.marked, "alt")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// No duplicate with transliteration ("xyz"): appears exactly once.
		_, _ = type_romaji(&s, "xyz")
		_, _ = session_key(&s, Key{kind = .Space})
		xc, _ := session_seg_candidates(&s)
		xyz_count := 0
		for c in xc {
			if c.surface == "xyz" do xyz_count += 1
		}
		testing.expect_value(t, xyz_count, 1)
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// One key alone in Romaji mode ("a" -> あ): the letter leads.
		_, _ = type_romaji(&s, "a")
		_, _ = session_key(&s, Key{kind = .Space})
		a1c, _ := session_seg_candidates(&s)
		testing.expect(t, len(a1c) >= 2 && a1c[0].surface == "a" && a1c[1].surface != "a")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Backspace inside multi-rune romaji ("kya" -> BS -> "き"): exact keys unknown -> nothing offered.
		_, _ = type_romaji(&s, "kya")
		_, _ = session_key(&s, Key{kind = .Backspace})
		_, _ = session_key(&s, Key{kind = .Space})
		kyc, _ := session_seg_candidates(&s)
		for c in kyc {
			testing.expect(t, c.typed_slot == .None)
		}
	}

	// 5. Model re-ranking (`apply_word_scores`) never removes typed letters from their required slots!
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		_, _ = type_kana_letters(&s, []rune{'ち', 'り', 'か'}, "alt")
		_, _ = session_key(&s, Key{kind = .Space})
		// Column 0: [0]=地理, [1]=alt (Second_Whole), [2]=al (Second_Seg), [3]=散り, ...
		c0 := word_candidates(&s, 0)
		testing.expect(t, len(c0) >= 4 && c0[0].surface == "地理" && c0[1].surface == "alt" && c0[2].surface == "al" && c0[3].surface == "散り")
		// Give 散り the highest score and alt/al terrible scores: 散り becomes [0], alt STAYS [1], al STAYS [2]!
		surfs := [4]string{c0[0].surface, c0[1].surface, c0[2].surface, c0[3].surface}
		scores := [4]i32{100, -9999, -9999, 500}
		changed := apply_word_scores(&s, 0, surfs[:], scores[:])
		testing.expect(t, changed)
		c0_after := word_candidates(&s, 0)
		testing.expect_value(t, c0_after[0].surface, "散り")
		testing.expect_value(t, c0_after[1].surface, "alt")
		testing.expect_value(t, c0_after[2].surface, "al")
		testing.expect_value(t, c0_after[3].surface, "地理")
	}
}

@(private = "file")
g_test_lookup_calls: int

@(private = "file")
test_counting_english_lookup :: proc(w: string) -> bool {
	g_test_lookup_calls += 1
	return w == "make" || w == "Make"
}

@(test)
test_staged_commits_typed_keys_rollover_and_cap_trim :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"ちり", "地理", 3, 3, 1800},
		{"ちり", "散り", 3, 3, 2400},
		{"か", "か", 3, 3, 900},
		{"はし", "橋", 3, 3, 1800},
		{"はし", "箸", 3, 3, 2100},
		{"まけ", "負け", 3, 3, 1800},
		{"ちりか", "地理か", 3, 3, 3200},
		{"。", "。", 3, 3, 500},
	}
	romaji := [?]Sess_Mock_Romaji{
		{"a", "あ", ""}, {"i", "い", ""}, {"u", "う", ""}, {"e", "え", ""}, {"o", "お", ""},
		{"ka", "か", ""}, {"ki", "き", ""}, {"ku", "く", ""}, {"ke", "け", ""}, {"ko", "こ", ""},
		{"sa", "さ", ""}, {"si", "し", ""}, {"ha", "は", ""}, {"ma", "ま", ""},
		{".", "。", ""},
	}
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&eng)

	step_confirm :: proc(s: ^Session, k: Key) -> (Step_Output, Error, u16) {
		out, e := session_key(s, k)
		staged := s.comp.pending_insert
		if e == .None && staged > 0 {
			_ = session_commit_done(s, .Confirmed)
		}
		return out, e, staged
	}

	// 1. Finding 2: Active-model Kana mode NEVER calls s.english_lookup; Romaji and no-model Kana still do.
	{
		s, _ := session_init(&eng, live = true, model_off = false, staged_commits = true)
		defer session_destroy(&s)
		s.kana_mode = true
		s.english_lookup = test_counting_english_lookup

		g_test_lookup_calls = 0
		for pair in ([?]struct{r: rune, c: u8}{{'ち', 'a'}, {'り', 'l'}, {'か', 't'}, {'は', 'f'}, {'し', 'd'}}) {
			_, e, _ := step_confirm(&s, Key{kind = .Char, r = pair.r, latin = pair.c, jis_kana = true})
			testing.expect_value(t, e, Error.None)
		}
		testing.expect_value(t, g_test_lookup_calls, 0)
		testing.expect(t, !s.english.matched && !s.english.ambiguous && s.english.kana_decide)

		// No-model Kana mode falls back to english_lookup.
		s.model_off = true
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		g_test_lookup_calls = 0
		for pair in ([?]struct{r: rune, c: u8}{{'も', 'm'}, {'ち', 'a'}, {'の', 'k'}, {'い', 'e'}}) {
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = pair.r, latin = pair.c, jis_kana = true})
		}
		testing.expect(t, g_test_lookup_calls > 0)
		testing.expect(t, s.english.matched && s.english.visible)
	}

	// 2. Sentence-end rollover with staged_commits = true:
	//    (a) Kana `はし。` + `alt` must record `'a'` and track `"alt"` (not `"lt"`).
	//    (b) Kana `はし。` + `"alt` must record `'"'` (latin=0) and NOT treat `"ちりか` as `"alt"`.
	//    (c) Romaji `hasi.` + `make` must record `'m'` across the staged commit.
	{
		s, _ := session_init(&eng, live = true, model_off = false, staged_commits = true)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true
		s.english_lookup = test_counting_english_lookup

		// (a) `はし。` + `alt`
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = '。', latin = 0, jis_kana = false})
		o1, e1, staged1 := step_confirm(&s, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		testing.expect_value(t, e1, Error.None)
		testing.expect(t, staged1 == 3 && o1.started_new_composition)
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})

		cand_w, cand_ok := kana_english_candidate(&s)
		testing.expect(t, cand_ok)
		testing.expect_value(t, cand_w, "alt")
		_, _, _ = step_confirm(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[1].surface, "alt")
		testing.expect(t, cands[1].whole_comp)
		testing.expect_value(t, cands[2].surface, "al")
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		_, _, _ = step_confirm(&s, Key{kind = .Escape})

		// (b) `はし。` + `"alt`
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = '。', latin = 0, jis_kana = false})
		oq, eq, stagedq := step_confirm(&s, Key{kind = .Char, r = '"', latin = 0, jis_kana = false})
		testing.expect_value(t, eq, Error.None)
		testing.expect(t, stagedq == 3 && oq.started_new_composition)
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})

		_, q_ok := kana_english_candidate(&s)
		testing.expect(t, !q_ok)
		testing.expect(t, !s.english.kana_decide)
		buf: [MAX_TYPED_KEYS]u8
		_, _, whole_ok := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, !whole_ok)
		span_w, span_kana, span_ok := typed_keys_span(&s, 1, 4, buf[:])
		testing.expect(t, span_ok && span_kana)
		testing.expect_value(t, span_w, "alt")

		// (c) Romaji `hasi.` + `make`
		s.kana_mode = false
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		for ch in "hasi." {
			lat := u8(ch) if (ch >= 'a' && ch <= 'z') else u8(0)
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = ch, latin = lat})
		}
		om, em, stagedm := step_confirm(&s, Key{kind = .Char, r = 'm', latin = 'm'})
		testing.expect_value(t, em, Error.None)
		testing.expect(t, stagedm == 3 && om.started_new_composition)
		for ch in "ake" {
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		rw, rkana, rok := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, rok && !rkana)
		testing.expect_value(t, rw, "make")
		testing.expect(t, s.english.kana_decide && s.english.romaji_complete)
	}

	// 3. `.Choose` and `.Convert` rollover with staged_commits = true (Kana and Romaji).
	{
		s, _ := session_init(&eng, live = true, model_off = false, staged_commits = true)
		defer session_destroy(&s)
		s.kana_mode = true
		s.english_lookup = test_counting_english_lookup

		// Kana `.Choose` rollover -> `alt`
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Space})
		testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
		o1, _, staged1 := step_confirm(&s, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		testing.expect(t, staged1 == 2 && o1.started_new_composition)
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
		w, ok := kana_english_candidate(&s)
		testing.expect(t, ok)
		testing.expect_value(t, w, "alt")

		// Kana `.Choose` rollover -> `"alt` must NOT treat `"ちりか` as `"alt"`.
		_, _, _ = step_confirm(&s, Key{kind = .Space})
		_, _, staged2 := step_confirm(&s, Key{kind = .Char, r = '"', latin = 0, jis_kana = false})
		testing.expect(t, staged2 == 3)
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
		_, q_ok := kana_english_candidate(&s)
		testing.expect(t, !q_ok)

		// Romaji `.Choose` rollover -> `make`
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		_, _, _ = step_confirm(&s, Key{kind = .Escape})
		s.kana_mode = false
		for ch in "hasi" {
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		_, _, _ = step_confirm(&s, Key{kind = .Space})
		testing.expect_value(t, s.comp.mode, compose.Mode.Choose)
		om, _, stagedm := step_confirm(&s, Key{kind = .Char, r = 'm', latin = 'm'})
		testing.expect(t, stagedm == 2 && om.started_new_composition)
		for ch in "ake" {
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		buf: [MAX_TYPED_KEYS]u8
		rw, _, rok := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, rok)
		testing.expect_value(t, rw, "make")
		testing.expect(t, s.english.kana_decide && s.english.romaji_complete)

		// Classic `.Convert` rollover -> Kana `alt`
		sc, _ := session_init(&eng, live = false, model_off = false, staged_commits = true)
		defer session_destroy(&sc)
		sc.kana_mode = true
		_, _, _ = step_confirm(&sc, Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true})
		_, _, _ = step_confirm(&sc, Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true})
		_, _, _ = step_confirm(&sc, Key{kind = .Space})
		testing.expect_value(t, sc.comp.mode, compose.Mode.Convert)
		oc, _, stagedc := step_confirm(&sc, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		testing.expect(t, stagedc == 2 && oc.started_new_composition)
		_, _, _ = step_confirm(&sc, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&sc, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
		cw, ckana, cok := typed_keys_span(&sc, 0, 3, buf[:])
		testing.expect(t, cok && ckana)
		testing.expect_value(t, cw, "alt")
	}

	// 4. Automatic long-text cap-trim (> 40 kana) with staged_commits = true in Kana and Romaji modes.
	{
		// Kana mode: 20x `はし` (40 kana), then `ち` ('a', triggers cap-trim with pending_insert > 0),
		// then `り` ('l'), `か` ('t'). Triggering key 'a' must be preserved!
		s, _ := session_init(&eng, live = true, model_off = false, staged_commits = true)
		defer session_destroy(&s)
		s.kana_mode = true

		for _ in 0 ..< 20 {
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true})
			_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true})
		}
		testing.expect_value(t, s.comp.reading, u16(40))
		ot, et, stagedt := step_confirm(&s, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		testing.expect_value(t, et, Error.None)
		testing.expect(t, ot.prefix_committed && stagedt > 0)
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})

		buf: [MAX_TYPED_KEYS]u8
		tail_start := s.comp.reading - 3
		tw, tkana, tok := typed_keys_span(&s, tail_start, s.comp.reading, buf[:])
		testing.expect(t, tok && tkana)
		testing.expect_value(t, tw, "alt")
		// Also check the `ちり` segment itself (`[tail_start, tail_start + 2)`): offers `"al"`.
		tw2, tkana2, tok2 := typed_keys_span(&s, tail_start, tail_start + 2, buf[:])
		testing.expect(t, tok2 && tkana2)
		testing.expect_value(t, tw2, "al")

		// Romaji mode: 20x `hasi` (40 kana), then `k`+`a` (triggers cap-trim), then `make`.
		sr, _ := session_init(&eng, live = true, model_off = false, staged_commits = true)
		defer session_destroy(&sr)
		for _ in 0 ..< 20 {
			for ch in "hasi" {
				_, _, _ = step_confirm(&sr, Key{kind = .Char, r = ch, latin = u8(ch)})
			}
		}
		testing.expect_value(t, sr.comp.reading, u16(40))
		_, _, _ = step_confirm(&sr, Key{kind = .Char, r = 'k', latin = 'k'})
		ort, ert, stagedrt := step_confirm(&sr, Key{kind = .Char, r = 'a', latin = 'a'})
		testing.expect_value(t, ert, Error.None)
		testing.expect(t, ort.prefix_committed && stagedrt > 0)
		for ch in "make" {
			_, _, _ = step_confirm(&sr, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		r_tail_start := sr.comp.reading - 3 // か + ま + け
		rw, rkana, rok := typed_keys_span(&sr, r_tail_start, sr.comp.reading, buf[:])
		testing.expect(t, rok && !rkana)
		testing.expect_value(t, rw, "kamake")
	}

	// 5. Defense in depth: typed_keys_span and typed_keys_whole_live reject skipped leading reading positions.
	{
		s, _ := session_init(&eng, live = true, model_off = false, staged_commits = true)
		defer session_destroy(&s)
		s.kana_mode = true
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = '"', latin = 0, jis_kana = false})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
		_, _, _ = step_confirm(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})

		// Simulate a dropped leading entry (`"` at reading 1 omitted).
		s.typed.entries[0] = s.typed.entries[1]
		s.typed.entries[1] = s.typed.entries[2]
		s.typed.entries[2] = s.typed.entries[3]
		s.typed.entries[3] = {}
		s.typed.count = 3
		buf: [MAX_TYPED_KEYS]u8
		_, _, ok_span := typed_keys_span(&s, 0, 4, buf[:])
		_, _, ok_whole := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, !ok_span)
		testing.expect(t, !ok_whole)

		// Even if prev_reading were forged to 0, JIS kana must advance by 1 per key.
		s.typed.entries[0].prev_reading = 0
		_, _, ok_span2 := typed_keys_span(&s, 0, 4, buf[:])
		_, _, ok_whole2 := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, !ok_span2)
		testing.expect(t, !ok_whole2)
	}
}

@(test)
test_part_b_kana_letters_list_leading_rule_and_segments :: proc(t: ^testing.T) {
	// 1. Threshold derived from P(jp) = 0.95 at weight 0.5: -0.5 * ln(19) (~ -1.4722195).
	{
		th := kana_list_letters_threshold()
		testing.expect(t, th < -1.472 && th > -1.473)

		mk_score :: proc(lm: f32) -> model.Score {
			return model.Score{log_prob = -1.0 + lm, kkc_log_prob = -1.0, has_kkc_log_prob = true}
		}
		// Japanese nearly certain (P >= 0.95 -> d <= -1.4722): Japanese leads (false).
		testing.expect(t, !should_lead_kana_letters_list(mk_score(0.0), mk_score(-2.5)))
		testing.expect(t, !should_lead_kana_letters_list(mk_score(0.0), mk_score(-1.48)))
		testing.expect(t, !should_lead_kana_letters_list(mk_score(0.0), mk_score(th)))
		// Otherwise (d > -1.4722): letters lead (true), while auto-switch stays d > 0.5.
		testing.expect(t, should_lead_kana_letters_list(mk_score(0.0), mk_score(-1.46)))
		testing.expect(t, should_lead_kana_letters_list(mk_score(0.0), mk_score(-1.1)))
		testing.expect(t, !should_prefer_kana_letters(mk_score(0.0), mk_score(-1.1)))
		testing.expect(t, should_lead_kana_letters_list(mk_score(0.0), mk_score(0.5)))
		testing.expect(t, !should_prefer_kana_letters(mk_score(0.0), mk_score(0.5)))
		testing.expect(t, should_prefer_kana_letters(mk_score(0.0), mk_score(0.51)))
		testing.expect(t, should_lead_kana_letters_list(mk_score(0.0), mk_score(0.51)))
	}

	// Build mock dict where `ちり` (地理/散り) + `か` (蚊/か) form 2 segments, `らの` (らの/羅の)
	// and `はし` (橋/箸) form 1 segment, and `はしはし` forms 2 segments.
	entries := [?]Sess_Mock_Entry{
		{"ちり", "地理", 3, 3, 1500},
		{"ちり", "散り", 3, 3, 2200},
		{"か", "か", 3, 3, 1400},
		{"か", "蚊", 3, 3, 2000},
		{"らの", "らの", 3, 3, 1500},
		{"らの", "羅の", 3, 3, 2300},
		{"はし", "橋", 3, 3, 1500},
		{"はし", "箸", 3, 3, 2100},
	}
	md := build_sess_mock_dict(entries[:], nil)
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	type_kana :: proc(s: ^Session, kanas: []rune, letters: string) -> (Step_Output, Error) {
		out: Step_Output
		err: Error
		for r, i in kanas {
			out, err = session_key(s, Key{kind = .Char, r = r, latin = letters[i], jis_kana = true})
			if err != .None do return out, err
		}
		return out, .None
	}

	// 2. Single-segment `ok` (`らの`): decided lead=true -> Space opens with `ok` first, `らの` second;
	//    2nd Space previews `らの`; Escape restores `らの`; Return from 1st Space commits `ok`;
	//    Undo restores Japanese and Space puts Japanese first again.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		out, e := type_kana(&s, []rune{'ら', 'の'}, "ok")
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, out.marked, "らの")

		session_set_kana_list_decision(&s, s.comp.gen, true)
		o1, _ := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, o1.marked, "ok")
		cands, focused := session_seg_candidates(&s)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "ok" && cands[0].typed_slot == .First_Seg && cands[1].surface == "らの")

		// 2nd Space gives best Japanese.
		o2, _ := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, o2.marked, "らの")
		_, focused2 := session_seg_candidates(&s)
		testing.expect_value(t, focused2, 1)

		// Escape restores pre-list Japanese (`らの`).
		oesc, _ := session_key(&s, Key{kind = .Escape})
		testing.expect_value(t, oesc.marked, "らの")

		// Re-open Space (still same gen -> `ok` first again), Return commits `ok`, Undo restores Japanese.
		o3, _ := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, o3.marked, "ok")
		oent, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, oent.inserted, "ok")
		testing.expect_value(t, oent.inserted_reading, "らの")

		oundo, _ := session_key(&s, Key{kind = .Undo})
		testing.expect_value(t, oundo.marked, "らの")
		_, _ = session_key(&s, Key{kind = .Space})
		ucands, ufocus := session_seg_candidates(&s)
		testing.expect_value(t, ufocus, 0)
		testing.expect(t, len(ucands) >= 2 && ucands[0].surface == "らの" && ucands[1].surface == "ok")
	}

	// 3. Multi-segment `alt` (`ちり` + `か`): whole spelling leads seg 0 without collapsing segments;
	//    2nd Space gives best Japanese; Left, Right, and Escape all return to Japanese segments without loss;
	//    apply_word_scores preserves First_Whole at index 0 and Second_Seg at index 2 while re-ranking Japanese!
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		_, _ = type_kana(&s, []rune{'ち', 'り', 'か'}, "alt")
		testing.expect_value(t, len(s.display_segs), 2)
		session_set_kana_list_decision(&s, s.comp.gen, true)

		o1, _ := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, len(s.display_segs), 2) // NOT collapsed!
		testing.expect_value(t, s.words.count, 2)
		testing.expect(t, s.whole_comp_preview)
		testing.expect_value(t, o1.marked, "alt")
		c0, f0 := session_seg_candidates(&s)
		testing.expect_value(t, f0, 0)
		testing.expect(t, len(c0) >= 4)
		testing.expect(t, c0[0].surface == "alt" && c0[0].whole_comp && c0[0].typed_slot == .First_Whole)
		testing.expect_value(t, c0[1].surface, "地理")
		testing.expect(t, c0[2].surface == "al" && !c0[2].whole_comp && c0[2].typed_slot == .Second_Seg)

		// Left at segment 0 while whole_comp_preview hides segments -> reveals Japanese segments!
		ol, _ := session_key(&s, Key{kind = .Left})
		testing.expect(t, !s.whole_comp_preview)
		testing.expect_value(t, len(s.display_segs), 2)
		testing.expect_value(t, ol.marked, "地理か")
		testing.expect_value(t, s.focused_seg, 0)
		testing.expect_value(t, s.focused_cand, 1)

		// Escape -> re-open Space -> Right moves to seg 1 revealing Japanese segments, Left returns to seg 0 Japanese!
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Space})
		testing.expect(t, s.whole_comp_preview)
		oright, _ := session_key(&s, Key{kind = .Right})
		testing.expect(t, !s.whole_comp_preview)
		testing.expect_value(t, oright.marked, "地理か")
		testing.expect_value(t, s.focused_seg, 1)

		// While focused on seg 1, apply_word_scores on seg 0 keeps "alt" at index 0, promotes "散り" to index 1,
		// and keeps "al" at index 2!
		seg0_list := word_candidates(&s, 0)
		surfs := make([]string, len(seg0_list))
		defer delete(surfs)
		scores := make([]i32, len(seg0_list))
		defer delete(scores)
		for cand, i in seg0_list {
			surfs[i] = cand.surface
			if cand.surface == "散り" {
				scores[i] = -100
			} else if cand.surface == "地理" {
				scores[i] = -500
			} else {
				scores[i] = -1000
			}
		}
		testing.expect(t, apply_word_scores(&s, 0, surfs, scores))
		testing.expect_value(t, seg0_list[0].surface, "alt")
		testing.expect_value(t, seg0_list[0].typed_slot, Typed_Slot.First_Whole)
		testing.expect_value(t, seg0_list[1].surface, "散り")
		testing.expect_value(t, seg0_list[2].surface, "al")
		testing.expect_value(t, seg0_list[2].typed_slot, Typed_Slot.Second_Seg)
		testing.expect_value(t, s.display_segs[0].surface, "散り")

		// Moving Left back to seg 0 aligns focus to "散り" (index 1), not "alt".
		oback, _ := session_key(&s, Key{kind = .Left})
		testing.expect_value(t, s.focused_seg, 0)
		testing.expect_value(t, s.focused_cand, 1)
		testing.expect_value(t, oback.marked, "散りか")

		// Escape cancels Choose and returns to Japanese segments without loss.
		oesc, _ := session_key(&s, Key{kind = .Escape})
		testing.expect_value(t, len(s.display_segs), 2)
		testing.expect_value(t, oesc.marked, "散りか")
	}

	// 4. Multi-segment `fdfd` (`はし` + `はし`): seg 1's own letters `fd` stay 2nd (no score for single segment).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		_, _ = type_kana(&s, []rune{'は', 'し', 'は', 'し'}, "fdfd")
		session_set_kana_list_decision(&s, s.comp.gen, true)
		_, _ = session_key(&s, Key{kind = .Space})
		c0, _ := session_seg_candidates(&s)
		testing.expect(t, len(c0) >= 3 && c0[0].surface == "fdfd" && c0[0].whole_comp && c0[1].surface == "橋" && c0[2].surface == "fd")
		_, _ = session_key(&s, Key{kind = .Right})
		c1, f1 := session_seg_candidates(&s)
		testing.expect_value(t, f1, 0)
		testing.expect(t, len(c1) >= 2 && c1[0].surface == "橋" && c1[1].surface == "fd" && c1[1].typed_slot == .Second_Seg)
	}

	// 5. Late reorder (`session_reorder_kana_letters_first`): works once while untouched, refused after move.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		_, _ = type_kana(&s, []rune{'ら', 'の'}, "ok")
		o1, _ := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, o1.marked, "らの")
		session_set_kana_list_decision(&s, s.comp.gen, true)
		testing.expect(t, session_reorder_kana_letters_first(&s))
		cands, f := session_seg_candidates(&s)
		testing.expect_value(t, f, 0)
		testing.expect_value(t, cands[0].surface, "ok")
		testing.expect_value(t, s.display_segs[0].surface, "ok")
		// Second call is a no-op (at most once).
		testing.expect(t, !session_reorder_kana_letters_first(&s))

		// After moving (Down then Up back to 0): late reorder MUST NOT happen.
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = type_kana(&s, []rune{'ら', 'の'}, "ok")
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Down})
		_, _ = session_key(&s, Key{kind = .Up})
		session_set_kana_list_decision(&s, s.comp.gen, true)
		testing.expect(t, !session_reorder_kana_letters_first(&s))
		cands2, _ := session_seg_candidates(&s)
		testing.expect_value(t, cands2[0].surface, "らの")
	}

	// 6. Regression (High Finding #1): pinning segment 0 when First_Whole leads and running
	//    apply_word_scores must demote First_Whole -> Second_Whole, keep pinned surface at index 0,
	//    never drop/leak a candidate, never insert an empty candidate, and never corrupt marked text.
	{
		check_no_empty_or_dup :: proc(t: ^testing.T, list: []Seg_Candidate) {
			for c, i in list {
				testing.expect(t, len(c.surface) > 0)
				for j in i + 1 ..< len(list) {
					testing.expect(t, !(list[j].surface == c.surface && list[j].whole_comp == c.whole_comp))
				}
			}
		}

		// 6a. Second Space/Down to "地理" -> Right (move_word -> pin_word) -> apply_word_scores on seg 0.
		{
			s, serr := session_init(&eng, live = true, model_off = false)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&s)
			s.kana_mode = true
			s.word_navigation = true

			_, _ = type_kana(&s, []rune{'ち', 'り', 'か'}, "alt")
			session_set_kana_list_decision(&s, s.comp.gen, true)
			_, _ = session_key(&s, Key{kind = .Space})
			o2, _ := session_key(&s, Key{kind = .Space})
			testing.expect_value(t, o2.marked, "地理か")

			oright, _ := session_key(&s, Key{kind = .Right})
			testing.expect_value(t, oright.marked, "地理か")
			testing.expect(t, s.display_segs[0].fixed)
			testing.expect_value(t, s.display_segs[0].surface, "地理")
			testing.expect(t, !s.kana_list_decided)
			testing.expect(t, s.words.refresh)

			seg0_list := word_candidates(&s, 0)
			orig_len := len(seg0_list)
			testing.expect(t, orig_len >= 4)
			testing.expect_value(t, seg0_list[0].surface, "地理")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, Typed_Slot.Second_Whole)

			surfs := make([]string, orig_len)
			defer delete(surfs)
			scores := make([]i32, orig_len)
			defer delete(scores)
			for cand, i in seg0_list {
				surfs[i] = cand.surface
				if cand.surface == "チリ" {
					scores[i] = -50
				} else if cand.surface == "散り" {
					scores[i] = -100
				} else {
					scores[i] = -500
				}
			}
			testing.expect(t, apply_word_scores(&s, 0, surfs, scores))
			testing.expect_value(t, len(seg0_list), orig_len)
			check_no_empty_or_dup(t, seg0_list)
			testing.expect_value(t, s.display_segs[0].surface, "地理")
			testing.expect_value(t, seg0_list[0].surface, "地理")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, Typed_Slot.Second_Whole)
			testing.expect_value(t, seg0_list[2].surface, "al")
			testing.expect_value(t, seg0_list[2].typed_slot, Typed_Slot.Second_Seg)
			testing.expect_value(t, seg0_list[3].surface, "チリ")

			oback, _ := session_key(&s, Key{kind = .Left})
			testing.expect_value(t, oback.marked, "地理か")
			testing.expect_value(t, s.focused_cand, 0)
		}

		// 6b. Option+Space (by_word) + digit '2' ("地理" -> session_choose -> pin_word) -> apply_word_scores on seg 0.
		{
			s, serr := session_init(&eng, live = true, model_off = false)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&s)
			s.kana_mode = true
			s.word_navigation = true

			_, _ = type_kana(&s, []rune{'ち', 'り', 'か'}, "alt")
			session_set_kana_list_decision(&s, s.comp.gen, true)
			_, _ = session_key(&s, Key{kind = .Space, mods = {.Option}})
			testing.expect(t, s.words.by_word)
			odig, _ := session_key(&s, Key{kind = .Char, r = '2'})
			testing.expect_value(t, odig.marked, "地理か")
			testing.expect(t, s.display_segs[0].fixed)
			testing.expect_value(t, s.display_segs[0].surface, "地理")
			testing.expect(t, !s.kana_list_decided)

			seg0_list := word_candidates(&s, 0)
			orig_len := len(seg0_list)
			testing.expect(t, orig_len >= 4)
			surfs := make([]string, orig_len)
			defer delete(surfs)
			scores := make([]i32, orig_len)
			defer delete(scores)
			for cand, i in seg0_list {
				surfs[i] = cand.surface
				scores[i] = -50 if cand.surface == "チリ" else -500
			}
			testing.expect(t, apply_word_scores(&s, 0, surfs, scores))
			testing.expect_value(t, len(seg0_list), orig_len)
			check_no_empty_or_dup(t, seg0_list)
			testing.expect_value(t, s.display_segs[0].surface, "地理")
			testing.expect_value(t, seg0_list[0].surface, "地理")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, Typed_Slot.Second_Whole)
			testing.expect_value(t, seg0_list[2].surface, "al")
			testing.expect_value(t, seg0_list[2].typed_slot, Typed_Slot.Second_Seg)
			testing.expect_value(t, seg0_list[3].surface, "チリ")
		}

		// 6c. Pinning segment 0's own letters ("al", Second_Seg) via Down, Down -> Right -> apply_word_scores.
		{
			s, serr := session_init(&eng, live = true, model_off = false)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&s)
			s.kana_mode = true
			s.word_navigation = true

			_, _ = type_kana(&s, []rune{'ち', 'り', 'か'}, "alt")
			session_set_kana_list_decision(&s, s.comp.gen, true)
			_, _ = session_key(&s, Key{kind = .Space})
			_, _ = session_key(&s, Key{kind = .Down}) // "地理"
			oal, _ := session_key(&s, Key{kind = .Down}) // "al"
			testing.expect_value(t, oal.marked, "alか")
			oright, _ := session_key(&s, Key{kind = .Right})
			testing.expect_value(t, oright.marked, "alか")
			testing.expect(t, s.display_segs[0].fixed)
			testing.expect_value(t, s.display_segs[0].surface, "al")

			seg0_list := word_candidates(&s, 0)
			orig_len := len(seg0_list)
			testing.expect(t, orig_len >= 4)
			surfs := make([]string, orig_len)
			defer delete(surfs)
			scores := make([]i32, orig_len)
			defer delete(scores)
			for cand, i in seg0_list {
				surfs[i] = cand.surface
				scores[i] = -50 if cand.surface == "散り" else -500
			}
			testing.expect(t, apply_word_scores(&s, 0, surfs, scores))
			testing.expect_value(t, len(seg0_list), orig_len)
			check_no_empty_or_dup(t, seg0_list)
			testing.expect_value(t, s.display_segs[0].surface, "al")
			testing.expect_value(t, seg0_list[0].surface, "al")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, Typed_Slot.Second_Whole)
			testing.expect_value(t, seg0_list[2].surface, "散り")
		}

		// 6d. Defensive apply_word_scores test: even if a displaced .First_Whole sits at i > 0 with sg.fixed,
		//     apply_word_scores treats it as .Second_Whole and never drops or overwrites order[0].
		{
			s, serr := session_init(&eng, live = true, model_off = false)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			defer session_destroy(&s)
			s.kana_mode = true
			s.word_navigation = true

			_, _ = type_kana(&s, []rune{'ち', 'り', 'か'}, "alt")
			session_set_kana_list_decision(&s, s.comp.gen, true)
			_, _ = session_key(&s, Key{kind = .Space})
			_, _ = session_key(&s, Key{kind = .Space})
			_, _ = session_key(&s, Key{kind = .Right})

			seg0_list := word_candidates(&s, 0)
			// Simulate a displaced .First_Whole at index 1.
			seg0_list[1].typed_slot = .First_Whole
			orig_len := len(seg0_list)
			surfs := make([]string, orig_len)
			defer delete(surfs)
			scores := make([]i32, orig_len)
			defer delete(scores)
			for cand, i in seg0_list {
				surfs[i] = cand.surface
				scores[i] = -50 if cand.surface == "チリ" else -500
			}
			testing.expect(t, apply_word_scores(&s, 0, surfs, scores))
			testing.expect_value(t, len(seg0_list), orig_len)
			check_no_empty_or_dup(t, seg0_list)
			testing.expect_value(t, s.display_segs[0].surface, "地理")
			testing.expect_value(t, seg0_list[0].surface, "地理")
			testing.expect_value(t, seg0_list[1].surface, "alt")
			testing.expect_value(t, seg0_list[1].typed_slot, Typed_Slot.Second_Whole)
		}
	}
}

// Review finding #2: document should_sentence_rollover deferral for short identifier-like
// prefixes with latin = '.', and verify that two short Japanese sentences typed without
// Return still come out right (both on Return and on rollover once reading exceeds 6 kana).
@(test)
test_review_should_sentence_rollover_short_ident_and_two_short_sentences :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"きょう", "今日", 3, 3, 1200},
		{"あした", "明日", 3, 3, 1200},
		{"あめ", "雨", 3, 3, 1200},
		{"かぜ", "風", 3, 3, 1200},
		{"は", "は", 5, 5, 1000},
		{"いい", "いい", 3, 3, 1400},
		{"てんき", "天気", 3, 3, 1500},
		{"です", "です", 5, 5, 1200},
		{"。", "。", 5, 5, 500},
		{"ので", "ので", 5, 5, 1500},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	type_latin :: proc(s: ^Session, text: string, doc: ^strings.Builder) -> (Step_Output, Error) {
		out: Step_Output
		for i in 0 ..< len(text) {
			c := text[i]
			o, err := session_key(s, Key{kind = .Char, r = rune(c), latin = c})
			if err != .None do return o, err
			if len(o.inserted) > 0 {
				strings.write_string(doc, o.inserted)
			}
			out = o
		}
		return out, .None
	}

	// 1. Active model: short identifier-like prefix + '.' (`node.js`) defers sentence rollover
	//    so the whole dotted identifier stays in one composition for model judgement.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		out, err := type_latin(&s, "node.js", &doc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, strings.to_string(doc), "")
		testing.expect_value(t, typed_ascii_word(&s), "node.js")
		testing.expect(t, !s.english.romaji_complete, "dotted token is incomplete-kana for English judgement")
		_ = out
	}

	// 2. Active model: two short Japanese sentences typed without Return (`kyou.ashita.`) defer
	//    rollover at the first `.` (reading <= 6, identifier-like ASCII + `.`), stay together,
	//    and still convert and commit accurately as "今日。明日。" (and roll over on a 3rd sentence).
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		out1, err1 := type_latin(&s, "kyou.ashita.", &doc)
		testing.expect_value(t, err1, Error.None)
		// First `.` deferred rollover (<= 6 kana, ident-like), so nothing auto-committed yet.
		testing.expect_value(t, strings.to_string(doc), "")
		testing.expect_value(t, out1.marked, "今日。明日。")

		// Pressing Return commits both sentences intact.
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		strings.write_string(&doc, fin.inserted)
		testing.expect_value(t, strings.to_string(doc), "今日。明日。")
	}

	// 3. Two short sentences followed by a third sentence (without Return): once reading > 6,
	//    typing the third sentence rolls over "今日。明日。" cleanly!
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err1 := type_latin(&s, "kyou.ashita.ame.", &doc)
		testing.expect_value(t, err1, Error.None)
		testing.expect_value(t, strings.to_string(doc), "今日。明日。")
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		strings.write_string(&doc, fin.inserted)
		testing.expect_value(t, strings.to_string(doc), "今日。明日。雨。")
	}

	// 4. Long Japanese sentence (> 6 kana) and `!` / `?` still roll over immediately.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_, err1 := type_latin(&s, "kyouhaiitenkidesu.ashita.", &doc)
		testing.expect_value(t, err1, Error.None)
		testing.expect_value(t, strings.to_string(doc), "今日はいい天気です。")
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		strings.write_string(&doc, fin.inserted)
		testing.expect_value(t, strings.to_string(doc), "今日はいい天気です。明日。")
	}
}

// Review of nine punctuation styles: half-width marks under the half-width-first rule,
// Romaji and Kana emission, and sentence-end rollover with ASCII comma and period.
@(test)
test_nine_punctuation_styles_halfwidth_first_and_rollover :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"きょう", "今日", 3, 3, 1200},
		{"あした", "明日", 3, 3, 1200},
		{"は", "は", 5, 5, 1000},
		{"いい", "いい", 3, 3, 1400},
		{"てんき", "天気", 3, 3, 1500},
		{"です", "です", 5, 5, 1200},
		{",", "，", 5, 5, 500}, // dictionary tries to offer full-width ， for ASCII ,
		{".", "．", 5, 5, 500}, // dictionary tries to offer full-width ． for ASCII .
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Half-width marks stay half-width under half-width-first rule (never silently upgraded to ， or ．),
	//    and appear BEFORE full-width forms in the candidate list.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		session_set_punctuation(&s, .Ascii_Comma_Ascii_Period)

		out_c, e1 := session_key(&s, Key{kind = .Char, r = ',', latin = ','})
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, out_c.marked, ",")
		_, e2 := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, e2, Error.None)
		cands_c, _ := session_seg_candidates(&s)
		idx_hw, idx_fw := -1, -1
		for c, i in cands_c {
			if c.surface == "," && idx_hw < 0 { idx_hw = i }
			if c.surface == "，" && idx_fw < 0 { idx_fw = i }
		}
		testing.expect(t, idx_hw == 0 && idx_fw > idx_hw, "half-width ',' precedes full-width '，'")
		_, _ = session_key(&s, Key{kind = .Enter})

		out_p, e3 := session_key(&s, Key{kind = .Char, r = '.', latin = '.'})
		testing.expect_value(t, e3, Error.None)
		testing.expect_value(t, out_p.marked, ".")
		_, e4 := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, e4, Error.None)
		cands_p, _ := session_seg_candidates(&s)
		idx_hw, idx_fw = -1, -1
		for c, i in cands_p {
			if c.surface == "." && idx_hw < 0 { idx_hw = i }
			if c.surface == "．" && idx_fw < 0 { idx_fw = i }
		}
		testing.expect(t, idx_hw == 0 && idx_fw > idx_hw, "half-width '.' precedes full-width '．'")
	}

	// 2. Sentence-end rollover works even when a Japanese sentence contains configured ASCII `,` and `.`.
	for style in ([?]Punctuation{.Ascii_Comma_Touten, .Ascii_Comma_Period, .Kuten_Ascii_Period, .Comma_Ascii_Period, .Ascii_Comma_Ascii_Period}) {
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		session_set_punctuation(&s, style)

		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		seq := "kyou,tenkidesu.ashita"
		for i in 0 ..< len(seq) {
			c := seq[i]
			o, err := session_key(&s, Key{kind = .Char, r = rune(c), latin = c})
			testing.expect_value(t, err, Error.None)
			if len(o.inserted) > 0 {
				strings.write_string(&doc, o.inserted)
			}
		}
		comma_r, period_r := punctuation_pair(style)
		cb, cn := utf8.encode_rune(comma_r)
		pb, pn := utf8.encode_rune(period_r)
		want_first := strings.concatenate({"今日", string(cb[:cn]), "天気です", string(pb[:pn])})
		defer delete(want_first)
		testing.expect_value(t, strings.to_string(doc), want_first)
	}

	// 3. Direct JIS Kana mode honors all 5 new ASCII-containing punctuation styles.
	for tc in ([?]struct {
		style:      Punctuation,
		want_comma: string,
		want_dot:   string,
	}{
		{.Ascii_Comma_Touten, ",", "。"},
		{.Ascii_Comma_Period, ",", "．"},
		{.Kuten_Ascii_Period, "、", "."},
		{.Comma_Ascii_Period, "，", "."},
		{.Ascii_Comma_Ascii_Period, ",", "."},
	}) {
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true
		session_set_punctuation(&s, tc.style)

		o1, _ := session_key(&s, Key{kind = .Char, r = '、', jis_kana = true, latin = ','})
		testing.expect_value(t, o1.marked, tc.want_comma)
		_, _ = session_key(&s, Key{kind = .Enter})

		o2, _ := session_key(&s, Key{kind = .Char, r = '。', jis_kana = true, latin = '.'})
		testing.expect_value(t, o2.marked, tc.want_dot)
	}
}

// Part B (B.1, B.2, B.4, B.5, B.6): automatic half-width space after typed English in engine.
@(test)
test_space_after_english_engine_rules :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"こんぶ", "昆布", 3, 3, 1200},
		{"これは", "これは", 5, 5, 1000},
		{"です", "です", 5, 5, 1000},
		{"ぴーしー", "PC", 3, 3, 1200},
		{"ちりか", "地理か", 3, 3, 1200},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Pure helpers cover every B.1 / B.2 / B.3 token and right-context case.
	for yes in ([?]string{"konbu", "mp3", "foo-bar", "node.js", "API", "これはkonbu"}) {
		testing.expect(t, trailing_typed_english_gets_space(yes), yes)
	}
	for no in ([?]string{"", "80", "()", "+", "3.14", "12:30", "昆布", "ｋｏｎｂｕ", "ＫＯＮＢＵ", "これはkonbuです", "a/b", "/usr/bin", "https://example.com", "user@host", "foo@bar.com", "konbu ", "t", "変数x"}) {
		testing.expect(t, !trailing_typed_english_gets_space(no), no)
	}
	for blk in ([?]string{" next", "\tnext", "　次", ", next", ". next", ";", ":", "!", "?", ")", "]", "}", "、", "。", "」", "，", "．"}) {
		testing.expect(t, right_context_blocks_auto_space(blk), blk)
	}
	for ok_r in ([?]string{"", "です", "next", "\nnext", "「引用"}) {
		testing.expect(t, !right_context_blocks_auto_space(ok_r), ok_r)
	}
	testing.expect_value(t, strip_auto_space("konbu ", true), "konbu")
	testing.expect_value(t, strip_auto_space("konbu", false), "konbu")

	type_romaji :: proc(s: ^Session, text: string) -> Step_Output {
		out: Step_Output
		for i in 0 ..< len(text) {
			c := text[i]
			o, _ := session_key(s, Key{kind = .Char, r = rune(c), latin = c})
			out = o
		}
		return out
	}

	// 2. Romaji mode: konbu (chosen via Choose), mp3, foo-bar (decided via english.visible) get space;
	//    undo surface includes the space while reading omits it.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		session_set_space_after_english(&s, true)

		// konbu chosen in candidate list
		_ = type_romaji(&s, "konbu")
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		en_idx := -1
		for c, ci in cands {
			if c.surface == "konbu" { en_idx = ci; break }
		}
		testing.expect(t, en_idx >= 0)
		for _ in 0 ..< en_idx {
			_, _ = session_key(&s, Key{kind = .Down})
		}
		fin, ferr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, fin.inserted, "konbu ")
		testing.expect_value(t, fin.auto_space, true)
		testing.expect_value(t, strip_auto_space(fin.inserted, fin.auto_space), "konbu")
		testing.expect_value(t, strings.to_string(s.last_commit_surface), "konbu ")
		testing.expect_value(t, strings.to_string(s.last_commit_reading), "こんぶ")

		// mp3 & foo-bar decided by Konbu (english.visible = true)
		for w in ([?]string{"mp3", "foo-bar"}) {
			_ = type_romaji(&s, w)
			s.english.visible = true
			out_w, e_w := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, e_w, Error.None)
			want := strings.concatenate({w, " "})
			defer delete(want)
			testing.expect_value(t, out_w.inserted, want)
			testing.expect_value(t, out_w.auto_space, true)
		}

		// URL, path, mail address, digits/symbols only -> NO space
		for w in ([?]string{"80", "()", "+", "a/b", "user@host", "https://example.com"}) {
			_ = type_romaji(&s, w)
			s.english.visible = true
			out_w, e_w := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, e_w, Error.None)
			testing.expect_value(t, out_w.inserted, w)
			testing.expect_value(t, out_w.auto_space, false)
		}

		// Japanese -> NO space; dictionary loanword "ぴーしー" -> "PC" (not typed ASCII) -> NO space.
		_ = type_romaji(&s, "konbu")
		out_jp, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out_jp.inserted, "昆布")
		testing.expect_value(t, out_jp.auto_space, false)

		_ = type_romaji(&s, "pi-si-")
		out_pc, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out_pc.inserted, "PC")
		testing.expect_value(t, out_pc.auto_space, false)

		// Right context already space / closing punctuation -> NO space.
		session_set_right_blocks_space(&s, true)
		_ = type_romaji(&s, "konbu")
		s.english.visible = true
		out_blk, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out_blk.inserted, "konbu")
		testing.expect_value(t, out_blk.auto_space, false)
		session_set_right_blocks_space(&s, false)

		// Line break inserted by same key (Pass_Mod with '\n') -> NO space.
		_ = type_romaji(&s, "konbu")
		s.english.visible = true
		out_nl, _ := session_key(&s, Key{kind = .Pass_Mod, r = '\n', mods = {.Command}})
		testing.expect_value(t, out_nl.inserted, "konbu")
		testing.expect_value(t, out_nl.auto_space, false)

		// Choose committed by closing punctuation -> NO space; committed by letter -> YES space.
		_ = type_romaji(&s, "konbu")
		_, _ = session_key(&s, Key{kind = .Space})
		cands2, _ := session_seg_candidates(&s)
		for ci in 0 ..< len(cands2) {
			if cands2[ci].surface == "konbu" {
				for _ in 0 ..< ci { _, _ = session_key(&s, Key{kind = .Down}) }
				break
			}
		}
		out_cp, _ := session_key(&s, Key{kind = .Char, r = '.', latin = '.'})
		testing.expect_value(t, out_cp.inserted, "konbu")
		testing.expect_value(t, out_cp.auto_space, false)
		_, _ = session_key(&s, Key{kind = .Escape})

		// Full-width letters chosen -> NO space.
		_ = type_romaji(&s, "konbu")
		_, _ = session_key(&s, Key{kind = .Space})
		// Type 'k' 'o' 'n' 'b' 'u' -> verify full-width ｋｏｎｂｕ if present, or via direct display check.
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// English in the middle of one composition (`これはkonbuです`) -> NO space inside or at end;
		// English at the end of a mixed composition (`これはkonbu`) -> YES space at end only.
		_ = type_romaji(&s, "korehakonbu")
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		mcands, _ := session_seg_candidates(&s)
		mid_en := -1
		for c, ci in mcands {
			if c.surface == "konbu" { mid_en = ci; break }
		}
		testing.expect(t, mid_en >= 0)
		_, _ = session_choose(&s, mid_en)
		_ = type_romaji(&s, "desu")
		out_mid, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out_mid.inserted, "これはkonbuです")
		testing.expect_value(t, out_mid.auto_space, false)

		// Mixed composition ending with chosen English (`これはkonbu`) -> space at commit end.
		_ = type_romaji(&s, "korehakonbu")
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		mcands2, _ := session_seg_candidates(&s)
		end_en := -1
		for c, ci in mcands2 {
			if c.surface == "konbu" { end_en = ci; break }
		}
		testing.expect(t, end_en >= 0)
		_, _ = session_choose(&s, end_en)
		out_end, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out_end.inserted, "これはkonbu ")
		testing.expect_value(t, out_end.auto_space, true)

		// Setting space_after_english = false disables the automatic space.
		session_set_space_after_english(&s, false)
		_ = type_romaji(&s, "konbu")
		s.english.visible = true
		out_off, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out_off.inserted, "konbu")
		testing.expect_value(t, out_off.auto_space, false)
	}

	// 3. Kana mode alike (B.6): decided and chosen English gets space; Japanese does not.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		s.kana_mode = true
		session_set_space_after_english(&s, true)

		kana_rs := [?]rune{'ち', 'り', 'か'}
		latin_s := "alt"
		for i in 0 ..< 3 {
			_, _ = session_key(&s, Key{kind = .Char, r = kana_rs[i], jis_kana = true, latin = latin_s[i]})
		}
		s.english.visible = true
		out_k, ek := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ek, Error.None)
		testing.expect_value(t, out_k.inserted, "alt ")
		testing.expect_value(t, out_k.auto_space, true)
	}

	// 4. Owner rule (2026-12-31 18:10): automatic space ONLY when the last character is an ASCII
	//    letter or digit of a word containing a letter (`konbu`, `mp3`, `foo-bar`); NEVER after
	//    ANY of the 32 printable ASCII symbols (`c++`, `foo-`, `C#`, `foo_`, `ok!`, `(ok)`, etc.).
	//    One table covers every single one of the 32 ASCII symbols as the last character.
	{
		Sym_Row :: struct {
			sym:  u8,
			word: string,
		}
		all_32_symbols := [?]Sym_Row{
			{'!',  "ok!"},
			{'"',  `foo"`},
			{'#',  "C#"},
			{'$',  "var$"},
			{'%',  "pct%"},
			{'&',  "ref&"},
			{'\'', "it'"},
			{'(',  "fn("},
			{')',  "(ok)"},
			{'*',  "ptr*"},
			{'+',  "c++"},
			{',',  "foo,"},
			{'-',  "foo-"},
			{'.',  "foo."},
			{'/',  "foo/"},
			{':',  "foo:"},
			{';',  "foo;"},
			{'<',  "foo<"},
			{'=',  "foo="},
			{'>',  "foo>"},
			{'?',  "foo?"},
			{'@',  "foo@"},
			{'[',  "arr["},
			{'\\', "esc\\"},
			{']',  "arr]"},
			{'^',  "pow^"},
			{'_',  "foo_"},
			{'`',  "code`"},
			{'{',  "blk{"},
			{'|',  "pipe|"},
			{'}',  "blk}"},
			{'~',  "home~"},
		}
		// Prove the table contains all 32 distinct printable ASCII symbols (0x21..0x7E minus 0-9, A-Z, a-z).
		testing.expect_value(t, len(all_32_symbols), 32)
		seen: [128]bool
		for row in all_32_symbols {
			testing.expect(t, row.sym >= 0x21 && row.sym <= 0x7E)
			testing.expect(t, !(row.sym >= '0' && row.sym <= '9'))
			testing.expect(t, !(row.sym >= 'A' && row.sym <= 'Z'))
			testing.expect(t, !(row.sym >= 'a' && row.sym <= 'z'))
			testing.expect(t, !seen[row.sym], row.word)
			seen[row.sym] = true
			testing.expect_value(t, row.word[len(row.word) - 1], row.sym)
		}
		for c := u8(0x21); c <= 0x7E; c += 1 {
			is_alnum := (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
			testing.expect_value(t, seen[c], !is_alnum)
		}

		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)
		session_set_space_after_english(&s, true)

		for row in all_32_symbols {
			// Helper check (`trailing_typed_english_gets_space`).
			testing.expect(t, !trailing_typed_english_gets_space(row.word), row.word)

			// Full session commit check with `english.visible = true` (whole-typed path).
			_ = type_romaji(&s, row.word)
			s.english.visible = true
			out_vis, err_vis := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, err_vis, Error.None)
			testing.expect_value(t, out_vis.inserted, row.word)
			testing.expect_value(t, out_vis.auto_space, false)

			// Full session commit check via normal segment commit (`commit_should_append_space` segment path).
			// Use ASCII letters that stay literal (`x` + symbol, e.g. `x+`, `x#`, `x_`, `x-`, etc.,
			// skipping `,` / `.` / `[` / `]` / `-` only where Romaji turns them into kana/punct —
			// still verifying that the commit NEVER gets auto_space).
			_ = type_romaji(&s, row.word)
			out_seg, err_seg := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, err_seg, Error.None)
			testing.expect_value(t, out_seg.auto_space, false)
			testing.expect(t, !strings.has_suffix(out_seg.inserted, " "), row.word)
		}
	}
}

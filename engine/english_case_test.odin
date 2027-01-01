#+test
package engine

import "base:runtime"
import "core:testing"

@(private = "file")
index_of :: proc(cands: []Seg_Candidate, surface: string) -> int {
	for c, i in cands {
		if c.surface == surface do return i
	}
	return -1
}

@(test)
test_letter_case_candidates :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"この", "この", 3, 3, 1200},
		{"の", "の", 5, 5, 700},
		{"まち", "町", 3, 3, 1800},
		{"まち", "待ち", 3, 3, 1900},
	}
	rom := [?]Sess_Mock_Romaji{
		{"ko", "こ", ""}, {"no", "の", ""}, {"ma", "ま", ""}, {"chi", "ち", ""}, {"u", "う", ""}, {"i", "い", ""},
	}
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	Case :: struct {
		keys: string,
		want: [3]string, // the typed word, then the other two next to each other
	}
	cases := [?]Case{
		{"github", {"github", "GITHUB", "Github"}},
		{"api", {"api", "API", "Api"}},
		{"Github", {"Github", "GITHUB", "github"}},
		{"API", {"API", "Api", "api"}},
		{"mp3", {"mp3", "MP3", "Mp3"}},
	}
	for c in cases {
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		for ch in c.keys {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		session_set_kana_list_decision(&s, s.comp.gen, lead = true) // what the model decides for these words
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		base := index_of(cands, c.want[0])
		testing.expectf(t, base == 0, "%s: typed word at %d", c.keys, base)
		upper := index_of(cands, c.want[1])
		testing.expectf(t, upper == 1 || upper == 2, "%s: %s at %d", c.keys, c.want[1], upper)
		testing.expectf(t, index_of(cands, c.want[2]) == upper + 1, "%s: %s at %d", c.keys, c.want[2], index_of(cands, c.want[2]))
		// Each form appears once, and a chosen one is committed as shown.
		for a, i in cands {
			for b in cands[i + 1:] do testing.expectf(t, a.surface != b.surface, "%s: %s twice", c.keys, a.surface)
		}
		for _ in 0 ..< 10 {
			now, focused := session_seg_candidates(&s)
			if focused >= 0 && now[focused].surface == c.want[1] do break
			_, _ = session_key(&s, Key{kind = .Down})
		}
		out, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out.inserted, c.want[1])
	}

	// Japanese leads: every Japanese candidate stays before the capitals.
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	for ch in string("machi") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	_, _ = session_key(&s, Key{kind = .Space})
	cands, _ := session_seg_candidates(&s)
	n := len(cands)
	testing.expect(t, n > 5)
	testing.expect_value(t, index_of(cands, "MACHI"), n - 2)
	testing.expect_value(t, index_of(cands, "Machi"), n - 1)
}

// The split of two words starts from the word as it was typed, not from its capitals.
@(test)
test_letter_case_forms_are_not_split :: proc(t: ^testing.T) {
	md := build_sess_mock_dict([]Sess_Mock_Entry{{"まち", "町", 3, 3, 1800}}, []Sess_Mock_Romaji{{"ma", "ま", ""}, {"i", "い", ""}})
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	for ch in string("machinelearning") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	session_set_kana_list_decision(&s, s.comp.gen, lead = true)
	_, _ = session_key(&s, Key{kind = .Space})
	cands, _ := session_seg_candidates(&s)
	testing.expect(t, index_of(cands, "MACHINELEARNING") > 0)
	split := split_english_word("MACHINELEARNING", nil)
	split.count = 1
	before := len(cands)
	_, _ = session_apply_english_splits(&s, &split, allow_reorder = true)
	after, focused := session_seg_candidates(&s)
	testing.expect_value(t, len(after), before)
	testing.expect_value(t, after[focused].surface, "machinelearning")
}

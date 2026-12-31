package konbu_eval

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/kana"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"

// Word-prediction and sentence-continuation evaluation (TASK points 1, 2, and 8).
// Evaluates on eval/context.tsv, eval/long.tsv, and eval/typing.tsv split into tune/test by hash.

PREDICT_MAX_PREFIX_K :: 4

Predict_Word_Case :: struct {
	set_name:        string, // "context", "long", "typing"
	is_test:         bool,
	left:            string, // owned
	right:           string, // owned (non-empty for context right-side rows; empty for live typing)
	true_tail:       string, // owned (text following this word in sentence, used for ending/point-8 check)
	next_word:       string, // owned (immediate next aligned word in sentence, for point-8 check)
	reading:         string, // owned hiragana reading
	expected:        string, // owned target surface
	kana_runes:      int,
	kana_offs:       [65]u32, // byte offsets in `reading`
	romaji:          string,  // owned matching romaji key sequence
	romaji_key_ends: [65]u16, // cumulative romaji keys after k-th kana (1..kana_runes)
	total_romaji:    int,
}

free_predict_word_cases :: proc(cases: ^[dynamic]Predict_Word_Case) {
	for &c in cases {
		if c.left != "" do delete(c.left)
		if c.right != "" do delete(c.right)
		if c.true_tail != "" do delete(c.true_tail)
		if c.next_word != "" do delete(c.next_word)
		if c.reading != "" do delete(c.reading)
		if c.expected != "" do delete(c.expected)
		if c.romaji != "" do delete(c.romaji)
	}
	delete(cases^)
}

@(private = "file")
is_hiragana_rune :: proc(r: rune) -> bool {
	return (r >= 0x3041 && r <= 0x3096) || r == 0x30FC
}

@(private = "file")
is_katakana_rune :: proc(r: rune) -> bool {
	return (r >= 0x30A1 && r <= 0x30F6) || r == 0x30FC
}

@(private = "file")
kana_equal_ignore_script :: proc(r_read: rune, r_surf: rune) -> bool {
	if r_read == r_surf {
		return true
	}
	if r_read >= 0x3041 && r_read <= 0x3096 && r_surf == r_read + 0x60 {
		return true
	}
	return false
}

// Convert a single hiragana rune to standard Hepburn romaji.
@(private = "file")
single_kana_romaji :: proc(r: rune) -> string {
	switch r {
	case 'あ': return "a"
	case 'い': return "i"
	case 'う': return "u"
	case 'え': return "e"
	case 'お': return "o"
	case 'ぁ': return "la"
	case 'ぃ': return "li"
	case 'ぅ': return "lu"
	case 'ぇ': return "le"
	case 'ぉ': return "lo"
	case 'か': return "ka"
	case 'き': return "ki"
	case 'く': return "ku"
	case 'け': return "ke"
	case 'こ': return "ko"
	case 'が': return "ga"
	case 'ぎ': return "gi"
	case 'ぐ': return "gu"
	case 'げ': return "ge"
	case 'ご': return "go"
	case 'さ': return "sa"
	case 'し': return "shi"
	case 'す': return "su"
	case 'せ': return "se"
	case 'そ': return "so"
	case 'ざ': return "za"
	case 'じ': return "ji"
	case 'ず': return "zu"
	case 'ぜ': return "ze"
	case 'ぞ': return "zo"
	case 'た': return "ta"
	case 'ち': return "chi"
	case 'つ': return "tsu"
	case 'て': return "te"
	case 'と': return "to"
	case 'だ': return "da"
	case 'ぢ': return "di"
	case 'づ': return "du"
	case 'で': return "de"
	case 'ど': return "do"
	case 'な': return "na"
	case 'に': return "ni"
	case 'ぬ': return "nu"
	case 'ね': return "ne"
	case 'の': return "no"
	case 'は': return "ha"
	case 'ひ': return "hi"
	case 'ふ': return "fu"
	case 'へ': return "he"
	case 'ほ': return "ho"
	case 'ば': return "ba"
	case 'び': return "bi"
	case 'ぶ': return "bu"
	case 'べ': return "be"
	case 'ぼ': return "bo"
	case 'ぱ': return "pa"
	case 'ぴ': return "pi"
	case 'ぷ': return "pu"
	case 'ぺ': return "pe"
	case 'ぽ': return "po"
	case 'ま': return "ma"
	case 'み': return "mi"
	case 'む': return "mu"
	case 'め': return "me"
	case 'も': return "mo"
	case 'や': return "ya"
	case 'ゆ': return "yu"
	case 'よ': return "yo"
	case 'ゃ': return "lya"
	case 'ゅ': return "lyu"
	case 'ょ': return "lyo"
	case 'ら': return "ra"
	case 'り': return "ri"
	case 'る': return "ru"
	case 'れ': return "re"
	case 'ろ': return "ro"
	case 'わ': return "wa"
	case 'を': return "wo"
	case 'ん': return "nn"
	case 'っ': return "ltsu"
	case 'ゔ': return "vu"
	case 'ー': return "-"
	case '、': return ","
	case '。': return "."
	}
	return ""
}

// Convert a 2-kana contracted digraph (youon) to standard romaji if applicable.
@(private = "file")
digraph_kana_romaji :: proc(r1, r2: rune) -> (string, bool) {
	switch r1 {
	case 'き':
		switch r2 {
		case 'ゃ': return "kya", true
		case 'ゅ': return "kyu", true
		case 'ょ': return "kyo", true
		}
	case 'ぎ':
		switch r2 {
		case 'ゃ': return "gya", true
		case 'ゅ': return "gyu", true
		case 'ょ': return "gyo", true
		}
	case 'し':
		switch r2 {
		case 'ゃ': return "sha", true
		case 'ゅ': return "shu", true
		case 'ょ': return "sho", true
		case 'ぇ': return "she", true
		}
	case 'じ':
		switch r2 {
		case 'ゃ': return "ja", true
		case 'ゅ': return "ju", true
		case 'ょ': return "jo", true
		case 'ぇ': return "je", true
		}
	case 'ち':
		switch r2 {
		case 'ゃ': return "cha", true
		case 'ゅ': return "chu", true
		case 'ょ': return "cho", true
		case 'ぇ': return "che", true
		}
	case 'に':
		switch r2 {
		case 'ゃ': return "nya", true
		case 'ゅ': return "nyu", true
		case 'ょ': return "nyo", true
		}
	case 'ひ':
		switch r2 {
		case 'ゃ': return "hya", true
		case 'ゅ': return "hyu", true
		case 'ょ': return "hyo", true
		}
	case 'び':
		switch r2 {
		case 'ゃ': return "bya", true
		case 'ゅ': return "byu", true
		case 'ょ': return "byo", true
		}
	case 'ぴ':
		switch r2 {
		case 'ゃ': return "pya", true
		case 'ゅ': return "pyu", true
		case 'ょ': return "pyo", true
		}
	case 'み':
		switch r2 {
		case 'ゃ': return "mya", true
		case 'ゅ': return "myu", true
		case 'ょ': return "myo", true
		}
	case 'り':
		switch r2 {
		case 'ゃ': return "rya", true
		case 'ゅ': return "ryu", true
		case 'ょ': return "ryo", true
		}
	case 'ふ':
		switch r2 {
		case 'ぁ': return "fa", true
		case 'ぃ': return "fi", true
		case 'ぇ': return "fe", true
		case 'ぉ': return "fo", true
		}
	case 'て':
		if r2 == 'ぃ' do return "thi", true
	case 'で':
		if r2 == 'ぃ' do return "dhi", true
	}
	return "", false
}

// Convert a hiragana reading to canonical romaji keys and record cumulative romaji key counts
// after each kana rune (1..n_runes).
kana_to_romaji_with_map :: proc(
	reading: string,
	out_ends: []u16,
	allocator := context.allocator,
) -> (romaji: string, n_runes: int) {
	offs: [65]u32
	n, ok := engine.split_runes(reading, offs[:], 64)
	if !ok || n == 0 {
		return "", 0
	}
	runes: [64]rune
	for i in 0 ..< n {
		r, _ := utf8.decode_rune_in_string(reading[offs[i]:offs[i + 1]])
		runes[i] = r
	}

	b := strings.builder_make(0, n * 3, allocator)
	defer strings.builder_destroy(&b)

	i := 0
	for i < n {
		r := runes[i]
		if r == 'っ' && i + 1 < n {
			// Double following consonant if next kana starts with a consonant other than n.
			nxt := ""
			if i + 2 < n {
				if dg, dok := digraph_kana_romaji(runes[i + 1], runes[i + 2]); dok {
					nxt = dg
				}
			}
			if len(nxt) == 0 {
				nxt = single_kana_romaji(runes[i + 1])
			}
			if len(nxt) > 0 && nxt[0] >= 'a' && nxt[0] <= 'z' &&
			   nxt[0] != 'a' && nxt[0] != 'i' && nxt[0] != 'u' && nxt[0] != 'e' && nxt[0] != 'o' && nxt[0] != 'n' {
				strings.write_byte(&b, nxt[0])
				out_ends[i + 1] = u16(strings.builder_len(b))
				i += 1
				continue
			}
		}
		if i + 1 < n {
			if dg, dok := digraph_kana_romaji(r, runes[i + 1]); dok {
				strings.write_string(&b, dg)
				// Both kana of the digraph complete together at the vowel key.
				end_k := u16(strings.builder_len(b))
				out_ends[i + 1] = end_k
				out_ends[i + 2] = end_k
				i += 2
				continue
			}
		}
		if r == 'ん' {
			// Single 'n' suffices before a consonant other than n/y; otherwise 'nn'.
			use_single := false
			if i + 1 < n {
				nxt := single_kana_romaji(runes[i + 1])
				if len(nxt) > 0 && nxt[0] >= 'a' && nxt[0] <= 'z' &&
				   nxt[0] != 'a' && nxt[0] != 'i' && nxt[0] != 'u' && nxt[0] != 'e' && nxt[0] != 'o' &&
				   nxt[0] != 'n' && nxt[0] != 'y' {
					use_single = true
				}
			}
			strings.write_string(&b, "n" if use_single else "nn")
			out_ends[i + 1] = u16(strings.builder_len(b))
			i += 1
			continue
		}
		rom := single_kana_romaji(r)
		if len(rom) > 0 {
			strings.write_string(&b, rom)
		} else {
			strings.write_rune(&b, r)
		}
		out_ends[i + 1] = u16(strings.builder_len(b))
		i += 1
	}

	cl, err := strings.clone(strings.to_string(b), allocator)
	if err != .None {
		return "", 0
	}
	return cl, n
}

Aligned_Span :: struct {
	r_start, r_end: int, // rune indices in reading
	s_start, s_end: int, // rune indices in surface
	is_dict_word:   bool,
}

// Align a full sentence `(reading, expected)` into dictionary word spans via DP.
// Returns `ok=true` iff the entire sentence aligns cleanly from (0,0) to (M,N).
align_sentence_words :: proc(
	v: dictfile.View,
	reading: string,
	expected: string,
	out_spans: ^[dynamic]Aligned_Span,
) -> bool {
	clear(out_spans)
	r_offs := make([dynamic]u32, 0, 256)
	defer delete(r_offs)
	s_offs := make([dynamic]u32, 0, 256)
	defer delete(s_offs)

	append(&r_offs, 0)
	for i := 0; i < len(reading); {
		_, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 do return false
		i += w
		append(&r_offs, u32(i))
	}
	append(&s_offs, 0)
	for i := 0; i < len(expected); {
		_, w := utf8.decode_rune_in_string(expected[i:])
		if w <= 0 do return false
		i += w
		append(&s_offs, u32(i))
	}

	M := len(r_offs) - 1
	N := len(s_offs) - 1
	if M == 0 || N == 0 {
		return false
	}

	INF :: i64(1 << 50)
	stride := N + 1
	dp := make([]i64, (M + 1) * stride)
	defer delete(dp)
	prev_r := make([]i32, (M + 1) * stride)
	defer delete(prev_r)
	prev_s := make([]i32, (M + 1) * stride)
	defer delete(prev_s)
	prev_dict := make([]bool, (M + 1) * stride)
	defer delete(prev_dict)

	for i in 0 ..< len(dp) {
		dp[i] = INF
	}
	dp[0] = 0

	r_runes := make([]rune, M)
	defer delete(r_runes)
	for i in 0 ..< M {
		r_runes[i], _ = utf8.decode_rune_in_string(reading[r_offs[i]:r_offs[i + 1]])
	}
	s_runes := make([]rune, N)
	defer delete(s_runes)
	for j in 0 ..< N {
		s_runes[j], _ = utf8.decode_rune_in_string(expected[s_offs[j]:s_offs[j + 1]])
	}

	enc_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	tok_total := dictfile.token_count(v)

	MAX_R_SPAN :: 16
	MAX_S_SPAN :: 12

	for ri in 0 ..< M {
		// Pre-find reachable `si` values at `ri` so DP stays fast even for long sentences.
		for si in 0 ..< N {
			base := dp[ri * stride + si]
			if base >= INF {
				continue
			}

			// 1. Dictionary words starting at (ri, si).
			max_rl := min(MAX_R_SPAN, M - ri)
			for rl in 1 ..= max_rl {
				r_str := reading[r_offs[ri]:r_offs[ri + rl]]
				en, eok := dictfile.encode_key(r_str, enc_buf[:])
				if !eok || en == 0 {
					continue
				}
				_, sp, found := dictfile.find_key_span(v, enc_buf[:en])
				if !found || sp.start > tok_total || sp.count > tok_total - sp.start {
					continue
				}
				lim := min(sp.count, u32(64))
				for off in u32(0) ..< lim {
					tok, tok_ok := dictfile.token_at(v, sp.start + off)
					if !tok_ok do break
					vs, vok := dictfile.read_value(v, tok.value_idx, val_buf[:])
					if !vok || len(vs) == 0 do continue
					// Match against `expected[s_offs[si]:]`.
					rem_exp := expected[s_offs[si]:]
					if !strings.has_prefix(rem_exp, vs) {
						continue
					}
					sl := utf8.rune_count_in_string(vs)
					if sl <= 0 || sl > MAX_S_SPAN || si + sl > N {
						continue
					}
					// Slight per-word bonus favors whole multi-kana words over 1-char splits.
					step_cost := i64(tok.cost) + 1500
					nc := base + step_cost
					dst := (ri + rl) * stride + (si + sl)
					if nc < dp[dst] {
						dp[dst] = nc
						prev_r[dst] = i32(ri)
						prev_s[dst] = i32(si)
						prev_dict[dst] = true
					}
				}
			}

			// 2. Identical rune / hiragana-to-katakana run (handles loanwords, ASCII, digits, punct).
			if kana_equal_ignore_script(r_runes[ri], s_runes[si]) {
				// Extend maximal katakana or ASCII run as one word, or step 1 rune.
				if is_katakana_rune(s_runes[si]) && is_hiragana_rune(r_runes[ri]) {
					run_l := 1
					for ri + run_l < M && si + run_l < N &&
					    is_katakana_rune(s_runes[si + run_l]) &&
					    kana_equal_ignore_script(r_runes[ri + run_l], s_runes[si + run_l]) &&
					    run_l < MAX_R_SPAN {
						run_l += 1
					}
					nc := base + i64(8000)
					dst := (ri + run_l) * stride + (si + run_l)
					if nc < dp[dst] {
						dp[dst] = nc
						prev_r[dst] = i32(ri)
						prev_s[dst] = i32(si)
						prev_dict[dst] = run_l >= 2
					}
				}
				nc1 := base + i64(14000)
				dst1 := (ri + 1) * stride + (si + 1)
				if nc1 < dp[dst1] {
					dp[dst1] = nc1
					prev_r[dst1] = i32(ri)
					prev_s[dst1] = i32(si)
					prev_dict[dst1] = false
				}
			}

			// 3. Single kanji extras fallback (covers rare kanji compounds not in main dict).
			if len(v.single_kanji.key_offsets) >= 2 && s_runes[si] >= 0x4E00 && s_runes[si] <= 0x9FFF {
				target_k := expected[s_offs[si]:s_offs[si + 1]]
				max_kl := min(5, M - ri)
				for kl in 1 ..= max_kl {
					en, eok := dictfile.encode_key(reading[r_offs[ri]:r_offs[ri + kl]], enc_buf[:])
					if !eok || en == 0 do continue
					es, ec, efound := dictfile.lookup_extras(v.single_kanji, enc_buf[:en])
					if !efound do continue
					matched := false
					for ei in u32(0) ..< ec {
						item, iok := dictfile.extra_item(v.single_kanji, es + ei)
						if iok && item == target_k {
							matched = true
							break
						}
					}
					if matched {
						nc := base + i64(18000)
						dst := (ri + kl) * stride + (si + 1)
						if nc < dp[dst] {
							dp[dst] = nc
							prev_r[dst] = i32(ri)
							prev_s[dst] = i32(si)
							prev_dict[dst] = false
						}
					}
				}
			}
		}
	}

	if dp[M * stride + N] >= INF {
		return false
	}

	// Backtrack spans and reverse into sentence order.
	cur_r := M
	cur_s := N
	for cur_r > 0 || cur_s > 0 {
		idx := cur_r * stride + cur_s
		pr := int(prev_r[idx])
		ps := int(prev_s[idx])
		append(out_spans, Aligned_Span{
			r_start      = pr,
			r_end        = cur_r,
			s_start      = ps,
			s_end        = cur_s,
			is_dict_word = prev_dict[idx],
		})
		cur_r = pr
		cur_s = ps
	}
	slice.reverse(out_spans[:])
	return true
}

@(private = "file")
is_all_hiragana_word :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for r in s {
		if !is_hiragana_rune(r) do return false
	}
	return true
}

@(private = "file")
collect_predict_cases_from_sentence :: proc(
	v: dictfile.View,
	set_name: string,
	is_test: bool,
	reading: string,
	expected: string,
	orig_romaji: string,
	orig_kana_key_ends: []u16, // nil unless typing.tsv provides exact romaji key positions
	out_cases: ^[dynamic]Predict_Word_Case,
) -> bool {
	spans := make([dynamic]Aligned_Span, 0, 64)
	defer delete(spans)
	if !align_sentence_words(v, reading, expected, &spans) {
		return false
	}

	r_offs := make([dynamic]u32, 0, 256)
	defer delete(r_offs)
	s_offs := make([dynamic]u32, 0, 256)
	defer delete(s_offs)
	append(&r_offs, 0)
	for i := 0; i < len(reading); {
		_, w := utf8.decode_rune_in_string(reading[i:])
		i += w
		append(&r_offs, u32(i))
	}
	append(&s_offs, 0)
	for i := 0; i < len(expected); {
		_, w := utf8.decode_rune_in_string(expected[i:])
		i += w
		append(&s_offs, u32(i))
	}

	for sp, si in spans {
		rlen := sp.r_end - sp.r_start
		if rlen < 2 || rlen > 64 {
			continue
		}
		word_rd := reading[r_offs[sp.r_start]:r_offs[sp.r_end]]
		word_sf := expected[s_offs[sp.s_start]:s_offs[sp.s_end]]
		if !is_all_hiragana_word(word_rd) {
			continue
		}
		left_str := expected[:s_offs[sp.s_start]]
		tail_str := expected[s_offs[sp.s_end]:]
		next_w := ""
		if si + 1 < len(spans) {
			nsp := spans[si + 1]
			next_w = expected[s_offs[nsp.s_start]:s_offs[nsp.s_end]]
		}

		c := Predict_Word_Case{
			set_name = set_name,
			is_test  = is_test,
			left     = strings.clone(left_str),
			right    = "", // honest left-to-right typing (never peeks at future text)
			true_tail = strings.clone(tail_str),
			next_word = strings.clone(next_w),
			reading  = strings.clone(word_rd),
			expected = strings.clone(word_sf),
		}
		n_r, _ := engine.split_runes(c.reading, c.kana_offs[:], 64)
		c.kana_runes = n_r

		if orig_kana_key_ends != nil && sp.r_end < len(orig_kana_key_ends) {
			k_base := orig_kana_key_ends[sp.r_start]
			k_end := orig_kana_key_ends[sp.r_end]
			if k_end >= k_base && int(k_end) <= len(orig_romaji) {
				c.romaji = strings.clone(orig_romaji[k_base:k_end])
				c.total_romaji = int(k_end - k_base)
				for k in 1 ..= n_r {
					c.romaji_key_ends[k] = orig_kana_key_ends[sp.r_start + k] - k_base
				}
			}
		}
		if c.romaji == "" {
			c.romaji, _ = kana_to_romaji_with_map(c.reading, c.romaji_key_ends[:])
			c.total_romaji = len(c.romaji)
		}
		append(out_cases, c)
	}
	return true
}

// Feed a typing.tsv romaji key sequence through the dictionary romaji automaton,
// returning the resulting hiragana string and cumulative key counts at each kana boundary.
@(private = "file")
romaji_keys_to_kana_with_map :: proc(
	rules: []kana.Rule,
	pool: []u8,
	keys: string,
) -> (reading: string, key_ends: [dynamic]u16) {
	ks := kana.State{}
	b := strings.builder_make(0, len(keys) * 2)
	defer strings.builder_destroy(&b)
	key_ends = make([dynamic]u16, 0, len(keys) + 2)
	append(&key_ends, 0)

	buf: [engine.MAX_KANA_EMIT_BYTES]u8
	for i in 0 ..< len(keys) {
		olen, _, _ := engine.kana_feed_byte(rules, pool, &ks, keys[i], buf[:])
		if olen > 0 {
			emitted := string(buf[:olen])
			strings.write_string(&b, emitted)
			rc := utf8.rune_count_in_string(emitted)
			for _ in 0 ..< rc {
				append(&key_ends, u16(i + 1))
			}
		}
	}
	if ks.pending_len > 0 {
		flen, _, _ := engine.kana_flush_state(rules, pool, &ks, buf[:])
		if flen > 0 {
			emitted := string(buf[:flen])
			strings.write_string(&b, emitted)
			rc := utf8.rune_count_in_string(emitted)
			for _ in 0 ..< rc {
				append(&key_ends, u16(len(keys)))
			}
		}
	}
	reading = strings.clone(strings.to_string(b))
	return
}

// --- Per-k and Aggregate Prediction Statistics ---

Predict_Bucket_Stats :: struct {
	total:                int,
	in_pool:              int, // right word among <= 24 candidates
	top1_hits:            int,
	top3_hits:            int,
	shown_count:          int,
	shown_top1_hits:      int,
	// Keys saved (when top-1 is right, and net keys saved when shown & right, subtracting 1 for Tab):
	kana_rem_top1:        i64,
	kana_net_top1:        i64,
	kana_rem_shown_hit:   i64,
	kana_net_shown_hit:   i64,
	romaji_rem_top1:      i64,
	romaji_net_top1:      i64,
	romaji_rem_shown_hit: i64,
	romaji_net_shown_hit: i64,
	ending_attached:      int,
	ending_exact_match:   int,
}

Predict_Mode_Stats :: struct {
	by_k:    [PREDICT_MAX_PREFIX_K + 1]Predict_Bucket_Stats, // 1..4
	all:     Predict_Bucket_Stats,
	by_set:  [3]Predict_Bucket_Stats, // 0=context, 1=long, 2=typing
	time_ns: [dynamic]i64,
}

predict_mode_stats_destroy :: proc(st: ^Predict_Mode_Stats) {
	delete(st.time_ns)
	st^ = Predict_Mode_Stats{}
}

@(private = "file")
set_index_of :: proc(name: string) -> int {
	switch name {
	case "context": return 0
	case "long":    return 1
	case "typing":  return 2
	}
	return 0
}

@(private = "file")
record_predict_hit :: proc(
	b: ^Predict_Bucket_Stats,
	in_pool: bool,
	is_top1: bool,
	is_top3: bool,
	shown: bool,
	kana_rem: int,
	romaji_rem: int,
	ending_attached: bool,
	ending_matched: bool,
) {
	b.total += 1
	if in_pool do b.in_pool += 1
	k_net := max(0, kana_rem - 1)
	r_net := max(0, romaji_rem - 1)
	if is_top1 {
		b.top1_hits += 1
		b.kana_rem_top1 += i64(kana_rem)
		b.kana_net_top1 += i64(k_net)
		b.romaji_rem_top1 += i64(romaji_rem)
		b.romaji_net_top1 += i64(r_net)
	}
	if is_top3 do b.top3_hits += 1
	if shown {
		b.shown_count += 1
		if is_top1 {
			b.shown_top1_hits += 1
			b.kana_rem_shown_hit += i64(kana_rem)
			b.kana_net_shown_hit += i64(k_net)
			b.romaji_rem_shown_hit += i64(romaji_rem)
			b.romaji_net_shown_hit += i64(r_net)
		}
		if ending_attached {
			b.ending_attached += 1
			if ending_matched {
				b.ending_exact_match += 1
			}
		}
	}
}

// One scored prediction observation retained for tune-only threshold sweeps (never logged with text).
Predict_Obs :: struct {
	k:          int,
	set_idx:    int,
	is_top1:    bool,
	certainty:  f32,
	kana_rem:   int,
	romaji_rem: int,
}

@(private = "file")
evaluate_predict_split :: proc(
	cases: []Predict_Word_Case,
	want_test: bool,
	idx: ^engine.Predict_Index,
	adp: model.Adapter,
	handle: model.Handle,
	params: engine.Predict_Params,
	collect_obs: ^[dynamic]Predict_Obs = nil,
) -> Predict_Mode_Stats {
	st := Predict_Mode_Stats{
		time_ns = make([dynamic]i64, 0, len(cases) * 2),
	}

	// Strictly isolated causal online own learning per split (zero leakage between tune and test!).
	learn := engine.predict_learning_init()
	defer engine.predict_learning_destroy(&learn)

	for c in cases {
		if c.is_test != want_test {
			continue
		}
		sidx := set_index_of(c.set_name)
		max_k := min(PREDICT_MAX_PREFIX_K, c.kana_runes - 1)
		for k in 1 ..= max_k {
			pref := c.reading[:c.kana_offs[k]]
			rom_end := int(c.romaji_key_ends[k])
			typed_rom := c.romaji[:min(rom_end, len(c.romaji))]

			req := engine.Predict_Request{
				reading_prefix = pref,
				typed_letters  = typed_rom,
				left_context   = c.left,
				right_context  = c.right,
			}

			t0 := time.tick_now()
			res, perr := engine.predict_words(idx, &learn, adp, handle, req, params)
			dt := time.duration_nanoseconds(time.tick_since(t0))
			append(&st.time_ns, dt)

			in_pool := false
			is_top1 := false
			is_top3 := false
			shown := false
			top1_cert := f32(0)
			end_att := false
			end_ok := false

			if perr == .None && len(res.candidates) > 0 {
				shown = res.show_top1
				top1_cert = res.top1_certainty
				for cand, ci in res.candidates {
					if engine.eval_surfaces_width_equal(cand.base_surface, c.expected) {
						in_pool = true
						if ci == 0 do is_top1 = true
						if ci < 3 do is_top3 = true
						break
					}
				}
				if shown && len(res.candidates[0].suffix) > 0 && len(c.true_tail) > 0 {
					end_att = true
					if is_top1 && strings.has_prefix(c.true_tail, res.candidates[0].suffix) {
						end_ok = true
					}
				}
				engine.free_predict_result(&res)
			} else if perr == .None {
				engine.free_predict_result(&res)
			}

			kana_rem := c.kana_runes - k
			rom_rem := max(0, c.total_romaji - rom_end)

			record_predict_hit(&st.by_k[k], in_pool, is_top1, is_top3, shown, kana_rem, rom_rem, end_att, end_ok)
			record_predict_hit(&st.all, in_pool, is_top1, is_top3, shown, kana_rem, rom_rem, end_att, end_ok)
			record_predict_hit(&st.by_set[sidx], in_pool, is_top1, is_top3, shown, kana_rem, rom_rem, end_att, end_ok)

			if collect_obs != nil {
				append(collect_obs, Predict_Obs{
					k          = k,
					set_idx    = sidx,
					is_top1    = is_top1,
					certainty  = top1_cert,
					kana_rem   = kana_rem,
					romaji_rem = rom_rem,
				})
			}
		}

		// Online causal own learning: commit the completed word AFTER predicting all its prefixes.
		if params.mode != .Dict_Only {
			_ = engine.predict_learning_record_word(&learn, c.reading, c.expected)
		}
	}
	return st
}

// --- Point 8: Sentence Continuation Evaluation (Report Only, Do Not Build) ---

Continue_Eval_Stats :: struct {
	total:               int,
	non_empty:           int,
	next_word_exact:     int,
	lcp_ge_1:            int,
	lcp_ge_2:            int,
	lcp_ge_3:            int,
	lcp_ge_5:            int,
	lcp_ge_8:            int,
	clause_exact:        int, // matches up to next '、'/'。' (at least 3 runes)
	total_lcp_runes:     i64,
	total_gen_runes:     i64,
	// Confidence-gated buckets (min token prob across first 2 tokens >= 0.50 / 0.70 / 0.85):
	conf50_shown:        int,
	conf50_lcp2:         int,
	conf50_next_word:    int,
	conf70_shown:        int,
	conf70_lcp2:         int,
	conf70_next_word:    int,
	conf85_shown:        int,
	conf85_lcp2:         int,
	conf85_next_word:    int,
	time_ns:             [dynamic]i64,
}

continue_eval_stats_destroy :: proc(st: ^Continue_Eval_Stats) {
	delete(st.time_ns)
	st^ = Continue_Eval_Stats{}
}

@(private)
leading_common_runes :: proc(a: string, b: string) -> int {
	pa, pb := 0, 0
	cnt := 0
	for pa < len(a) && pb < len(b) {
		ra, wa := utf8.decode_rune_in_string(a[pa:])
		rb, wb := utf8.decode_rune_in_string(b[pb:])
		if wa <= 0 || wb <= 0 || ra != rb {
			break
		}
		pa += wa
		pb += wb
		cnt += 1
	}
	return cnt
}

@(private)
clause_prefix :: proc(s: string) -> string {
	pos := 0
	for pos < len(s) {
		r, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 do break
		if r == '。' || r == '、' || r == '！' || r == '？' || r == '!' || r == '?' {
			return s[:pos]
		}
		pos += w
	}
	return s
}

@(private = "file")
evaluate_continuation_split :: proc(
	cases: []Predict_Word_Case,
	want_test: bool,
	adp: model.Adapter,
	handle: model.Handle,
	cr: model.Context_Range,
) -> Continue_Eval_Stats {
	st := Continue_Eval_Stats{
		time_ns = make([dynamic]i64, 0, len(cases)),
	}
	if adp.continue_lm == nil || handle == nil {
		return st
	}

	left_buf: [2048]u8
	for c in cases {
		if c.is_test != want_test {
			continue
		}
		// Require a meaningful continuation target (>= 2 runes in true_tail).
		if utf8.rune_count_in_string(c.true_tail) < 2 {
			continue
		}
		// Build `left + expected` as the prompt after finishing this word.
		l_tail := c.left
		if len(l_tail) > 1200 {
			cut := len(l_tail) - 1200
			for cut < len(l_tail) && (l_tail[cut] & 0xC0) == 0x80 {
				cut += 1
			}
			l_tail = l_tail[cut:]
		}
		if len(l_tail) + len(c.expected) > len(left_buf) {
			continue
		}
		copy(left_buf[:len(l_tail)], transmute([]u8)l_tail)
		copy(left_buf[len(l_tail) : len(l_tail) + len(c.expected)], transmute([]u8)c.expected)
		prompt_left := string(left_buf[:len(l_tail) + len(c.expected)])

		st.total += 1
		t0 := time.tick_now()
		cres: model.Continue_Result
		cst := adp.continue_lm(handle, model.Continue_Request{
			left          = prompt_left,
			max_tokens    = 12,
			stop_at_punct = true,
			context_range = cr,
		}, nil, &cres, context.allocator)
		dt := time.duration_nanoseconds(time.tick_since(t0))
		append(&st.time_ns, dt)
		defer model.free_continue_result(&cres, context.allocator)

		if cst != .Done || len(cres.text) == 0 {
			continue
		}
		st.non_empty += 1
		gen_runes := utf8.rune_count_in_string(cres.text)
		st.total_gen_runes += i64(gen_runes)

		lcp := leading_common_runes(cres.text, c.true_tail)
		st.total_lcp_runes += i64(lcp)
		if lcp >= 1 do st.lcp_ge_1 += 1
		if lcp >= 2 do st.lcp_ge_2 += 1
		if lcp >= 3 do st.lcp_ge_3 += 1
		if lcp >= 5 do st.lcp_ge_5 += 1
		if lcp >= 8 do st.lcp_ge_8 += 1

		nw_hit := len(c.next_word) > 0 && strings.has_prefix(cres.text, c.next_word)
		if nw_hit do st.next_word_exact += 1

		cl_want := clause_prefix(c.true_tail)
		if utf8.rune_count_in_string(cl_want) >= 3 && strings.has_prefix(cres.text, cl_want) {
			st.clause_exact += 1
		}

		// Confidence over first 2 generated tokens (min token prob).
		if cres.token_count >= 2 {
			min_lp := min(cres.tokens[0].log_prob, cres.tokens[1].log_prob)
			p2 := math.exp(f64(min_lp))
			if p2 >= 0.50 {
				st.conf50_shown += 1
				if lcp >= 2 do st.conf50_lcp2 += 1
				if nw_hit do st.conf50_next_word += 1
			}
			if p2 >= 0.70 {
				st.conf70_shown += 1
				if lcp >= 2 do st.conf70_lcp2 += 1
				if nw_hit do st.conf70_next_word += 1
			}
			if p2 >= 0.85 {
				st.conf85_shown += 1
				if lcp >= 2 do st.conf85_lcp2 += 1
				if nw_hit do st.conf85_next_word += 1
			}
		}
	}
	return st
}

@(private = "file")
print_mode_summary :: proc(label: string, split_label: string, st: ^Predict_Mode_Stats) {
	p50, p95, p99, mean := percentiles_ms(st.time_ns[:])
	fmt.printf("  [%s / %s] all(k=1..4, n=%d): pool=%.2f%% top1=%.2f%% (%d/%d) top3=%.2f%% | shown=%.2f%% (%d/%d) shown_top1=%.2f%% (%d/%d) | kana_net_saved=%d rom_net_saved=%d | p50=%.3fms p95=%.3fms p99=%.3fms mean=%.3fms\n",
		split_label, label, st.all.total,
		pct(st.all.in_pool, st.all.total),
		pct(st.all.top1_hits, st.all.total), st.all.top1_hits, st.all.total,
		pct(st.all.top3_hits, st.all.total),
		pct(st.all.shown_count, st.all.total), st.all.shown_count, st.all.total,
		pct(st.all.shown_top1_hits, st.all.shown_count), st.all.shown_top1_hits, st.all.shown_count,
		st.all.kana_net_shown_hit, st.all.romaji_net_shown_hit,
		p50, p95, p99, mean,
	)
	for k in 1 ..= PREDICT_MAX_PREFIX_K {
		bk := st.by_k[k]
		fmt.printf("    k=%d (n=%4d): pool=%5.2f%% top1=%5.2f%% top3=%5.2f%% | shown=%5.2f%% (%4d) shown_top1=%5.2f%% | top1_keys_saved(kana=%d/net=%d, rom=%d/net=%d) shown_net(kana=%d, rom=%d)\n",
			k, bk.total,
			pct(bk.in_pool, bk.total), pct(bk.top1_hits, bk.total), pct(bk.top3_hits, bk.total),
			pct(bk.shown_count, bk.total), bk.shown_count, pct(bk.shown_top1_hits, bk.shown_count),
			bk.kana_rem_top1, bk.kana_net_top1, bk.romaji_rem_top1, bk.romaji_net_top1,
			bk.kana_net_shown_hit, bk.romaji_net_shown_hit,
		)
	}
	set_names := [3]string{"context", "long", "typing"}
	for si in 0 ..< 3 {
		bs := st.by_set[si]
		fmt.printf("    set=%-7s (n=%4d): pool=%5.2f%% top1=%5.2f%% top3=%5.2f%% | shown=%5.2f%% shown_top1=%5.2f%% | end=%d/%d\n",
			set_names[si], bs.total,
			pct(bs.in_pool, bs.total), pct(bs.top1_hits, bs.total), pct(bs.top3_hits, bs.total),
			pct(bs.shown_count, bs.total), pct(bs.shown_top1_hits, bs.shown_count),
			bs.ending_exact_match, bs.ending_attached,
		)
	}
}

@(private = "file")
write_bucket_json :: proc(jb: ^strings.Builder, indent: string, b: Predict_Bucket_Stats) {
	fmt.sbprintf(jb, "%s{{\n", indent)
	fmt.sbprintf(jb, "%s  \"total\": %d,\n", indent, b.total)
	fmt.sbprintf(jb, "%s  \"in_pool\": %d, \"in_pool_pct\": %.2f,\n", indent, b.in_pool, pct(b.in_pool, b.total))
	fmt.sbprintf(jb, "%s  \"top1_hits\": %d, \"top1_pct\": %.2f,\n", indent, b.top1_hits, pct(b.top1_hits, b.total))
	fmt.sbprintf(jb, "%s  \"top3_hits\": %d, \"top3_pct\": %.2f,\n", indent, b.top3_hits, pct(b.top3_hits, b.total))
	fmt.sbprintf(jb, "%s  \"shown_count\": %d, \"shown_pct\": %.2f,\n", indent, b.shown_count, pct(b.shown_count, b.total))
	fmt.sbprintf(jb, "%s  \"shown_top1_hits\": %d, \"shown_top1_pct\": %.2f,\n", indent, b.shown_top1_hits, pct(b.shown_top1_hits, b.shown_count))
	fmt.sbprintf(jb, "%s  \"kana_rem_top1\": %d, \"kana_net_top1\": %d,\n", indent, b.kana_rem_top1, b.kana_net_top1)
	fmt.sbprintf(jb, "%s  \"kana_rem_shown_hit\": %d, \"kana_net_shown_hit\": %d,\n", indent, b.kana_rem_shown_hit, b.kana_net_shown_hit)
	fmt.sbprintf(jb, "%s  \"romaji_rem_top1\": %d, \"romaji_net_top1\": %d,\n", indent, b.romaji_rem_top1, b.romaji_net_top1)
	fmt.sbprintf(jb, "%s  \"romaji_rem_shown_hit\": %d, \"romaji_net_shown_hit\": %d,\n", indent, b.romaji_rem_shown_hit, b.romaji_net_shown_hit)
	fmt.sbprintf(jb, "%s  \"ending_attached\": %d, \"ending_exact_match\": %d\n", indent, b.ending_attached, b.ending_exact_match)
	fmt.sbprintf(jb, "%s}}", indent)
}

@(private = "file")
write_mode_json :: proc(jb: ^strings.Builder, key: string, st: ^Predict_Mode_Stats, comma: string) {
	p50, p95, p99, mean := percentiles_ms(st.time_ns[:])
	fmt.sbprintf(jb, "      \"%s\": {{\n", key)
	fmt.sbprintf(jb, "        \"timing_ms\": {{\"count\": %d, \"p50\": %.4f, \"p95\": %.4f, \"p99\": %.4f, \"mean\": %.4f}},\n",
		len(st.time_ns), p50, p95, p99, mean)
	fmt.sbprint(jb, "        \"all\": ")
	write_bucket_json(jb, "        ", st.all)
	fmt.sbprintln(jb, ",")
	fmt.sbprintln(jb, "        \"by_k\": {")
	for k in 1 ..= PREDICT_MAX_PREFIX_K {
		fmt.sbprintf(jb, "          \"%d\": ", k)
		write_bucket_json(jb, "          ", st.by_k[k])
		fmt.sbprintln(jb, "," if k < PREDICT_MAX_PREFIX_K else "")
	}
	fmt.sbprintln(jb, "        },")
	fmt.sbprintln(jb, "        \"by_set\": {")
	set_names := [3]string{"context", "long", "typing"}
	for si in 0 ..< 3 {
		fmt.sbprintf(jb, "          \"%s\": ", set_names[si])
		write_bucket_json(jb, "          ", st.by_set[si])
		fmt.sbprintln(jb, "," if si < 2 else "")
	}
	fmt.sbprintln(jb, "        }")
	fmt.sbprintf(jb, "      }}%s\n", comma)
}

@(private = "file")
write_continue_json :: proc(jb: ^strings.Builder, key: string, st: ^Continue_Eval_Stats, comma: string) {
	p50, p95, p99, mean := percentiles_ms(st.time_ns[:])
	avg_lcp := f64(st.total_lcp_runes) / f64(st.total) if st.total > 0 else 0.0
	avg_gen := f64(st.total_gen_runes) / f64(st.total) if st.total > 0 else 0.0
	fmt.sbprintf(jb, "    \"%s\": {{\n", key)
	fmt.sbprintf(jb, "      \"total\": %d, \"non_empty\": %d,\n", st.total, st.non_empty)
	fmt.sbprintf(jb, "      \"next_word_exact\": %d, \"next_word_pct\": %.2f,\n", st.next_word_exact, pct(st.next_word_exact, st.total))
	fmt.sbprintf(jb, "      \"lcp_ge_1_pct\": %.2f, \"lcp_ge_2_pct\": %.2f, \"lcp_ge_3_pct\": %.2f, \"lcp_ge_5_pct\": %.2f, \"lcp_ge_8_pct\": %.2f,\n",
		pct(st.lcp_ge_1, st.total), pct(st.lcp_ge_2, st.total), pct(st.lcp_ge_3, st.total), pct(st.lcp_ge_5, st.total), pct(st.lcp_ge_8, st.total))
	fmt.sbprintf(jb, "      \"clause_exact\": %d, \"clause_exact_pct\": %.2f,\n", st.clause_exact, pct(st.clause_exact, st.total))
	fmt.sbprintf(jb, "      \"avg_lcp_runes\": %.3f, \"avg_gen_runes\": %.3f,\n", avg_lcp, avg_gen)
	fmt.sbprintf(jb, "      \"conf50\": {{\"shown\": %d, \"shown_pct\": %.2f, \"lcp2_pct\": %.2f, \"next_word_pct\": %.2f}},\n",
		st.conf50_shown, pct(st.conf50_shown, st.total), pct(st.conf50_lcp2, st.conf50_shown), pct(st.conf50_next_word, st.conf50_shown))
	fmt.sbprintf(jb, "      \"conf70\": {{\"shown\": %d, \"shown_pct\": %.2f, \"lcp2_pct\": %.2f, \"next_word_pct\": %.2f}},\n",
		st.conf70_shown, pct(st.conf70_shown, st.total), pct(st.conf70_lcp2, st.conf70_shown), pct(st.conf70_next_word, st.conf70_shown))
	fmt.sbprintf(jb, "      \"conf85\": {{\"shown\": %d, \"shown_pct\": %.2f, \"lcp2_pct\": %.2f, \"next_word_pct\": %.2f}},\n",
		st.conf85_shown, pct(st.conf85_shown, st.total), pct(st.conf85_lcp2, st.conf85_shown), pct(st.conf85_next_word, st.conf85_shown))
	fmt.sbprintf(jb, "      \"timing_ms\": {{\"p50\": %.3f, \"p95\": %.3f, \"p99\": %.3f, \"mean\": %.3f}}\n", p50, p95, p99, mean)
	fmt.sbprintf(jb, "    }}%s\n", comma)
}

run_predict_eval :: proc(args: []string) {
	dict_path := ".raven/konbu.dict"
	model_dir := ".raven/models/genmai-90M"
	eval_dir := "eval"
	out_path := ".raven/eval/predict.json"
	tune_only := false
	tune_sweep := false
	run_continue := true
	experimental := false
	params := engine.default_predict_params()

	i := 0
	for i < len(args) {
		switch args[i] {
		case "--dict":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			dict_path = args[i + 1]
			i += 2
		case "--model-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			model_dir = args[i + 1]
			i += 2
		case "--eval-dir":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			eval_dir = args[i + 1]
			i += 2
		case "--out":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			out_path = args[i + 1]
			i += 2
		case "--threshold":
			if i + 1 >= len(args) { print_usage(); os.exit(2) }
			v, ok := strconv.parse_f64(args[i + 1])
			if !ok || v < 0.0 || v > 1.0 {
				fmt.eprintln("error: --threshold must be in [0, 1]")
				os.exit(2)
			}
			params.certainty_threshold = f32(v)
			i += 2
		case "--tune-only":
			tune_only = true
			i += 1
		case "--tune-sweep":
			tune_sweep = true
			tune_only = true
			i += 1
		case "--no-continue":
			run_continue = false
			i += 1
		case "--experimental":
			experimental = true
			i += 1
		case:
			print_usage()
			os.exit(2)
		}
	}

	// 1. Load context.tsv, long.tsv, and typing.tsv.
	ctx_path, j1 := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	if j1 != .None { os.exit(1) }
	defer delete(ctx_path)
	ctx_rows, ctx_buf, ctx_ok := load_and_validate_context_tsv(ctx_path, !experimental)
	if !ctx_ok { os.exit(1) }
	defer { delete(ctx_rows); delete(ctx_buf) }

	long_path, j2 := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	if j2 != .None { os.exit(1) }
	defer delete(long_path)
	long_rows, long_buf, long_ok := load_predict_long_tsv(long_path, !experimental)
	if !long_ok { os.exit(1) }
	defer { delete(long_rows); delete(long_buf) }

	typing_path, j3 := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	if j3 != .None { os.exit(1) }
	defer delete(typing_path)
	want_typing := 0 if experimental else CANONICAL_TYPING_ROWS
	typing_rows, typing_buf, typing_ok := load_typing_tsv(typing_path, want_typing)
	if !typing_ok { os.exit(1) }
	defer { delete(typing_rows); delete(typing_buf) }

	// 2. Open dictionary and build reading-prefix index.
	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("failed to open dictionary %s: %v\n", dict_path, derr)
		os.exit(1)
	}
	defer dictfile.close(&df)

	t_idx0 := time.tick_now()
	idx, ierr := engine.predict_index_init(df.v)
	idx_build_ms := f64(time.duration_nanoseconds(time.tick_since(t_idx0))) / 1e6
	if ierr != .None {
		fmt.eprintf("predict_index_init failed: %v\n", ierr)
		os.exit(1)
	}
	defer engine.predict_index_destroy(&idx)

	// 3. Extract word prediction cases from all three datasets.
	cases := make([dynamic]Predict_Word_Case, 0, 2048)
	defer free_predict_word_cases(&cases)

	// 3a. context.tsv
	for row in ctx_rows {
		n_r := utf8.rune_count_in_string(row.reading)
		if n_r < 2 || n_r > 64 || !is_all_hiragana_word(row.reading) {
			continue
		}
		c := Predict_Word_Case{
			set_name  = "context",
			is_test   = row.is_test,
			left      = strings.clone(row.left),
			right     = strings.clone(row.right),
			true_tail = strings.clone(row.right),
			next_word = "",
			reading   = strings.clone(row.reading),
			expected  = strings.clone(row.expected),
		}
		c.kana_runes, _ = engine.split_runes(c.reading, c.kana_offs[:], 64)
		c.romaji, _ = kana_to_romaji_with_map(c.reading, c.romaji_key_ends[:])
		c.total_romaji = len(c.romaji)
		append(&cases, c)
	}

	// 3b. long.tsv
	long_aligned := 0
	for row in long_rows {
		if collect_predict_cases_from_sentence(df.v, "long", row.is_test, row.reading, row.expected, "", nil, &cases) {
			long_aligned += 1
		}
	}

	// 3c. typing.tsv (split tune/test by hash of keys)
	rules, rerr := engine.compile_kana_rules(df.v.romaji)
	if rerr != .None {
		fmt.eprintf("compile_kana_rules failed: %v\n", rerr)
		os.exit(1)
	}
	defer delete(rules)

	typing_aligned := 0
	for row in typing_rows {
		is_test := (dict.key_hash(transmute([]u8)row.keys) & 1) != 0
		rd, key_ends := romaji_keys_to_kana_with_map(rules, df.v.romaji.str_bytes, row.keys)
		if collect_predict_cases_from_sentence(df.v, "typing", is_test, rd, row.expected, row.keys, key_ends[:], &cases) {
			typing_aligned += 1
		}
		delete(rd)
		delete(key_ends)
	}

	tune_words, test_words := 0, 0
	for c in cases {
		if c.is_test { test_words += 1 } else { tune_words += 1 }
	}
	fmt.printf("predict index built in %.2f ms | aligned: context=%d long=%d/%d typing=%d/%d | words: tune=%d test=%d\n",
		idx_build_ms, len(ctx_rows), long_aligned, len(long_rows), typing_aligned, len(typing_rows), tune_words, test_words)

	// 4. Open resident model adapter (Metal with CPU fallback).
	adp := gpt2_metal.adapter()
	handle, merr := adp.open(model_dir, context.allocator)
	if merr != .None {
		fmt.eprintf("failed to open model %s: %v\n", model_dir, merr)
		os.exit(1)
	}
	defer adp.close(handle)
	minfo := adp.info(handle)

	// Warm up Metal pipelines before timing.
	{
		warm := [1]string{"今日"}
		wout: [1]model.LM_Score
		_ = adp.score_lm(handle, model.LM_Request{left = "今日は", candidates = warm[:]}, nil, wout[:])
	}

	// 5. Optional TUNE-ONLY parameter and certainty-threshold sweep (NEVER touches test half!).
	// Runs the model ONCE per tune case to collect raw candidate features, then sweeps weights & thresholds in ms.
	if tune_sweep {
		fmt.printf("TUNE SWEEP ONLY (model=%s backend=%s; test half untouched)\n", minfo.name, minfo.backend)
		Sweep_Cand :: struct {
			is_target:      bool,
			dict_cost:      u16,
			learn_count:    u32,
			cand_log_prob:  f32,
			right_log_prob: f32,
			token_count:    u16,
		}
		Sweep_Case :: struct {
			k:          int,
			kana_rem:   int,
			romaji_rem: int,
			cands:      [engine.MAX_PREDICT_CANDIDATES]Sweep_Cand,
			count:      int,
		}
		scases := make([dynamic]Sweep_Case, 0, tune_words * 3)
		defer delete(scases)

		learn_s := engine.predict_learning_init()
		defer engine.predict_learning_destroy(&learn_s)

		base_p := engine.default_predict_params()
		base_p.mode = .Model_In_Context
		base_p.allow_ending = false
		for c in cases {
			if c.is_test do continue
			max_k := min(PREDICT_MAX_PREFIX_K, c.kana_runes - 1)
			for k in 1 ..= max_k {
				pref := c.reading[:c.kana_offs[k]]
				rom_end := int(c.romaji_key_ends[k])
				typed_rom := c.romaji[:min(rom_end, len(c.romaji))]
				res, perr := engine.predict_words(&idx, &learn_s, adp, handle, engine.Predict_Request{
					reading_prefix = pref,
					typed_letters  = typed_rom,
					left_context   = c.left,
					right_context  = c.right,
				}, base_p)
				sc := Sweep_Case{
					k          = k,
					kana_rem   = c.kana_runes - k,
					romaji_rem = max(0, c.total_romaji - rom_end),
				}
				if perr == .None {
					n := min(len(res.candidates), engine.MAX_PREDICT_CANDIDATES)
					sc.count = n
					for ci in 0 ..< n {
						cand := res.candidates[ci]
						sc.cands[ci] = Sweep_Cand{
							is_target      = engine.eval_surfaces_width_equal(cand.base_surface, c.expected),
							dict_cost      = cand.dict_cost,
							learn_count    = cand.learn_count,
							cand_log_prob  = cand.cand_log_prob,
							right_log_prob = cand.right_log_prob,
							token_count    = u16(max(1, utf8.rune_count_in_string(cand.base_surface))),
						}
					}
					engine.free_predict_result(&res)
				}
				append(&scases, sc)
			}
			_ = engine.predict_learning_record_word(&learn_s, c.reading, c.expected)
		}

		dict_ws := [?]f32{0.0, 0.2, 0.4, 0.8}
		learn_ws := [?]f32{0.5, 1.0, 1.5}
		other_ps := [?]f32{-12.0, -8.0, -6.0, -5.0, -4.0, -3.0}
		for dw in dict_ws {
			for lw in learn_ws {
				for op in other_ps {
					top1, top3 := 0, 0
					obs := make([dynamic]Predict_Obs, 0, len(scases))
					for &sc in scases {
						if sc.count == 0 {
							append(&obs, Predict_Obs{k = sc.k, kana_rem = sc.kana_rem, romaji_rem = sc.romaji_rem})
							continue
						}
						scores: [engine.MAX_PREDICT_CANDIDATES]f32
						order: [engine.MAX_PREDICT_CANDIDATES]int
						for ci in 0 ..< sc.count {
							cc := sc.cands[ci]
							eff_c := f32(cc.dict_cost) if cc.dict_cost < max(u16) else f32(7500.0)
							s := -dw * (eff_c / 1000.0) + cc.cand_log_prob + cc.right_log_prob
							if cc.learn_count > 0 {
								s += lw * f32(math.ln(1.0 + f64(cc.learn_count)))
							}
							scores[ci] = s
							order[ci] = ci
						}
						for a in 1 ..< sc.count {
							cur := order[a]
							j := a
							for j > 0 && scores[cur] > scores[order[j - 1]] {
								order[j] = order[j - 1]
								j -= 1
							}
							order[j] = cur
						}
						hit1 := sc.cands[order[0]].is_target
						hit3 := false
						for a in 0 ..< min(3, sc.count) {
							if sc.cands[order[a]].is_target { hit3 = true; break }
						}
						if hit1 do top1 += 1
						if hit3 do top3 += 1

						mx := max(scores[order[0]], op)
						den := math.exp(f64(op - mx))
						for ci in 0 ..< sc.count {
							den += math.exp(f64(scores[ci] - mx))
						}
						cert := f32(math.exp(f64(scores[order[0]] - mx)) / den)
						append(&obs, Predict_Obs{k = sc.k, is_top1 = hit1, certainty = cert, kana_rem = sc.kana_rem, romaji_rem = sc.romaji_rem})
					}

					// Find threshold with highest coverage at >= 55% tune precision (margin above 50% gate) and >= 50%.
					best50_thr, best55_thr := f32(0), f32(0)
					best50_cov, best55_cov := f64(0), f64(0)
					best50_prec, best55_prec := f64(0), f64(0)
					best50_rom, best55_rom := i64(0), i64(0)
					for step in 1 ..= 19 {
						thr := f32(step) * 0.05
						sh, sh_hit := 0, 0
						r_net := i64(0)
						for o in obs {
							if o.certainty >= thr {
								sh += 1
								if o.is_top1 {
									sh_hit += 1
									r_net += i64(max(0, o.romaji_rem - 1))
								}
							}
						}
						prec := pct(sh_hit, sh)
						cov := pct(sh, len(obs))
						if sh > 0 && prec >= 50.0 && cov > best50_cov {
							best50_thr, best50_cov, best50_prec, best50_rom = thr, cov, prec, r_net
						}
						if sh > 0 && prec >= 55.0 && cov > best55_cov {
							best55_thr, best55_cov, best55_prec, best55_rom = thr, cov, prec, r_net
						}
					}
					if best55_cov >= 50.0 || (dw == 0.2 && lw == 1.0) {
						fmt.printf("  dw=%.1f lw=%.1f other=%5.1f | top1=%5.2f%% top3=%5.2f%% | >=50%%: thr=%.2f cov=%5.2f%% prec=%5.2f%% rom=%d | >=55%%: thr=%.2f cov=%5.2f%% prec=%5.2f%% rom=%d\n",
							dw, lw, op, pct(top1, len(scases)), pct(top3, len(scases)),
							best50_thr, best50_cov, best50_prec, best50_rom,
							best55_thr, best55_cov, best55_prec, best55_rom)
					}
					delete(obs)
				}
			}
		}
		return
	}

	// 6. Run the 3 required modes on tune (and test unless --tune-only).
	p_dict := params
	p_dict.mode = .Dict_Only
	p_dict.allow_ending = false

	p_learn := params
	p_learn.mode = .Dict_And_Learning
	p_learn.allow_ending = false

	p_model := params
	p_model.mode = .Model_In_Context

	fmt.printf("model=%s backend=%s threshold=%.2f dict_w=%.2f learn_w=%.2f lm_l=%.2f lm_r=%.2f alpha=%.2f other=%.1f\n",
		minfo.name, minfo.backend, params.certainty_threshold,
		params.dict_cost_weight, params.learn_weight, params.lm_left_weight, params.lm_right_weight,
		params.length_norm_alpha, params.other_prior_score)

	tune_obs := make([dynamic]Predict_Obs, 0, tune_words * 3)
	defer delete(tune_obs)

	tune_dict := evaluate_predict_split(cases[:], false, &idx, adp, handle, p_dict)
	defer predict_mode_stats_destroy(&tune_dict)
	tune_learn := evaluate_predict_split(cases[:], false, &idx, adp, handle, p_learn)
	defer predict_mode_stats_destroy(&tune_learn)
	tune_model := evaluate_predict_split(cases[:], false, &idx, adp, handle, p_model, &tune_obs)
	defer predict_mode_stats_destroy(&tune_model)

	fmt.println("=== TUNE SPLIT ===")
	print_mode_summary("dict_only", "tune", &tune_dict)
	print_mode_summary("dict_learning", "tune", &tune_learn)
	print_mode_summary("model_context", "tune", &tune_model)

	// Print threshold curve on TUNE half only so threshold choice is fully transparent.
	fmt.println("  [tune threshold curve (model_context)]:")
	for step in 1 ..= 19 {
		thr := f32(step) * 0.05
		sh, sh_hit := 0, 0
		k_net, r_net := i64(0), i64(0)
		for o in tune_obs {
			if o.certainty >= thr {
				sh += 1
				if o.is_top1 {
					sh_hit += 1
					k_net += i64(max(0, o.kana_rem - 1))
					r_net += i64(max(0, o.romaji_rem - 1))
				}
			}
		}
		fmt.printf("    thr=%.2f: shown=%4d/%d (%5.2f%%) prec=%5.2f%% kana_net_saved=%d rom_net_saved=%d\n",
			thr, sh, len(tune_obs), pct(sh, len(tune_obs)), pct(sh_hit, sh), k_net, r_net)
	}

	if tune_only {
		return
	}

	// 7. Confirm fixed threshold ONCE on TEST split.
	test_dict := evaluate_predict_split(cases[:], true, &idx, adp, handle, p_dict)
	defer predict_mode_stats_destroy(&test_dict)
	test_learn := evaluate_predict_split(cases[:], true, &idx, adp, handle, p_learn)
	defer predict_mode_stats_destroy(&test_learn)
	test_model := evaluate_predict_split(cases[:], true, &idx, adp, handle, p_model)
	defer predict_mode_stats_destroy(&test_model)

	fmt.println("=== TEST SPLIT ===")
	print_mode_summary("dict_only", "test", &test_dict)
	print_mode_summary("dict_learning", "test", &test_learn)
	print_mode_summary("model_context", "test", &test_model)

	// Point 2 gate: >= 50% right (first place) for shown predictions on tune AND confirmed on test.
	tune_shown_pct := pct(tune_model.all.shown_top1_hits, tune_model.all.shown_count)
	test_shown_pct := pct(test_model.all.shown_top1_hits, test_model.all.shown_count)
	gate_tune_50 := tune_model.all.shown_count > 0 && tune_shown_pct >= 50.0
	gate_test_50 := test_model.all.shown_count > 0 && test_shown_pct >= 50.0
	gate_point2_pass := gate_tune_50 && gate_test_50

	fmt.printf("=== POINT 2 GATE (>= 50%% shown top-1 at thr=%.2f) ===\n", params.certainty_threshold)
	fmt.printf("  tune: %d/%d (%.2f%%, cov=%.2f%%) -> %s\n",
		tune_model.all.shown_top1_hits, tune_model.all.shown_count, tune_shown_pct,
		pct(tune_model.all.shown_count, tune_model.all.total), "PASS" if gate_tune_50 else "FAIL")
	fmt.printf("  test: %d/%d (%.2f%%, cov=%.2f%%) -> %s\n",
		test_model.all.shown_top1_hits, test_model.all.shown_count, test_shown_pct,
		pct(test_model.all.shown_count, test_model.all.total), "PASS" if gate_test_50 else "FAIL")
	fmt.printf("  overall point 2 gate: %s\n", "PASS" if gate_point2_pass else "FAIL")

	// 8. Point 8: Sentence continuation beyond the word (report only).
	cont_tune: Continue_Eval_Stats
	cont_test: Continue_Eval_Stats
	defer continue_eval_stats_destroy(&cont_tune)
	defer continue_eval_stats_destroy(&cont_test)
	if run_continue {
		cont_tune = evaluate_continuation_split(cases[:], false, adp, handle, params.context_range)
		cont_test = evaluate_continuation_split(cases[:], true, adp, handle, params.context_range)
		fmt.println("=== POINT 8: SENTENCE CONTINUATION (REPORT ONLY) ===")
		for cs in ([2]struct{ name: string, st: ^Continue_Eval_Stats }{{"tune", &cont_tune}, {"test", &cont_test}}) {
			cp50, cp95, _, cmean := percentiles_ms(cs.st.time_ns[:])
			avg_lcp := f64(cs.st.total_lcp_runes) / f64(cs.st.total) if cs.st.total > 0 else 0.0
			fmt.printf("  [%s] n=%d: next_word=%.2f%% (%d) lcp>=1=%.2f%% lcp>=2=%.2f%% lcp>=3=%.2f%% lcp>=5=%.2f%% lcp>=8=%.2f%% clause=%.2f%% avg_lcp=%.2f | p50=%.2fms p95=%.2fms mean=%.2fms\n",
				cs.name, cs.st.total,
				pct(cs.st.next_word_exact, cs.st.total), cs.st.next_word_exact,
				pct(cs.st.lcp_ge_1, cs.st.total), pct(cs.st.lcp_ge_2, cs.st.total),
				pct(cs.st.lcp_ge_3, cs.st.total), pct(cs.st.lcp_ge_5, cs.st.total),
				pct(cs.st.lcp_ge_8, cs.st.total), pct(cs.st.clause_exact, cs.st.total),
				avg_lcp, cp50, cp95, cmean)
			fmt.printf("    conf>=0.50: cov=%.2f%% (%d) lcp>=2=%.2f%% nw=%.2f%% | conf>=0.70: cov=%.2f%% (%d) lcp>=2=%.2f%% nw=%.2f%% | conf>=0.85: cov=%.2f%% (%d) lcp>=2=%.2f%% nw=%.2f%%\n",
				pct(cs.st.conf50_shown, cs.st.total), cs.st.conf50_shown, pct(cs.st.conf50_lcp2, cs.st.conf50_shown), pct(cs.st.conf50_next_word, cs.st.conf50_shown),
				pct(cs.st.conf70_shown, cs.st.total), cs.st.conf70_shown, pct(cs.st.conf70_lcp2, cs.st.conf70_shown), pct(cs.st.conf70_next_word, cs.st.conf70_shown),
				pct(cs.st.conf85_shown, cs.st.total), cs.st.conf85_shown, pct(cs.st.conf85_lcp2, cs.st.conf85_shown), pct(cs.st.conf85_next_word, cs.st.conf85_shown))
		}
	}

	// 9. Write JSON report (no typed text written anywhere!).
	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}
	jb := strings.builder_make(0, 8192)
	defer strings.builder_destroy(&jb)

	metrics := read_process_metrics()
	fmt.sbprintln(&jb, "{")
	fmt.sbprintf(&jb, "  \"model\": \"%s\",\n", minfo.name)
	fmt.sbprintf(&jb, "  \"backend\": \"%s\",\n", minfo.backend)
	fmt.sbprintf(&jb, "  \"index_build_ms\": %.3f,\n", idx_build_ms)
	fmt.sbprintf(&jb, "  \"aligned\": {{\"context\": %d, \"long\": %d, \"long_total\": %d, \"typing\": %d, \"typing_total\": %d, \"tune_words\": %d, \"test_words\": %d}},\n",
		len(ctx_rows), long_aligned, len(long_rows), typing_aligned, len(typing_rows), tune_words, test_words)
	fmt.sbprintf(&jb, "  \"params\": {{\"dict_cost_weight\": %.3f, \"learn_weight\": %.3f, \"lm_left_weight\": %.3f, \"lm_right_weight\": %.3f, \"length_norm_alpha\": %.3f, \"other_prior_score\": %.3f, \"certainty_threshold\": %.3f, \"allow_ending\": %v, \"ending_min_prob\": %.3f}},\n",
		params.dict_cost_weight, params.learn_weight, params.lm_left_weight, params.lm_right_weight,
		params.length_norm_alpha, params.other_prior_score, params.certainty_threshold,
		params.allow_ending, params.ending_min_prob)
	fmt.sbprintf(&jb, "  \"load_avg\": {{\"1m\": %.2f, \"5m\": %.2f, \"15m\": %.2f}},\n", metrics.load_1m, metrics.load_5m, metrics.load_15m)
	fmt.sbprintln(&jb, "  \"splits\": {")
	fmt.sbprintln(&jb, "    \"tune\": {")
	write_mode_json(&jb, "dict_only", &tune_dict, ",")
	write_mode_json(&jb, "dict_learning", &tune_learn, ",")
	write_mode_json(&jb, "model_context", &tune_model, "")
	fmt.sbprintln(&jb, "    },")
	fmt.sbprintln(&jb, "    \"test\": {")
	write_mode_json(&jb, "dict_only", &test_dict, ",")
	write_mode_json(&jb, "dict_learning", &test_learn, ",")
	write_mode_json(&jb, "model_context", &test_model, "")
	fmt.sbprintln(&jb, "    }")
	fmt.sbprintln(&jb, "  },")
	if run_continue {
		fmt.sbprintln(&jb, "  \"sentence_continuation\": {")
		write_continue_json(&jb, "tune", &cont_tune, ",")
		write_continue_json(&jb, "test", &cont_test, "")
		fmt.sbprintln(&jb, "  },")
	}
	fmt.sbprintln(&jb, "  \"gates\": {")
	fmt.sbprintf(&jb, "    \"point2_tune_shown_top1_ge_50\": %v,\n", gate_tune_50)
	fmt.sbprintf(&jb, "    \"point2_test_shown_top1_ge_50\": %v,\n", gate_test_50)
	fmt.sbprintf(&jb, "    \"point2_passed\": %v\n", gate_point2_pass)
	fmt.sbprintln(&jb, "  }")
	fmt.sbprintln(&jb, "}")

	if werr := os.write_entire_file(out_path, transmute([]u8)strings.to_string(jb)); werr != nil {
		fmt.eprintf("failed to write report %s: %v\n", out_path, werr)
		os.exit(1)
	}
	fmt.printf("report written: %s\n", out_path)
}

@(private = "file")
load_predict_long_tsv :: proc(path: string, canonical: bool) -> ([dynamic]Long_Row, []u8, bool) {
	rows := make([dynamic]Long_Row)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("%s:0: failed to read file: %v\n", path, err)
		delete(rows)
		return nil, nil, false
	}
	text := string(data)
	lineno := 0
	for raw_line in strings.split_lines_iterator(&text) {
		lineno += 1
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		t1 := strings.index_byte(line, '\t')
		if t1 <= 0 || t1 + 1 >= len(line) {
			delete(rows); delete(data)
			return nil, nil, false
		}
		rest1 := line[t1 + 1:]
		t2 := strings.index_byte(rest1, '\t')
		if t2 <= 0 || t2 + 1 >= len(rest1) {
			delete(rows); delete(data)
			return nil, nil, false
		}
		id := strings.trim_space(line[:t1])
		reading := strings.trim_space(rest1[:t2])
		expected := strings.trim_space(rest1[t2 + 1:])
		if len(id) == 0 || len(reading) == 0 || len(expected) == 0 {
			delete(rows); delete(data)
			return nil, nil, false
		}
		is_test := (dict.key_hash(transmute([]u8)id) & 1) != 0
		append(&rows, Long_Row{id = id, reading = reading, expected = expected, is_test = is_test})
	}
	if canonical && len(rows) < CANONICAL_LONG_ROWS {
		delete(rows); delete(data)
		return nil, nil, false
	}
	return rows, data, true
}

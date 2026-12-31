#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/kana"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

@(private = "file")
Kana_Symbol_Row :: struct {
	kind:     u8, // 'J', 'E', 'P', 'Q'
	left:     string,
	right:    string,
	reading:  string,
	japanese: string,
	typed:    string,
}

@(private = "file")
load_kana_symbol_rows :: proc(path: string) -> ([dynamic]Kana_Symbol_Row, []u8, bool) {
	rows := make([dynamic]Kana_Symbol_Row)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		delete(rows)
		return nil, nil, false
	}
	txt := string(data)
	for raw_line in strings.split_lines_iterator(&txt) {
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		parts: [6]string
		rest := line
		ok := true
		for pi in 0 ..< 5 {
			t := strings.index_byte(rest, '\t')
			if t < 0 {
				ok = false
				break
			}
			parts[pi] = rest[:t]
			rest = rest[t + 1:]
		}
		if !ok do continue
		parts[5] = rest
		w := strings.trim_space(parts[0])
		if len(w) != 1 do continue
		k := w[0]
		if k != 'J' && k != 'E' && k != 'P' && k != 'Q' do continue
		append(&rows, Kana_Symbol_Row{
			kind     = k,
			left     = parts[1],
			right    = parts[2],
			reading  = parts[3],
			japanese = parts[4],
			typed    = parts[5],
		})
	}
	return rows, data, len(rows) > 0
}

// Map any printable US-keyboard ASCII byte (0x21..0x7E) to the exact Key delivered
// in Kana mode with latin_keys = .US (Karabiner US-as-JIS chords included).
@(private = "package")
us_ascii_to_kana_key :: proc(c: u8) -> (k: engine.Key, ok: bool) {
	if c < 0x21 || c > 0x7E do return {}, false
	switch c {
	// Karabiner special chords:
	case '`':  return engine.Key{kind = .Char, r = 'ろ', latin = '`', jis_kana = true}, true
	case '~':  return engine.Key{kind = .Char, r = 'ヶ', latin = '~', jis_kana = true}, true
	case '_':  return engine.Key{kind = .Char, r = 'ー', latin = '_', jis_kana = true}, true
	case '+':  return engine.Key{kind = .Char, r = '」', latin = '+', jis_kana = true}, true
	case '|':  return engine.Key{kind = .Char, r = '「', latin = '|', jis_kana = true}, true
	case '?':  return engine.Key{kind = .Char, r = '?',  latin = '?', jis_kana = true}, true
	case '"':  return engine.Key{kind = .Char, r = '"',  latin = '"', jis_kana = false}, true
	// Standard US keycodes through JIS kana table:
	case '!':  return engine.Key{kind = .Char, r = 'ぬ', latin = '!', jis_kana = true}, true
	case '@':  return engine.Key{kind = .Char, r = 'ふ', latin = '@', jis_kana = true}, true
	case '#':  return engine.Key{kind = .Char, r = 'ぁ', latin = '#', jis_kana = true}, true
	case '$':  return engine.Key{kind = .Char, r = 'ぅ', latin = '$', jis_kana = true}, true
	case '%':  return engine.Key{kind = .Char, r = 'ぇ', latin = '%', jis_kana = true}, true
	case '^':  return engine.Key{kind = .Char, r = 'ぉ', latin = '^', jis_kana = true}, true
	case '&':  return engine.Key{kind = .Char, r = 'ゃ', latin = '&', jis_kana = true}, true
	case '*':  return engine.Key{kind = .Char, r = 'ゅ', latin = '*', jis_kana = true}, true
	case '(':  return engine.Key{kind = .Char, r = 'ょ', latin = '(', jis_kana = true}, true
	case ')':  return engine.Key{kind = .Char, r = 'を', latin = ')', jis_kana = true}, true
	case '1':  return engine.Key{kind = .Char, r = 'ぬ', latin = '1', jis_kana = true}, true
	case '2':  return engine.Key{kind = .Char, r = 'ふ', latin = '2', jis_kana = true}, true
	case '3':  return engine.Key{kind = .Char, r = 'あ', latin = '3', jis_kana = true}, true
	case '4':  return engine.Key{kind = .Char, r = 'う', latin = '4', jis_kana = true}, true
	case '5':  return engine.Key{kind = .Char, r = 'え', latin = '5', jis_kana = true}, true
	case '6':  return engine.Key{kind = .Char, r = 'お', latin = '6', jis_kana = true}, true
	case '7':  return engine.Key{kind = .Char, r = 'や', latin = '7', jis_kana = true}, true
	case '8':  return engine.Key{kind = .Char, r = 'ゆ', latin = '8', jis_kana = true}, true
	case '9':  return engine.Key{kind = .Char, r = 'よ', latin = '9', jis_kana = true}, true
	case '0':  return engine.Key{kind = .Char, r = 'わ', latin = '0', jis_kana = true}, true
	case '-':  return engine.Key{kind = .Char, r = 'ほ', latin = '-', jis_kana = true}, true
	case '=':  return engine.Key{kind = .Char, r = 'へ', latin = '=', jis_kana = true}, true
	case '[':  return engine.Key{kind = .Char, r = '゛', latin = '[', jis_kana = true}, true
	case '{':  return engine.Key{kind = .Char, r = '゛', latin = '{', jis_kana = true}, true
	case ']':  return engine.Key{kind = .Char, r = '゜', latin = ']', jis_kana = true}, true
	case '}':  return engine.Key{kind = .Char, r = '「', latin = '}', jis_kana = true}, true
	case '\\': return engine.Key{kind = .Char, r = 'む', latin = '\\', jis_kana = true}, true
	case ';':  return engine.Key{kind = .Char, r = 'れ', latin = ';', jis_kana = true}, true
	case ':':  return engine.Key{kind = .Char, r = 'れ', latin = ':', jis_kana = true}, true
	case '\'': return engine.Key{kind = .Char, r = 'け', latin = '\'', jis_kana = true}, true
	case ',':  return engine.Key{kind = .Char, r = 'ね', latin = ',', jis_kana = true}, true
	case '<':  return engine.Key{kind = .Char, r = '、', latin = '<', jis_kana = true}, true
	case '.':  return engine.Key{kind = .Char, r = 'る', latin = '.', jis_kana = true}, true
	case '>':  return engine.Key{kind = .Char, r = '。', latin = '>', jis_kana = true}, true
	case '/':  return engine.Key{kind = .Char, r = 'め', latin = '/', jis_kana = true}, true
	}
	// Letters a-z, A-Z:
	sh := c >= 'A' && c <= 'Z'
	lo := c + ('a' - 'A') if sh else c
	kc: u16 = 0
	switch lo {
	case 'a': kc = 0x00; case 's': kc = 0x01; case 'd': kc = 0x02; case 'f': kc = 0x03
	case 'h': kc = 0x04; case 'g': kc = 0x05; case 'z': kc = 0x06; case 'x': kc = 0x07
	case 'c': kc = 0x08; case 'v': kc = 0x09; case 'b': kc = 0x0B; case 'q': kc = 0x0C
	case 'w': kc = 0x0D; case 'e': kc = 0x0E; case 'r': kc = 0x0F; case 'y': kc = 0x10
	case 't': kc = 0x11; case 'o': kc = 0x1F; case 'u': kc = 0x20; case 'i': kc = 0x22
	case 'p': kc = 0x23; case 'l': kc = 0x25; case 'j': kc = 0x26; case 'k': kc = 0x28
	case 'n': kc = 0x2D; case 'm': kc = 0x2E
	case: return {}, false
	}
	cp := kana.jis_kana_lookup(kc, sh)
	if cp == 0 do return {}, false
	return engine.Key{kind = .Char, r = rune(cp), latin = c, jis_kana = true}, true
}

// Convert any printable ASCII string to its US-keyboard Kana key sequence.
@(private = "file")
ascii_string_to_kana_keys :: proc(typed: string, out: ^[dynamic]engine.Key) -> bool {
	clear(out)
	for i in 0 ..< len(typed) {
		k, ok := us_ascii_to_kana_key(typed[i])
		if !ok do return false
		append(out, k)
	}
	return len(out) > 0
}

// Convert a Japanese reading into its FULL US-keyboard Kana key sequence (letters, digits,
// symbols, small kana, を, 、, 。, ー, 「, 」, and voicing keys `[` / `]`), populating `latin`
// on EVERY key so Point 4 measures the real frequency of all-ASCII Kana compositions.
@(private = "file")
reading_to_full_us_kana_keys :: proc(reading: string, out: ^[dynamic]engine.Key) -> (all_ascii: bool) {
	clear(out)
	all_ascii = true

	kana_to_us_latin :: proc(r: rune) -> (latin: u8, ok: bool) {
		switch r {
		case 'ぬ': return '1', true; case 'ふ': return '2', true; case 'あ': return '3', true
		case 'う': return '4', true; case 'え': return '5', true; case 'お': return '6', true
		case 'や': return '7', true; case 'ゆ': return '8', true; case 'よ': return '9', true
		case 'わ': return '0', true; case 'ほ': return '-', true; case 'へ': return '=', true
		case 'た': return 'q', true; case 'て': return 'w', true; case 'い': return 'e', true
		case 'す': return 'r', true; case 'か': return 't', true; case 'ん': return 'y', true
		case 'な': return 'u', true; case 'に': return 'i', true; case 'ら': return 'o', true
		case 'せ': return 'p', true; case '゛': return '[', true; case '゜': return ']', true
		case 'ち': return 'a', true; case 'と': return 's', true; case 'し': return 'd', true
		case 'は': return 'f', true; case 'き': return 'g', true; case 'く': return 'h', true
		case 'ま': return 'j', true; case 'の': return 'k', true; case 'り': return 'l', true
		case 'れ': return ';', true; case 'け': return '\'', true; case 'む': return '\\', true
		case 'つ': return 'z', true; case 'さ': return 'x', true; case 'そ': return 'c', true
		case 'ひ': return 'v', true; case 'こ': return 'b', true; case 'み': return 'n', true
		case 'も': return 'm', true; case 'ね': return ',', true; case 'る': return '.', true
		case 'め': return '/', true; case 'ろ': return '`', true; case 'ー': return '_', true
		case 'ぁ': return '#', true; case 'ぅ': return '$', true; case 'ぇ': return '%', true
		case 'ぉ': return '^', true; case 'ゃ': return '&', true; case 'ゅ': return '*', true
		case 'ょ': return '(', true; case 'を': return ')', true; case 'ぃ': return 'E', true
		case 'ゐ': return 'V', true; case 'っ': return 'Z', true; case '、': return '<', true
		case '。': return '>', true; case '「': return '}', true; case '」': return '+', true
		case 'ヶ': return '~', true
		}
		return 0, false
	}

	split_voiced :: proc(r: rune) -> (base: rune, mark: rune, mark_lat: u8, ok: bool) {
		if r == 'ゔ' do return 'う', '゛', '[', true
		if r == 'が' || r == 'ぎ' || r == 'ぐ' || r == 'げ' || r == 'ご' ||
		   r == 'ざ' || r == 'じ' || r == 'ず' || r == 'ぜ' || r == 'ぞ' ||
		   r == 'だ' || r == 'ぢ' || r == 'づ' || r == 'で' || r == 'ど' ||
		   r == 'ば' || r == 'び' || r == 'ぶ' || r == 'べ' || r == 'ぼ' {
			return r - 1, '゛', '[', true
		}
		if r == 'ぱ' || r == 'ぴ' || r == 'ぷ' || r == 'ぺ' || r == 'ぽ' {
			return r - 2, '゜', ']', true
		}
		return r, 0, 0, false
	}

	for r in reading {
		if lat, ok := kana_to_us_latin(r); ok {
			append(out, engine.Key{kind = .Char, r = r, latin = lat, jis_kana = true})
		} else if base, mark, mlat, is_v := split_voiced(r); is_v {
			bl, bok := kana_to_us_latin(base)
			if !bok do all_ascii = false
			append(out, engine.Key{kind = .Char, r = base, latin = bl, jis_kana = true})
			append(out, engine.Key{kind = .Char, r = mark, latin = mlat, jis_kana = true})
		} else if r >= 0x21 && r <= 0x7E {
			append(out, engine.Key{kind = .Char, r = r, latin = u8(r), jis_kana = false})
		} else {
			all_ascii = false
			append(out, engine.Key{kind = .Char, r = r, jis_kana = (r >= 0x3041 && r <= 0x30FC)})
		}
	}
	if len(out) < 2 {
		all_ascii = false
	}
	return all_ascii
}

// Convert a `P` (pair) row's `typed` text into Romaji keys: matched enclosing marks stay literal,
// while inner Japanese kana (including voiced kana and yoon) are converted via `hiragana_to_romaji`.
@(private = "file")
pair_row_to_romaji_keys :: proc(reading: string, typed: string, sb: ^strings.Builder) {
	_ = reading
	strings.builder_reset(sb)

	tmp_kana: strings.Builder
	strings.builder_init(&tmp_kana)
	defer strings.builder_destroy(&tmp_kana)
	rm_tmp: strings.Builder
	strings.builder_init(&rm_tmp)
	defer strings.builder_destroy(&rm_tmp)

	flush_kana :: proc(tk: ^strings.Builder, rm: ^strings.Builder, dst: ^strings.Builder) {
		if len(strings.to_string(tk^)) == 0 do return
		hiragana_to_romaji(strings.to_string(tk^), rm)
		strings.write_string(dst, strings.to_string(rm^))
		strings.builder_reset(tk)
	}

	is_yoon_base :: proc "contextless" (r: rune) -> bool {
		return r == 'き' || r == 'し' || r == 'ち' || r == 'に' || r == 'ひ' ||
			r == 'み' || r == 'り' || r == 'ぎ' || r == 'じ' || r == 'び' || r == 'ぴ'
	}

	// Pass 1: simulate Kana emission to identify which `[`/`]`/`(` keys act as natural kana
	// (voicing a preceding voiceable kana or yoon `ょ` after a yoon base), then match pairs
	// using the same non-natural-first stack rule as `engine.analyze_enclosing_pairs`.
	Stack_Entry :: struct {
		idx:          int,
		ch:           u8,
		natural_kana: bool,
	}
	stack: [16]Stack_Entry
	sp := 0
	is_delim: [256]bool
	sim_last: rune = 0
	for i in 0 ..< min(len(typed), len(is_delim)) {
		c := typed[i]
		k, ok := us_ascii_to_kana_key(c)
		natural := false
		if ok {
			if (k.r == '゛' || k.r == '゜') && sim_last != 0 {
				v := kana.apply_voicing(u32(sim_last), u32(k.r))
				if v != u32(sim_last) {
					natural = true
					sim_last = rune(v)
				} else {
					sim_last = k.r
				}
			} else {
				if c == '(' && is_yoon_base(sim_last) {
					natural = true
				}
				sim_last = k.r
			}
		}

		// Symmetric quotes: close innermost matching open, else push.
		if c == '"' || c == '\'' || c == '`' {
			found := -1
			for j := sp - 1; j >= 0; j -= 1 {
				if stack[j].ch == c {
					found = j
					break
				}
			}
			if found >= 0 && i > stack[found].idx {
				is_delim[stack[found].idx] = true
				is_delim[i] = true
				for j := found; j + 1 < sp; j += 1 {
					stack[j] = stack[j + 1]
				}
				sp -= 1
			} else if sp < len(stack) {
				stack[sp] = Stack_Entry{idx = i, ch = c, natural_kana = false}
				sp += 1
			}
			continue
		}

		if c == '(' || c == '[' || c == '{' || c == '<' {
			if sp < len(stack) {
				stack[sp] = Stack_Entry{idx = i, ch = c, natural_kana = natural}
				sp += 1
			}
			continue
		}

		want_open: u8 = 0
		switch c {
		case ')': want_open = '('
		case ']': want_open = '['
		case '}': want_open = '{'
		case '>': want_open = '<'
		}
		if want_open != 0 {
			found := -1
			for j := sp - 1; j >= 0; j -= 1 {
				if stack[j].ch == want_open && !stack[j].natural_kana {
					found = j
					break
				}
			}
			if found < 0 {
				for j := sp - 1; j >= 0; j -= 1 {
					if stack[j].ch == want_open {
						found = j
						break
					}
				}
			}
			if found >= 0 && i > stack[found].idx {
				is_delim[stack[found].idx] = true
				is_delim[i] = true
				for j := found; j + 1 < sp; j += 1 {
					stack[j] = stack[j + 1]
				}
				sp -= 1
			}
		}
	}

	// Pass 2: walk `typed`; emit matched delimiters literally and accumulate inner kana
	// (handling in-place voicing with `v != u32(runes[rn - 1])`).
	runes: [256]rune
	rn := 0
	flush_runes :: proc(runes: []rune, rn: ^int, tk: ^strings.Builder, rm: ^strings.Builder, dst: ^strings.Builder) {
		if rn^ == 0 do return
		strings.builder_reset(tk)
		for ri in 0 ..< rn^ {
			strings.write_rune(tk, runes[ri])
		}
		flush_kana(tk, rm, dst)
		rn^ = 0
	}

	for i in 0 ..< len(typed) {
		c := typed[i]
		if i < len(is_delim) && is_delim[i] {
			flush_runes(runes[:], &rn, &tmp_kana, &rm_tmp, sb)
			strings.write_byte(sb, c)
			continue
		}
		k, ok := us_ascii_to_kana_key(c)
		if !ok do continue
		if (k.r == '゛' || k.r == '゜') && rn > 0 {
			v := kana.apply_voicing(u32(runes[rn - 1]), u32(k.r))
			if v != u32(runes[rn - 1]) {
				runes[rn - 1] = rune(v)
				continue
			}
		}
		if rn < len(runes) {
			runes[rn] = k.r
			rn += 1
		}
	}
	flush_runes(runes[:], &rn, &tmp_kana, &rm_tmp, sb)
}

// Strict pair surface match for Romaji mode: accepts exact width-normalised `expected`,
// or the exact Romaji bracket equivalent (`[` -> `「`, `]` -> `」`) since real konbu.dict
// maps `[`/`]` to `「`/`」` in Romaji mode while keeping the inner Japanese strictly identical.
@(private = "file")
romaji_pair_surface_matches :: proc(got: string, expected: string) -> bool {
	if engine.eval_surfaces_width_equal(got, expected) {
		return true
	}
	if !strings.contains_any(expected, "[]") {
		return false
	}
	alt_sb: strings.Builder
	strings.builder_init(&alt_sb)
	defer strings.builder_destroy(&alt_sb)
	for r in expected {
		if r == '[' {
			strings.write_string(&alt_sb, "「")
		} else if r == ']' {
			strings.write_string(&alt_sb, "」")
		} else {
			strings.write_rune(&alt_sb, r)
		}
	}
	return engine.eval_surfaces_width_equal(got, strings.to_string(alt_sb))
}

@(private = "file")
drive_kana_keys_sym :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	left: string,
	right: string,
	keys: []engine.Key,
	strip_latin: bool = false,
) -> (surface: string, final_en: bool, final_pair: bool, settle_ns: i64) {
	init_doc := strings.concatenate({left, right})
	defer delete(init_doc)

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, init_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return "", false, false, 0
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA)
	entry.sess.comp.live = true

	for raw_k in keys {
		k := raw_k
		if strip_latin {
			k.latin = 0
		}
		_ = imk.session_handle_key(st, id, &c, k)
	}

	t0 := time.tick_now()
	pump_until_pause_settled(st, entry, id, 3 * time.Second)
	settle_ns = time.duration_nanoseconds(time.tick_since(t0))
	final_en = entry.sess.english.visible && !entry.sess.english.pair_visible
	final_pair = entry.sess.english.visible && entry.sess.english.pair_visible

	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
	doc := imk.fake_client_text(&fc)
	if len(doc) >= len(left) + len(right) && strings.has_prefix(doc, left) && strings.has_suffix(doc, right) {
		mid := engine.strip_auto_space(doc[len(left):len(doc) - len(right)], entry.auto_space_available)
		surface, _ = strings.clone(mid)
	}
	return surface, final_en, final_pair, settle_ns
}

@(private = "file")
drive_list_leader_sym :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	left: string,
	right: string,
	kana_mode: bool,
	kana_keys: []engine.Key,
	romaji_keys: string,
) -> (cand0: string, cand1: string) {
	init_doc := strings.concatenate({left, right})
	defer delete(init_doc)

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, init_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return "", ""
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	imk.controller_set_mode(ctrl, imk.INPUT_MODE_KANA if kana_mode else imk.INPUT_MODE_JAPANESE)
	entry.sess.comp.live = true

	if kana_mode {
		for k in kana_keys {
			_ = imk.session_handle_key(st, id, &c, k)
		}
	} else {
		pos := 0
		for pos < len(romaji_keys) {
			r, w := utf8.decode_rune_in_string(romaji_keys[pos:])
			if w <= 0 do break
			pos += w
			lat := u8(r) if (r >= 0x21 && r <= 0x7E) else u8(0)
			_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Char, r = r, latin = lat})
		}
	}
	pump_until_pause_settled(st, entry, id, 3 * time.Second)
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Space})
	dl := time.tick_add(time.tick_now(), 3 * time.Second)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		if entry.active_ticket == 0 && !entry.english_pending_valid do break
		imk.pump_main_runloop(0.001)
	}

	cands, focused := engine.session_seg_candidates(&entry.sess)
	if len(cands) > 0 && focused == 0 {
		cand0, _ = strings.clone(cands[0].surface)
		if len(cands) > 1 {
			cand1, _ = strings.clone(cands[1].surface)
		}
	}
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Escape})
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})
	return cand0, cand1
}

@(private = "package")
run_kana_symbols_eval :: proc(
	dict_path: string,
	eval_dir: string,
	model_dir: string,
	out_path: string,
) -> bool {
	ensure_self_test_app()

	ks_path, _ := filepath.join({eval_dir, "kana_symbols.tsv"}, context.allocator)
	defer delete(ks_path)
	ks_rows, ks_raw, ks_ok := load_kana_symbol_rows(ks_path)
	if !ks_ok || len(ks_rows) == 0 {
		fmt.eprintln("eval:kana_symbols FAIL: could not load eval/kana_symbols.tsv")
		return false
	}
	defer {
		delete(ks_rows)
		delete(ks_raw)
	}

	kl_path, _ := filepath.join({eval_dir, "kana_letters.tsv"}, context.allocator)
	defer delete(kl_path)
	kl_rows, kl_raw, kl_ok := load_english_rows(kl_path, require_canonical = false)
	if !kl_ok { return false }
	defer { delete(kl_rows); delete(kl_raw) }

	mozc_path, _ := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	defer delete(mozc_path)
	ctx_path, _ := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	defer delete(ctx_path)
	long_path, _ := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	defer delete(long_path)
	typing_path, _ := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	defer delete(typing_path)
	en_path, _ := filepath.join({eval_dir, "english.tsv"}, context.allocator)
	defer delete(en_path)

	mozc_rows, mozc_raw, mozc_ok := load_mozc_rows(mozc_path)
	ctx_rows, ctx_raw, ctx_ok := load_context_rows(ctx_path)
	long_rows, long_raw, long_ok := load_long_rows(long_path)
	typing_rows, typing_raw, typing_ok := load_typing_rows(typing_path)
	en_rows, en_raw, en_ok := load_english_rows(en_path, require_canonical = true)
	if !mozc_ok || !ctx_ok || !long_ok || !typing_ok || !en_ok {
		fmt.eprintln("eval:kana_symbols FAIL: could not load standard eval datasets")
		return false
	}
	defer {
		for r in mozc_rows { delete(r.id) }
		delete(mozc_rows); delete(mozc_raw)
		delete(ctx_rows); delete(ctx_raw)
		delete(long_rows); delete(long_raw)
		delete(typing_rows); delete(typing_raw)
		delete(en_rows); delete(en_raw)
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("eval:kana_symbols FAIL: dict open error (%v)\n", derr)
		return false
	}
	defer dictfile.close(&df)

	eng, aerr := new(engine.Engine)
	if aerr != .None || eng == nil { return false }
	defer free(eng)
	init_eng, eerr := engine.init(df.v)
	if eerr != .None { return false }
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()
	if !imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = gpt2_metal.adapter(), dir = model_dir},
		initial_model_name = "genmai-90M",
		use_context        = true,
		context_range      = model.default_context_range(),
	}) {
		return false
	}
	ctrl := imk.create_controller_for_test()
	if ctrl == nil { return false }
	defer {
		imk.controller_will_close(ctrl)
		imk.release_controller(ctrl)
	}
	id := imk.controller_session_id(ctrl)
	imk.controller_activate(ctrl)
	entry, eok := imk.session_table_lookup(st, id)
	if !eok { return false }

	w := imk.session_table_worker(st)
	snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
	if !rok || snap.model_state != request.Model.Ready {
		fmt.eprintln("eval:kana_symbols FAIL: genmai-90M did not reach Ready")
		return false
	}

	warm := drive_app_row(st, ctrl, entry, id, "", "", "きょうはいいてんき", true, false)
	delete(warm.surface)

	keys_buf := make([dynamic]engine.Key, 0, 128)
	defer delete(keys_buf)
	rm_sb: strings.Builder
	strings.builder_init(&rm_sb)
	defer strings.builder_destroy(&rm_sb)

	// =========================================================================
	// 1. eval/kana_symbols.tsv in KANA mode (commit + Space list leader)
	// =========================================================================
	j_tot, j_ok, j_ctx_tot, j_ctx_ok, j_no_tot, j_no_ok := 0, 0, 0, 0, 0, 0
	e_tot, e_ok, e_ctx_tot, e_ctx_ok, e_no_tot, e_no_ok := 0, 0, 0, 0, 0, 0
	p_tot, p_ok, p_ctx_tot, p_ctx_ok, p_no_tot, p_no_ok := 0, 0, 0, 0, 0, 0
	q_tot, q_ok, q_ctx_tot, q_ctx_ok, q_no_tot, q_no_ok := 0, 0, 0, 0, 0, 0
	list_jp_ctx_tot, list_jp_ctx_ok := 0, 0
	list_e_tot, list_e_first := 0, 0
	list_p_tot, list_p_offered, list_p_first := 0, 0, 0

	ks_lats := make([dynamic]i64, 0, len(ks_rows))
	defer delete(ks_lats)

	for row, idx in ks_rows {
		if !ascii_string_to_kana_keys(row.typed, &keys_buf) {
			fmt.eprintf("  WARN: row %d failed ascii_string_to_kana_keys\n", idx + 1)
			continue
		}
		has_ctx := len(row.left) > 0 || len(row.right) > 0
		surf, is_en, is_pair, ns := drive_kana_keys_sym(st, ctrl, entry, id, row.left, row.right, keys_buf[:])
		defer delete(surf)
		append(&ks_lats, ns)

		c0, c1 := drive_list_leader_sym(st, ctrl, entry, id, row.left, row.right, true, keys_buf[:], "")
		defer delete(c0)
		defer delete(c1)

		switch row.kind {
		case 'J':
			j_tot += 1
			hit := !is_en && !is_pair && surf != row.typed
			if hit do j_ok += 1
			if has_ctx {
				j_ctx_tot += 1
				if hit do j_ctx_ok += 1
				list_jp_ctx_tot += 1
				if c0 != row.typed && len(c0) > 0 do list_jp_ctx_ok += 1
			} else {
				j_no_tot += 1
				if hit do j_no_ok += 1
			}
		case 'Q':
			q_tot += 1
			hit := !is_en && !is_pair && surf != row.typed
			if hit do q_ok += 1
			if has_ctx {
				q_ctx_tot += 1
				if hit do q_ctx_ok += 1
				list_jp_ctx_tot += 1
				if c0 != row.typed && len(c0) > 0 do list_jp_ctx_ok += 1
			} else {
				q_no_tot += 1
				if hit do q_no_ok += 1
			}
		case 'E':
			e_tot += 1
			hit := is_en && surf == row.typed
			if hit do e_ok += 1
			if has_ctx {
				e_ctx_tot += 1
				if hit do e_ctx_ok += 1
			} else {
				e_no_tot += 1
				if hit do e_no_ok += 1
			}
			list_e_tot += 1
			if c0 == row.typed do list_e_first += 1
		case 'P':
			p_tot += 1
			// Score P rows strictly against expected width-normalised surface (never bare `is_pair`).
			hit := engine.eval_surfaces_width_equal(surf, row.japanese)
			if hit do p_ok += 1
			if has_ctx {
				p_ctx_tot += 1
				if hit do p_ctx_ok += 1
			} else {
				p_no_tot += 1
				if hit do p_no_ok += 1
			}
			list_p_tot += 1
			if engine.eval_surfaces_width_equal(c0, row.japanese) {
				list_p_first += 1
				list_p_offered += 1
			} else if engine.eval_surfaces_width_equal(c1, row.japanese) {
				list_p_offered += 1
			}
		}
	}
	ks_p50, ks_p95, _, _ := percentiles_ms(ks_lats[:])

	// =========================================================================
	// 2. Point 4: ALL 667 JP rows (mozc, context, long, typing) in KANA mode
	//    with FULL US keyboard `latin` (letters, digits, symbols, voicing)!
	// =========================================================================
	Sym_Diff :: struct {
		mode:    string,
		dataset: string,
		row_num: int,
		kind:    string,
	}
	diffs := make([dynamic]Sym_Diff, 0, 128)
	defer delete(diffs)

	kana_667_tot, kana_667_changed, kana_667_sw_en, kana_667_sw_pair := 0, 0, 0, 0
	kana_ctx_list_tot, kana_ctx_list_jp_first := 0, 0

	check_kana_jp_row :: proc(
		st: ^imk.Session_Table,
		ctrl: rawptr,
		entry: ^imk.Session_Entry,
		id: imk.Session_ID,
		dataset: string,
		row_num: int,
		left: string,
		right: string,
		reading: string,
		check_list: bool,
		keys_buf: ^[dynamic]engine.Key,
		tot: ^int,
		changed: ^int,
		sw_en: ^int,
		sw_pair: ^int,
		list_tot: ^int,
		list_jp: ^int,
		diffs: ^[dynamic]Sym_Diff,
	) {
		_ = reading_to_full_us_kana_keys(reading, keys_buf)
		if len(keys_buf) == 0 do return
		tot^ += 1
		s_new, en_new, pair_new, _ := drive_kana_keys_sym(st, ctrl, entry, id, left, right, keys_buf[:], strip_latin = false)
		defer delete(s_new)
		s_base, _, _, _ := drive_kana_keys_sym(st, ctrl, entry, id, left, right, keys_buf[:], strip_latin = true)
		defer delete(s_base)
		if s_new != s_base {
			changed^ += 1
			k := "surface_diff"
			if en_new {
				sw_en^ += 1
				k = "switched_to_ascii"
			} else if pair_new {
				sw_pair^ += 1
				k = "switched_to_pair"
			}
			append(diffs, Sym_Diff{mode = "kana", dataset = dataset, row_num = row_num, kind = k})
		}
		if check_list {
			list_tot^ += 1
			c0, c1 := drive_list_leader_sym(st, ctrl, entry, id, left, right, true, keys_buf[:], "")
			defer delete(c0)
			defer delete(c1)
			// Build typed ASCII for comparison.
			tbuf: [engine.MAX_TYPED_KEYS]u8
			tn := 0
			all_l := true
			for k in keys_buf {
				if k.latin == 0 || tn >= len(tbuf) { all_l = false; break }
				tbuf[tn] = k.latin
				tn += 1
			}
			typed_s := string(tbuf[:tn]) if all_l else ""
			if len(c0) > 0 && (len(typed_s) == 0 || c0 != typed_s) {
				list_jp^ += 1
			} else {
				append(diffs, Sym_Diff{mode = "kana_list", dataset = dataset, row_num = row_num, kind = "ascii_led_list"})
			}
		}
	}

	for row, idx in mozc_rows {
		check_kana_jp_row(st, ctrl, entry, id, "mozc", idx + 1, "", "", row.reading, false, &keys_buf, &kana_667_tot, &kana_667_changed, &kana_667_sw_en, &kana_667_sw_pair, &kana_ctx_list_tot, &kana_ctx_list_jp_first, &diffs)
	}
	for row, idx in ctx_rows {
		check_kana_jp_row(st, ctrl, entry, id, "context", idx + 1, row.left, row.right, row.reading, true, &keys_buf, &kana_667_tot, &kana_667_changed, &kana_667_sw_en, &kana_667_sw_pair, &kana_ctx_list_tot, &kana_ctx_list_jp_first, &diffs)
	}
	for row, idx in long_rows {
		check_kana_jp_row(st, ctrl, entry, id, "long", idx + 1, "", "", row.reading, false, &keys_buf, &kana_667_tot, &kana_667_changed, &kana_667_sw_en, &kana_667_sw_pair, &kana_ctx_list_tot, &kana_ctx_list_jp_first, &diffs)
	}
	{
		tmp_sess, ts_err := engine.session_init(eng, live = false, model_off = true)
		if ts_err == .None {
			defer engine.session_destroy(&tmp_sess)
			for row, idx in typing_rows {
				engine.session_reset(&tmp_sess)
				for ci in 0 ..< len(row.keys) {
					_, _ = engine.session_key(&tmp_sess, engine.Key{kind = .Char, r = rune(row.keys[ci])})
				}
				fin, _ := engine.session_key(&tmp_sess, engine.Key{kind = .Enter})
				if len(fin.inserted_reading) > 0 {
					rd_copy, _ := strings.clone(fin.inserted_reading)
					defer delete(rd_copy)
					check_kana_jp_row(st, ctrl, entry, id, "typing", idx + 1, "", "", rd_copy, false, &keys_buf, &kana_667_tot, &kana_667_changed, &kana_667_sw_en, &kana_667_sw_pair, &kana_ctx_list_tot, &kana_ctx_list_jp_first, &diffs)
				}
			}
		}
	}

	// =========================================================================
	// 3. Point 5: ROMAJI mode on ALL 667 JP rows + english.tsv + kana_letters.tsv + kana_symbols.tsv
	// =========================================================================
	rom_667_tot, rom_667_changed := 0, 0
	rom_mozc_new_hits, rom_mozc_base_hits := 0, 0
	rom_ctx_new_hits, rom_ctx_base_hits := 0, 0
	rom_long_new_hits, rom_long_base_hits := 0, 0
	rom_typ_new_hits, rom_typ_base_hits := 0, 0

	check_romaji_jp_row :: proc(
		st: ^imk.Session_Table,
		ctrl: rawptr,
		entry: ^imk.Session_Entry,
		id: imk.Session_ID,
		dataset: string,
		row_num: int,
		left: string,
		right: string,
		keys_ascii: string,
		expected: string,
		tot: ^int,
		changed: ^int,
		new_hits: ^int,
		base_hits: ^int,
		diffs: ^[dynamic]Sym_Diff,
	) {
		tot^ += 1
		s_new, en_new, _, _ := drive_romaji_app_row(st, ctrl, entry, id, left, right, keys_ascii, strip_latin = false)
		defer delete(s_new)
		s_base, _, _, _ := drive_romaji_app_row(st, ctrl, entry, id, left, right, keys_ascii, strip_latin = true)
		defer delete(s_base)
		if engine.eval_surfaces_width_equal(s_new, expected) do new_hits^ += 1
		if engine.eval_surfaces_width_equal(s_base, expected) do base_hits^ += 1
		if s_new != s_base {
			changed^ += 1
			append(diffs, Sym_Diff{
				mode    = "romaji",
				dataset = dataset,
				row_num = row_num,
				kind    = "switched_to_ascii" if en_new else "surface_diff",
			})
		}
	}

	for row, idx in mozc_rows {
		hiragana_to_romaji(row.reading, &rm_sb)
		check_romaji_jp_row(st, ctrl, entry, id, "mozc", idx + 1, "", "", strings.to_string(rm_sb), row.expected, &rom_667_tot, &rom_667_changed, &rom_mozc_new_hits, &rom_mozc_base_hits, &diffs)
	}
	for row, idx in ctx_rows {
		hiragana_to_romaji(row.reading, &rm_sb)
		check_romaji_jp_row(st, ctrl, entry, id, "context", idx + 1, row.left, row.right, strings.to_string(rm_sb), row.expected, &rom_667_tot, &rom_667_changed, &rom_ctx_new_hits, &rom_ctx_base_hits, &diffs)
	}
	for row, idx in long_rows {
		hiragana_to_romaji(row.reading, &rm_sb)
		check_romaji_jp_row(st, ctrl, entry, id, "long", idx + 1, "", "", strings.to_string(rm_sb), row.expected, &rom_667_tot, &rom_667_changed, &rom_long_new_hits, &rom_long_base_hits, &diffs)
	}
	for row, idx in typing_rows {
		check_romaji_jp_row(st, ctrl, entry, id, "typing", idx + 1, "", "", row.keys, row.expected, &rom_667_tot, &rom_667_changed, &rom_typ_new_hits, &rom_typ_base_hits, &diffs)
	}

	// Romaji on eval/kana_letters.tsv (100 rows):
	rom_kl_j_tot, rom_kl_j_ok, rom_kl_e_tot, rom_kl_e_ok := 0, 0, 0, 0
	for row in kl_rows {
		if row.want_en {
			rom_kl_e_tot += 1
			s, sw, _, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, row.typed)
			defer delete(s)
			if sw && s == row.typed do rom_kl_e_ok += 1
		} else {
			rom_kl_j_tot += 1
			hiragana_to_romaji(row.reading, &rm_sb)
			s, sw, _, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, strings.to_string(rm_sb))
			defer delete(s)
			if !sw && s != strings.to_string(rm_sb) do rom_kl_j_ok += 1
		}
	}

	// Romaji on eval/kana_symbols.tsv (200 rows):
	rom_ks_j_tot, rom_ks_j_ok, rom_ks_e_tot, rom_ks_e_ok, rom_ks_p_tot, rom_ks_p_ok, rom_ks_q_tot, rom_ks_q_ok := 0, 0, 0, 0, 0, 0, 0, 0
	for row in ks_rows {
		switch row.kind {
		case 'J':
			rom_ks_j_tot += 1
			hiragana_to_romaji(row.reading, &rm_sb)
			rk := strings.to_string(rm_sb)
			s, sw, _, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, rk)
			defer delete(s)
			if !sw && s != rk do rom_ks_j_ok += 1
		case 'Q':
			rom_ks_q_tot += 1
			hiragana_to_romaji(row.reading, &rm_sb)
			rk := strings.to_string(rm_sb)
			s, sw, _, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, rk)
			defer delete(s)
			if !sw && s != rk do rom_ks_q_ok += 1
		case 'E':
			rom_ks_e_tot += 1
			s, _, _, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, row.typed)
			defer delete(s)
			if s == row.typed do rom_ks_e_ok += 1
		case 'P':
			rom_ks_p_tot += 1
			pair_row_to_romaji_keys(row.reading, row.typed, &rm_sb)
			s, _, _, _ := drive_romaji_app_row(st, ctrl, entry, id, row.left, row.right, strings.to_string(rm_sb))
			defer delete(s)
			if romaji_pair_surface_matches(s, row.japanese) {
				rom_ks_p_ok += 1
			}
		}
	}

	kana_667_chg_pct := 100.0 * f64(kana_667_changed) / f64(max(kana_667_tot, 1))
	rom_667_chg_pct := 100.0 * f64(rom_667_changed) / f64(max(rom_667_tot, 1))
	ks_jq_pct := 100.0 * f64(j_ok + q_ok) / f64(max(j_tot + q_tot, 1))
	ks_list_jp_ctx_pct := 100.0 * f64(list_jp_ctx_ok) / f64(max(list_jp_ctx_tot, 1))
	std_ctx_list_jp_pct := 100.0 * f64(kana_ctx_list_jp_first) / f64(max(kana_ctx_list_tot, 1))

	gate_kana_chg := kana_667_chg_pct <= 0.5
	gate_kana_list := ks_list_jp_ctx_pct >= 95.0 && std_ctx_list_jp_pct >= 95.0
	gate_rom_chg := rom_667_chg_pct <= 0.5
	gate_rom_acc := rom_mozc_new_hits >= rom_mozc_base_hits && rom_ctx_new_hits >= rom_ctx_base_hits && rom_long_new_hits >= rom_long_base_hits && rom_typ_new_hits >= rom_typ_base_hits
	gate_ks_jp := ks_jq_pct >= 97.0
	all_ok := gate_kana_chg && gate_kana_list && gate_rom_chg && gate_rom_acc && gate_ks_jp

	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)
		fmt.sbprintln(&jb, "{")
		fmt.sbprintf(&jb, "  \"kana_symbols_kana\": {{\"J\": {{\"ok\": %d, \"total\": %d, \"ctx\": \"%d/%d\", \"no_ctx\": \"%d/%d\"}}, \"Q\": {{\"ok\": %d, \"total\": %d, \"ctx\": \"%d/%d\", \"no_ctx\": \"%d/%d\"}}, \"E\": {{\"ok\": %d, \"total\": %d, \"ctx\": \"%d/%d\", \"no_ctx\": \"%d/%d\"}}, \"P\": {{\"ok\": %d, \"total\": %d, \"ctx\": \"%d/%d\", \"no_ctx\": \"%d/%d\", \"list_first\": %d, \"list_offered\": %d}}, \"list_jp_ctx\": {{\"ok\": %d, \"total\": %d, \"pct\": %.2f}}, \"list_e_first\": \"%d/%d\", \"p50_ms\": %.2f, \"p95_ms\": %.2f}},\n",
			j_ok, j_tot, j_ctx_ok, j_ctx_tot, j_no_ok, j_no_tot,
			q_ok, q_tot, q_ctx_ok, q_ctx_tot, q_no_ok, q_no_tot,
			e_ok, e_tot, e_ctx_ok, e_ctx_tot, e_no_ok, e_no_tot,
			p_ok, p_tot, p_ctx_ok, p_ctx_tot, p_no_ok, p_no_tot, list_p_first, list_p_offered,
			list_jp_ctx_ok, list_jp_ctx_tot, ks_list_jp_ctx_pct, list_e_first, list_e_tot, ks_p50, ks_p95)
		fmt.sbprintf(&jb, "  \"kana_667\": {{\"changed\": %d, \"total\": %d, \"changed_pct\": %.3f, \"sw_ascii\": %d, \"sw_pair\": %d, \"ctx_list_jp_first\": %d, \"ctx_list_total\": %d, \"ctx_list_jp_pct\": %.2f}},\n",
			kana_667_changed, kana_667_tot, kana_667_chg_pct, kana_667_sw_en, kana_667_sw_pair, kana_ctx_list_jp_first, kana_ctx_list_tot, std_ctx_list_jp_pct)
		fmt.sbprintf(&jb, "  \"romaji_667\": {{\"changed\": %d, \"total\": %d, \"changed_pct\": %.3f, \"mozc\": \"%d/%d vs %d/%d\", \"context\": \"%d/%d vs %d/%d\", \"long\": \"%d/%d vs %d/%d\", \"typing\": \"%d/%d vs %d/%d\"}},\n",
			rom_667_changed, rom_667_tot, rom_667_chg_pct,
			rom_mozc_new_hits, len(mozc_rows), rom_mozc_base_hits, len(mozc_rows),
			rom_ctx_new_hits, len(ctx_rows), rom_ctx_base_hits, len(ctx_rows),
			rom_long_new_hits, len(long_rows), rom_long_base_hits, len(long_rows),
			rom_typ_new_hits, len(typing_rows), rom_typ_base_hits, len(typing_rows))
		fmt.sbprintf(&jb, "  \"romaji_kana_letters\": {{\"J\": \"%d/%d\", \"E\": \"%d/%d\"}},\n", rom_kl_j_ok, rom_kl_j_tot, rom_kl_e_ok, rom_kl_e_tot)
		fmt.sbprintf(&jb, "  \"romaji_kana_symbols\": {{\"J\": \"%d/%d\", \"Q\": \"%d/%d\", \"E\": \"%d/%d\", \"P\": \"%d/%d\"}},\n", rom_ks_j_ok, rom_ks_j_tot, rom_ks_q_ok, rom_ks_q_tot, rom_ks_e_ok, rom_ks_e_tot, rom_ks_p_ok, rom_ks_p_tot)
		fmt.sbprintln(&jb, "  \"differences\": [")
		for d, di in diffs {
			comma := "," if di + 1 < len(diffs) else ""
			fmt.sbprintf(&jb, "    {{\"mode\": \"%s\", \"dataset\": \"%s\", \"row\": %d, \"kind\": \"%s\"}}%s\n", d.mode, d.dataset, d.row_num, d.kind, comma)
		}
		fmt.sbprintln(&jb, "  ],")
		fmt.sbprintf(&jb, "  \"gates\": {{\"kana_667_chg_le_0_5\": %v, \"kana_list_jp_ge_95\": %v, \"romaji_667_chg_le_0_5\": %v, \"romaji_no_acc_drop\": %v, \"ks_jp_ge_97\": %v, \"all_passed\": %v}}\n",
			gate_kana_chg, gate_kana_list, gate_rom_chg, gate_rom_acc, gate_ks_jp, all_ok)
		fmt.sbprintln(&jb, "}")
		_ = os.write_entire_file(out_path, transmute([]u8)strings.to_string(jb))
	}

	fmt.printf("eval:kana_symbols %s (genmai-90M, real controller+worker):\n", "PASS" if all_ok else "FAIL")
	fmt.printf("  Kana kana_symbols.tsv: J=%d/%d [ctx=%d/%d no=%d/%d] Q=%d/%d [ctx=%d/%d no=%d/%d] E=%d/%d [ctx=%d/%d no=%d/%d] P=%d/%d [ctx=%d/%d no=%d/%d, list_first=%d list_off=%d] list_jp_ctx=%d/%d (%.2f%%) list_e_first=%d/%d p50=%.2fms p95=%.2fms\n",
		j_ok, j_tot, j_ctx_ok, j_ctx_tot, j_no_ok, j_no_tot,
		q_ok, q_tot, q_ctx_ok, q_ctx_tot, q_no_ok, q_no_tot,
		e_ok, e_tot, e_ctx_ok, e_ctx_tot, e_no_ok, e_no_tot,
		p_ok, p_tot, p_ctx_ok, p_ctx_tot, p_no_ok, p_no_tot, list_p_first, list_p_offered,
		list_jp_ctx_ok, list_jp_ctx_tot, ks_list_jp_ctx_pct, list_e_first, list_e_tot, ks_p50, ks_p95)
	fmt.printf("  Kana 667 JP rows (full US latin): changed=%d/%d (%.3f%%, sw_ascii=%d, sw_pair=%d); ctx list jp_first=%d/%d (%.2f%%)\n",
		kana_667_changed, kana_667_tot, kana_667_chg_pct, kana_667_sw_en, kana_667_sw_pair, kana_ctx_list_jp_first, kana_ctx_list_tot, std_ctx_list_jp_pct)
	fmt.printf("  Romaji 667 JP rows: changed=%d/%d (%.3f%%) acc: mozc=%d->%d/%d ctx=%d->%d/%d long=%d->%d/%d typing=%d->%d/%d\n",
		rom_667_changed, rom_667_tot, rom_667_chg_pct,
		rom_mozc_base_hits, rom_mozc_new_hits, len(mozc_rows),
		rom_ctx_base_hits, rom_ctx_new_hits, len(ctx_rows),
		rom_long_base_hits, rom_long_new_hits, len(long_rows),
		rom_typ_base_hits, rom_typ_new_hits, len(typing_rows))
	fmt.printf("  Romaji kana_letters.tsv: J=%d/%d E=%d/%d | Romaji kana_symbols.tsv: J=%d/%d Q=%d/%d E=%d/%d P=%d/%d\n",
		rom_kl_j_ok, rom_kl_j_tot, rom_kl_e_ok, rom_kl_e_tot,
		rom_ks_j_ok, rom_ks_j_tot, rom_ks_q_ok, rom_ks_q_tot, rom_ks_e_ok, rom_ks_e_tot, rom_ks_p_ok, rom_ks_p_tot)
	for d in diffs {
		fmt.printf("    diff: mode=%s dataset=%s row=%d kind=%s\n", d.mode, d.dataset, d.row_num, d.kind)
	}
	return all_ok
}

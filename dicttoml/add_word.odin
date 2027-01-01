package dicttoml

// Adds one word to the text of `dictionary.toml`. Comments, order and spelling of everything
// else stay: one piece of text is inserted, and the result is read again. Unless it holds
// exactly the old words and the new one, nothing is returned.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "konbu:engine"
import toml "../vendor/odin-toml"

Add_Result :: enum u8 {
	Added,
	Already_There,
	Invalid_Input,  // the reading is empty, too long or has control characters
	Invalid_Phrase, // the same for the word
	Full,           // more words or bytes than Konbu reads
	Cannot_Edit,    // written in a form this procedure does not change, or broken
	Out_Of_Memory,
}

// `text` is not changed. On `.Added` the caller owns `out`.
add_word :: proc(
	text: string, input, phrase: string, allocator := context.allocator,
) -> (out: string, res: Add_Result) {
	if !word_ok(input, "x", allocator) {
		return "", .Invalid_Input
	}
	if !word_ok("x", phrase, allocator) {
		return "", .Invalid_Phrase
	}

	doc, _ := toml.parse(transmute([]u8)text, toml.Options{recover = true, max_errors = MAX_ERRORS}, allocator)
	defer toml.destroy(&doc)

	words, has_words := toml.lookup(toml.root(&doc), WORDS)
	count := 0
	same: toml.Value
	has_same := false
	last_at, last_end := -1, -1
	if has_words {
		if toml.kind(words) != .Table {
			return "", .Cannot_Edit
		}
		it := toml.iterate(words)
		for item in toml.next(&it) {
			if item.key == input {
				same, has_same = item.value, true
			}
			if at := toml.value_offset(item.value); at > last_at && toml.kind(item.value) != .Table {
				last_at = at
				last_end = value_end(text, item.value)
			}
			#partial switch toml.kind(item.value) {
			case .String: count += 1
			case .Array:  count += toml.length(item.value)
			}
		}
	}

	sb, serr := strings.builder_make(allocator)
	if serr != nil {
		return "", .Out_Of_Memory
	}
	done := false
	defer if !done {
		strings.builder_destroy(&sb)
	}
	eol := "\r\n" if strings.contains(text, "\r\n") else "\n"

	if has_same {
		at := toml.value_offset(same)
		#partial switch toml.kind(same) {
		case .String:
			if toml.get_string(same) == phrase {
				return "", .Already_There
			}
			end := value_end(text, same)
			if end < 0 {
				return "", .Cannot_Edit
			}
			strings.write_string(&sb, text[:at])
			strings.write_string(&sb, "[")
			strings.write_string(&sb, text[at:end])
			strings.write_string(&sb, ", ")
			write_toml_string(&sb, phrase)
			strings.write_string(&sb, "]")
			strings.write_string(&sb, text[end:])
		case .Array:
			pos := at + 1 // after `[`
			sep := ""
			phrases := toml.iterate(same)
			for p in toml.next(&phrases) {
				if toml.kind(p.value) != .String {
					return "", .Cannot_Edit
				}
				if toml.get_string(p.value) == phrase {
					return "", .Already_There
				}
				pos = value_end(text, p.value)
				sep = ", "
			}
			if pos < 0 {
				return "", .Cannot_Edit
			}
			strings.write_string(&sb, text[:pos])
			strings.write_string(&sb, sep)
			write_toml_string(&sb, phrase)
			strings.write_string(&sb, text[pos:])
		case:
			return "", .Cannot_Edit
		}
	} else {
		pos := len(text)
		header := false
		if last_at >= 0 {
			if last_end < 0 {
				return "", .Cannot_Edit
			}
			pos = next_line(text, last_end)
		} else if has_words {
			pos = next_line(text, toml.key_offset(words))
		} else {
			header = true
		}
		strings.write_string(&sb, text[:pos])
		if pos > 0 && text[pos - 1] != '\n' {
			strings.write_string(&sb, eol)
		}
		if header {
			if len(strings.trim_space(text)) > 0 {
				strings.write_string(&sb, eol)
			}
			strings.write_string(&sb, "[" + WORDS + "]")
			strings.write_string(&sb, eol)
		}
		write_toml_string(&sb, input)
		strings.write_string(&sb, " = ")
		write_toml_string(&sb, phrase)
		strings.write_string(&sb, eol)
		strings.write_string(&sb, text[pos:])
	}

	out = strings.to_string(sb)
	if count >= engine.USER_DICT_MAX_ENTRIES || len(out) > engine.USER_DICT_FILE_MAX_BYTES {
		return "", .Full
	}
	if same_plus_one, err := only_adds(text, out, input, phrase, allocator); err != .None {
		return "", .Out_Of_Memory
	} else if !same_plus_one {
		return "", .Cannot_Edit
	}
	done = true
	return out, .Added
}

// Konbu itself decides which words it takes.
@(private = "file")
word_ok :: proc(input, phrase: string, allocator: runtime.Allocator) -> bool {
	ud, err := engine.user_dict_build({{input = input, phrase = phrase}}, 1, allocator)
	defer engine.user_dict_destroy(&ud)
	return err == .None && len(ud.entries) == 1
}

// End of a string or of an array of strings, as an offset in `text`; of any other value its
// start, which is on its last line. -1: not found.
@(private = "file")
value_end :: proc(text: string, v: toml.Value) -> int {
	at := toml.value_offset(v)
	#partial switch toml.kind(v) {
	case .String:
		return string_end(text, at)
	case .Array:
		pos := at + 1
		it := toml.iterate(v)
		for item in toml.next(&it) {
			pos = value_end(text, item.value)
			if pos < 0 || (toml.kind(item.value) != .String && toml.kind(item.value) != .Array) {
				return -1
			}
		}
		for pos < len(text) {
			switch text[pos] {
			case ']':
				return pos + 1
			case '#':
				pos = next_line(text, pos)
			case ' ', '\t', '\r', '\n', ',':
				pos += 1
			case:
				return -1
			}
		}
		return -1
	}
	return at
}

@(private = "file")
string_end :: proc(text: string, at: int) -> int {
	rest := text[at:]
	if len(rest) < 2 || (rest[0] != '"' && rest[0] != '\'') {
		return -1
	}
	q := rest[0]
	long := len(rest) >= 6 && rest[1] == q && rest[2] == q
	i := 3 if long else 1
	for i < len(rest) {
		if rest[i] == '\\' && q == '"' {
			i += 2
			continue
		}
		if rest[i] != q {
			i += 1
			continue
		}
		if !long {
			return at + i + 1
		}
		run := i
		for run < len(rest) && rest[run] == q {
			run += 1
		}
		if run - i >= 3 {
			return at + run // up to two quotes before the closing ones belong to the text
		}
		i = run
	}
	return -1
}

@(private = "file")
next_line :: proc(text: string, from: int) -> int {
	if i := strings.index_byte(text[from:], '\n'); i >= 0 {
		return from + i + 1
	}
	return len(text)
}

@(private = "file")
write_toml_string :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i in 0 ..< len(s) {
		switch b := s[i]; b {
		case '"':  strings.write_string(sb, `\"`)
		case '\\': strings.write_string(sb, `\\`)
		case '\n': strings.write_string(sb, `\n`)
		case '\r': strings.write_string(sb, `\r`)
		case '\t': strings.write_string(sb, `\t`)
		case 0 ..< 0x20, 0x7F:
			fmt.sbprintf(sb, `\u%04X`, b)
		case:
			strings.write_byte(sb, b)
		}
	}
	strings.write_byte(sb, '"')
}

// Whether `after` holds the words of `before` in their order, and one more, and no new error.
@(private = "file")
only_adds :: proc(
	before, after, input, phrase: string, allocator: runtime.Allocator,
) -> (ok: bool, err: runtime.Allocator_Error) {
	// `read` decodes escapes in place, so it gets copies.
	a_text := strings.clone(before, allocator) or_return
	defer delete(a_text, allocator)
	b_text := strings.clone(after, allocator) or_return
	defer delete(b_text, allocator)
	a, a_errors, a_unknown := read(transmute([]u8)a_text, allocator) or_return
	defer delete(a, allocator)
	defer delete(a_errors, allocator)
	b, b_errors, b_unknown := read(transmute([]u8)b_text, allocator) or_return
	defer delete(b, allocator)
	defer delete(b_errors, allocator)

	if len(b) != len(a) + 1 || len(b_errors) != len(a_errors) || a_unknown != b_unknown {
		return false, .None
	}
	i := 0
	found := false
	for e in b {
		if i < len(a) && e.input == a[i].input && e.phrase == a[i].phrase {
			i += 1
		} else if !found && e.input == input && e.phrase == phrase {
			found = true
		} else {
			return false, .None
		}
	}
	return found && i == len(a), .None
}

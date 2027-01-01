// Reads `dictionary.toml` with the odin-toml library and hands its entries to the engine.
// This is the only Konbu package that knows TOML.
package dicttoml

import "base:runtime"
import "konbu:engine"
import toml "../vendor/odin-toml"

WORDS :: "words"
// The most broken statements odin-toml records before it stops reading.
MAX_ERRORS :: 10000

@(private)
Walk :: struct {
	doc:         ^toml.Document,
	locator:     toml.Locator,
	entries:     []engine.User_Dict_File_Entry, // nil while counting
	offsets:     []Offsets,
	errors:      []engine.User_Dict_File_Error, // nil while counting
	entry_count: int,
	error_count: int,
	unknown:     bool,
}

// Where the quotes of an entry start in the file.
@(private)
Offsets :: struct {
	input:  int,
	phrase: int,
}

// Implements `engine.User_Dict_TOML_Reader`. A bad entry is skipped and reported by its line.
// The returned texts are slices of `bytes`: a text with escapes is written decoded over its
// own raw form, which is never shorter.
read :: proc(
	bytes: []u8,
	allocator: runtime.Allocator,
) -> (
	entries: []engine.User_Dict_File_Entry,
	errors: []engine.User_Dict_File_Error,
	unknown_ignored: bool,
	alloc_err: runtime.Allocator_Error,
) {
	doc, toml_errors := toml.parse(
		bytes,
		toml.Options{recover = true, max_errors = MAX_ERRORS},
		allocator,
	)
	defer toml.destroy(&doc)
	for e in toml_errors {
		if e.kind == .Out_Of_Memory {
			return nil, nil, false, .Out_Of_Memory
		}
	}

	count := Walk{doc = &doc}
	walk_root(&count)

	offsets, offsets_err := make([]Offsets, count.entry_count, allocator)
	if offsets_err != .None {
		return nil, nil, false, offsets_err
	}
	defer delete(offsets, allocator)
	entries, alloc_err = make([]engine.User_Dict_File_Entry, count.entry_count, allocator)
	if alloc_err != .None {
		return nil, nil, false, alloc_err
	}
	errors, alloc_err = make([]engine.User_Dict_File_Error, count.error_count + len(toml_errors), allocator)
	if alloc_err != .None {
		delete(entries, allocator)
		return nil, nil, false, alloc_err
	}

	for e, i in toml_errors {
		errors[i].line = e.line
	}
	fill := Walk{doc = &doc, entries = entries, offsets = offsets, errors = errors[len(toml_errors):]}
	walk_root(&fill)

	// Only after the walk: lines are counted in the unchanged text.
	for &e, i in entries {
		e.input = keep_in_file(bytes, offsets[i].input, e.input)
		e.phrase = keep_in_file(bytes, offsets[i].phrase, e.phrase)
	}
	return entries, errors, fill.unknown, .None
}

@(private)
walk_root :: proc(w: ^Walk) {
	it := toml.iterate(toml.root(w.doc))
	for item in toml.next(&it) {
		if item.key != WORDS {
			w.unknown = true
		} else if toml.kind(item.value) != .Table {
			add_error(w, toml.key_offset(item.value))
		} else {
			walk_words(w, item.value)
		}
	}
}

@(private)
walk_words :: proc(w: ^Walk, words: toml.Value) {
	it := toml.iterate(words)
	for item in toml.next(&it) {
		key_at := toml.key_offset(item.value)
		#partial switch toml.kind(item.value) {
		case .String:
			add_entry(w, item.key, key_at, item.value)
		case .Array:
			phrases := toml.iterate(item.value)
			for phrase in toml.next(&phrases) {
				if toml.kind(phrase.value) == .String {
					add_entry(w, item.key, key_at, phrase.value)
				} else {
					add_error(w, toml.value_offset(phrase.value))
				}
			}
		case .Table:
			w.unknown = true
		case:
			add_error(w, key_at)
		}
	}
}

@(private)
add_entry :: proc(w: ^Walk, input: string, input_at: int, value: toml.Value) {
	if w.entries != nil {
		at := toml.value_offset(value)
		w.entries[w.entry_count] = {
			input  = input,
			phrase = toml.get_string(value),
			line   = toml.locate(&w.locator, w.doc, at).line,
		}
		w.offsets[w.entry_count] = {input = input_at, phrase = at}
	}
	w.entry_count += 1
}

@(private)
add_error :: proc(w: ^Walk, at: int) {
	if w.errors != nil {
		w.errors[w.error_count].line = toml.locate(&w.locator, w.doc, at).line
	}
	w.error_count += 1
}

@(private)
keep_in_file :: proc(bytes: []u8, quote_at: int, text: string) -> string {
	if len(text) == 0 {
		return ""
	}
	start := uintptr(raw_data(bytes))
	p := uintptr(raw_data(text))
	if p >= start && p + uintptr(len(text)) <= start + uintptr(len(bytes)) {
		return text
	}
	// Only texts with escapes live outside the file, and those are always quoted.
	room := bytes[quote_at + 1:][:len(text)]
	copy(room, text)
	return string(room)
}

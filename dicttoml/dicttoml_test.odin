#+test
package dicttoml

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "konbu:engine"

@(private = "file")
Want :: struct {
	input, phrase: string,
	line:          int,
}

@(private = "file")
check :: proc(t: ^testing.T, text: string, want: []Want, lines: []int, unknown := false, loc := #caller_location) {
	bytes := transmute([]u8)strings.clone(text)
	defer delete(bytes)
	entries, errors, got_unknown, err := read(bytes, context.allocator)
	defer delete(entries)
	defer delete(errors)
	testing.expect_value(t, err, runtime.Allocator_Error.None, loc)
	testing.expect_value(t, got_unknown, unknown, loc)
	if testing.expect_value(t, len(entries), len(want), loc) {
		for e, i in entries {
			testing.expect_value(t, e.input, want[i].input, loc)
			testing.expect_value(t, e.phrase, want[i].phrase, loc)
			testing.expect_value(t, e.line, want[i].line, loc)
			for s in ([2]string{e.input, e.phrase}) {
				if len(s) == 0 do continue
				from := uintptr(raw_data(s)) - uintptr(raw_data(bytes))
				testing.expect(t, int(from) + len(s) <= len(bytes), "text inside the file", loc = loc)
			}
		}
	}
	if testing.expect_value(t, len(errors), len(lines), loc) {
		for e, i in errors {
			testing.expect_value(t, e.line, lines[i], loc)
		}
	}
}

@(test)
test_strings_and_arrays :: proc(t: ^testing.T) {
	check(t, "", nil, nil)
	check(t, "# note\n[words]\n", nil, nil)
	check(t,
		"[words]\n\"よろ\" = \"よろしくお願いいたします。\"\n'じゅうしょ' = [\n  \"東京都\",\n  '大阪府', # two\n]\nkb = \"Konbu\"\n",
		{{"よろ", "よろしくお願いいたします。", 2}, {"じゅうしょ", "東京都", 4}, {"じゅうしょ", "大阪府", 5}, {"kb", "Konbu", 7}},
		nil)
	check(t, "\uFEFFwords.a = \"b\"\r\nwords.c = \"d\"\r\n", {{"a", "b", 1}, {"c", "d", 2}}, nil)
	check(t, "words = { a = \"b\", c = [\"d\", \"e\"] }", {{"a", "b", 1}, {"c", "d", 1}, {"c", "e", 1}}, nil)
}

@(test)
test_escapes_stay_in_the_file :: proc(t: ^testing.T) {
	check(t,
		"[words]\n\"\\u3042\\\"\" = [\"a\\nb\\nc\", \"\\U0001F600\", 'raw\\n']\n\"\\x41\" = \"\"\"\n one \\\n   two\\t\n\"\"\"\nlast = \"end\"\nbad = 1\n",
		{{"あ\"", "a\nb\nc", 2}, {"あ\"", "😀", 2}, {"あ\"", "raw\\n", 2}, {"A", " one two\t\n", 3}, {"last", "end", 7}},
		{8})
}

@(test)
test_bad_entries_are_skipped_by_line :: proc(t: ^testing.T) {
	check(t, "[words]\na = \"1\"\nb = \"open\nc = 3\nd = [\"4\", 5]\na = \"6\"\ne = \"7\"\n",
		{{"a", "1", 2}, {"d", "4", 5}, {"e", "7", 7}}, {3, 6, 4, 5})
	check(t, "words = 3\n", nil, {1})
	check(t, "\n[[words]]\na = \"1\"\n", nil, {2})
}

@(test)
test_unknown_parts_are_ignored :: proc(t: ^testing.T) {
	check(t, "title = \"x\"\n[words]\na = \"1\"\n[words.more]\nb = \"2\"\n[other]\nc = 3\n", {{"a", "1", 3}}, nil, true)
}

// Every failing allocation is reported, nothing leaks and nothing is freed twice.
@(test)
test_allocation_failures :: proc(t: ^testing.T) {
	Failing :: struct {
		backing: runtime.Allocator,
		left:    int,
	}
	fail :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
		f := (^Failing)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			if f.left == 0 do return nil, .Out_Of_Memory
			f.left -= 1
		}
		return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
	}
	text := "[words]\n\"\\u3042\" = [\"a\\nb\", \"c\"]\nbad\nx = 1\n"
	finished := false
	for n in 0 ..< 64 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Failing{mem.tracking_allocator(&track), n}
		bytes := transmute([]u8)strings.clone(text)
		defer delete(bytes)
		a := runtime.Allocator{fail, &f}
		entries, errors, _, err := read(bytes, a)
		if err == .None {
			testing.expect_value(t, len(entries), 2)
			testing.expect_value(t, len(errors), 2)
			finished = true
		} else {
			testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
		}
		delete(entries, a)
		delete(errors, a)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		if finished do break
	}
	testing.expect(t, finished)
}

// The real loader with the real reader, as the app uses them.
@(test)
test_loader_uses_the_file :: proc(t: ^testing.T) {
	reader: engine.User_Dict_TOML_Reader = read
	testing.expect(t, reader != nil)
	bytes := transmute([]u8)strings.clone("[words]\n\"ヨロ\" = \"よろ\\nしく\"\nkb = \"Konbu\"\n")
	entries, errors, _, err := reader(bytes, context.allocator)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer delete(entries)
	defer delete(errors)
	dict, line, count, build_err := engine.user_dict_build_combined(bytes, entries, nil)
	testing.expect_value(t, build_err, runtime.Allocator_Error.None)
	defer engine.user_dict_destroy(&dict)
	testing.expect_value(t, line, 0)
	testing.expect_value(t, count, 0)
	testing.expect_value(t, dict.file_entry_count, 2)
	for e in dict.entries {
		testing.expect(t, !e.phrase_owned, "phrase is not copied")
	}
}

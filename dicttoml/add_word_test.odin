#+test
package dicttoml

import "core:fmt"
import "core:strings"
import "core:testing"
import "konbu:engine"

@(test)
test_add_word_keeps_the_rest_of_the_file :: proc(t: ^testing.T) {
	Case :: struct {
		name, before, input, phrase, after: string,
		res: Add_Result,
	}
	cases := [?]Case{
		{"no file", "", "よろ", "よろしく", "[words]\n\"よろ\" = \"よろしく\"\n", .Added},
		{"only a comment", "# memo", "a", "b", "# memo\n\n[words]\n\"a\" = \"b\"\n", .Added},
		{"empty table", "[words]\n", "a", "b", "[words]\n\"a\" = \"b\"\n", .Added},
		{"empty table without line end", "[words] # mine", "a", "b", "[words] # mine\n\"a\" = \"b\"\n", .Added},
		{"after the last word", "[words]\n\"x\" = \"y\" # why\n\n# end\n[other]\nk = 1\n", "a", "b", "[words]\n\"x\" = \"y\" # why\n\"a\" = \"b\"\n\n# end\n[other]\nk = 1\n", .Added},
		{"no line end", "[words]\nx = 'y'", "a", "b", "[words]\nx = 'y'\n\"a\" = \"b\"\n", .Added},
		{"windows line ends", "[words]\r\nx = 'y'\r\n", "a", "b", "[words]\r\nx = 'y'\r\n\"a\" = \"b\"\r\n", .Added},
		{"after a long array", "[words]\nx = [\n  'y', # ]\n]\nz = 'z'\n", "a", "b", "[words]\nx = [\n  'y', # ]\n]\nz = 'z'\n\"a\" = \"b\"\n", .Added},
		{"last is a long array", "[words]\nx = [\n  'y', # ]\n]\n", "a", "b", "[words]\nx = [\n  'y', # ]\n]\n\"a\" = \"b\"\n", .Added},
		{"last is a long string", "[words]\nx = \"\"\"\n[y]\n\\\"\"\"\"\"\n", "a", "b", "[words]\nx = \"\"\"\n[y]\n\\\"\"\"\"\"\n\"a\" = \"b\"\n", .Added},
		{"second word of a reading", "[words]\na = 'x' # c\n", "a", "b", "[words]\na = ['x', \"b\"] # c\n", .Added},
		{"third word", "[words]\na = ['x', \"]\"]\n", "a", "b", "[words]\na = ['x', \"]\", \"b\"]\n", .Added},
		{"comma at the end", "[words]\na = [\n 'x', # c\n]\n", "a", "b", "[words]\na = [\n 'x', \"b\", # c\n]\n", .Added},
		{"empty array", "[words]\na = []\n", "a", "b", "[words]\na = [\"b\"]\n", .Added},
		{"escapes", "[words]\n", `a"\`, "b\n\"\\", "[words]\n\"a\\\"\\\\\" = \"b\\n\\\"\\\\\"\n", .Added},
		{"a broken line stays", "[words]\nよろ = 'x'\ny = 'z'\n", "a", "b", "[words]\nよろ = 'x'\ny = 'z'\n\"a\" = \"b\"\n", .Added},
		{"there already", "[words]\na = 'b'\n", "a", "b", "", .Already_There},
		{"there already, escaped", "[words]\na = ['x', \"\\u0062\"]\n", "a", "b", "", .Already_There},
		{"inline table", "words = { x = 'y' }\n", "a", "b", "", .Cannot_Edit},
		{"dotted keys", "words.x = 'y'\n", "a", "b", "", .Cannot_Edit},
		{"words is no table", "words = 1\n", "a", "b", "", .Cannot_Edit},
		{"a number", "[words]\na = 1\n", "a", "b", "", .Cannot_Edit},
		{"no reading", "", "", "b", "", .Invalid_Input},
		{"line break in the reading", "", "a\nb", "b", "", .Invalid_Input},
		{"no word", "", "a", "", "", .Invalid_Phrase},
		{"control character", "", "a", "\x01", "", .Invalid_Phrase},
	}
	for c in cases {
		out, res := add_word(c.before, c.input, c.phrase)
		defer delete(out)
		testing.expectf(t, res == c.res, "%s: got %v, want %v", c.name, res, c.res)
		testing.expectf(t, out == c.after, "%s: got %q, want %q", c.name, out, c.after)
	}
}

@(test)
test_add_word_stops_at_the_limit_of_konbu :: proc(t: ^testing.T) {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	strings.write_string(&sb, "[words]\n")
	for i in 0 ..< engine.USER_DICT_MAX_ENTRIES - 1 {
		fmt.sbprintf(&sb, "k%d = 'v'\n", i)
	}
	last, res := add_word(strings.to_string(sb), "a", "b")
	defer delete(last)
	testing.expect_value(t, res, Add_Result.Added)
	_, res = add_word(last, "a", "c")
	testing.expect_value(t, res, Add_Result.Full)
}

#+test
package main

import "core:testing"

@(test)
test_is_test_file :: proc(t: ^testing.T) {
	testing.expect(t, is_test_file("foo_test.odin", "package foo\n"))
	testing.expect(t, is_test_file("foo.odin", "#+test\npackage foo\n"))
	testing.expect(t, is_test_file("foo.odin", "#+build darwin\n#+test\npackage foo\n"))
	testing.expect(t, !is_test_file("foo.odin", "package foo\n// #+test\n"))
}

@(test)
test_apply_inserts :: proc(t: ^testing.T) {
	src := "if a < b { x = 1 }"
	inserts := []Text_Insert{
		{offset = 3, order = 2, text = "__cov.cond(0, "},
		{offset = 8, order = 1, text = ")"},
		{offset = 10, order = 0, text = " __cov.hit(2);"},
	}
	got := apply_inserts(src, inserts)
	defer delete(got)
	testing.expect_value(t, got, "if __cov.cond(0, a < b) { __cov.hit(2); x = 1 }")
}

@(test)
test_count_code_lines :: proc(t: ^testing.T) {
	src := "// header\n\npackage x\n  // indented\nfoo :: proc() {\n}\n"
	testing.expect_value(t, count_code_lines(src), 3)
}

#+test
#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "konbu:dicttoml"

@(private = "file")
file_is :: proc(t: ^testing.T, path, want: string, loc := #caller_location) {
	got, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, err == nil, loc = loc)
	testing.expect_value(t, string(got), want, loc)
}

@(private = "file")
Adder :: struct {
	path:   string,
	id:     int,
	failed: int,
}

@(private = "file")
ADDS :: 8

@(test)
test_dict_file_add :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "konbu-dict-*", context.temp_allocator)
	testing.expect(t, derr == nil)
	defer os.remove_all(dir)
	join :: proc(parts: ..string) -> string {
		p, _ := filepath.join(parts, context.temp_allocator)
		return p
	}

	// The directory and the file are made.
	path := join(dir, "a", "dictionary.toml")
	save, res := dict_file_add(path, "よろ", "よろしく")
	testing.expect_value(t, save, Dict_Save.Saved)
	file_is(t, path, "[words]\n\"よろ\" = \"よろしく\"\n")
	save, res = dict_file_add(path, "よろ", "よろしく")
	testing.expect_value(t, save, Dict_Save.Not_Changed)
	testing.expect_value(t, res, dicttoml.Add_Result.Already_There)

	// A link stays a link; its file keeps the mode.
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	testing.expect(t, posix.chmod(cpath, {.IRUSR, .IWUSR}) == .OK)
	link := join(dir, "link.toml")
	clink := strings.clone_to_cstring(link, context.temp_allocator)
	testing.expect(t, posix.symlink(cpath, clink) == .OK)
	save, _ = dict_file_add(link, "a", "b")
	testing.expect_value(t, save, Dict_Save.Saved)
	file_is(t, path, "[words]\n\"よろ\" = \"よろしく\"\n\"a\" = \"b\"\n")
	st: posix.stat_t
	testing.expect(t, posix.lstat(clink, &st) == .OK && posix.S_ISLNK(st.st_mode))
	testing.expect(t, posix.stat(cpath, &st) == .OK)
	testing.expect_value(t, st.st_mode & {.IRUSR, .IWUSR, .IRGRP, .IROTH}, posix.mode_t{.IRUSR, .IWUSR})

	// Neither a directory nor a link to nothing is replaced.
	save, _ = dict_file_add(dir, "a", "b")
	testing.expect_value(t, save, Dict_Save.Unreadable)
	lost := join(dir, "lost.toml")
	testing.expect(t, posix.symlink("/nonexistent/konbu", strings.clone_to_cstring(lost, context.temp_allocator)) == .OK)
	save, _ = dict_file_add(lost, "a", "b")
	testing.expect_value(t, save, Dict_Save.Unreadable)

	// Konbu reads only UTF-8, so a word in such a file would never be used.
	sjis := join(dir, "sjis.toml")
	sjis_text := "# \x93\xfa\n[words]\n"
	testing.expect(t, os.write_entire_file(sjis, transmute([]u8)sjis_text) == nil)
	save, _ = dict_file_add(sjis, "a", "b")
	testing.expect_value(t, save, Dict_Save.Unreadable)
	file_is(t, sjis, sjis_text)

	// Words added at the same time all arrive.
	many := join(dir, "many", "dictionary.toml")
	adders: [8]Adder
	threads: [8]^thread.Thread
	for &a, i in adders {
		a = {path = many, id = i}
		// lifetime: joined below, before `adders` and the directory go away.
		th := thread.create_and_start_with_poly_data(&a, proc(a: ^Adder) {
			for n in 0 ..< ADDS {
				word := fmt.aprintf("w%d-%d", a.id, n)
				save, _ := dict_file_add(a.path, "x", word, 30 * time.Second)
				a.failed += int(save != .Saved)
				delete(word)
			}
		})
		if th == nil {
			testing.fail_now(t, "no thread")
		}
		threads[i] = th
	}
	for th, i in threads {
		thread.destroy(th)
		testing.expect_value(t, adders[i].failed, 0)
	}
	text, _ := os.read_entire_file(many, context.temp_allocator)
	for i in 0 ..< len(adders) {
		for n in 0 ..< ADDS {
			word := fmt.tprintf("\"w%d-%d\"", i, n)
			testing.expectf(t, strings.contains(string(text), word), "%s is missing", word)
		}
	}

	// A lock that stays taken: no endless wait, nothing written.
	lock_fd := posix.open(strings.clone_to_cstring(join(dir, "a"), context.temp_allocator), {.CLOEXEC})
	testing.expect(t, lock_fd >= 0 && flock(lock_fd, 2) == 0)
	save, _ = dict_file_add(path, "c", "d", 50 * time.Millisecond)
	testing.expect_value(t, save, Dict_Save.Locked)
	_ = posix.close(lock_fd)
	file_is(t, path, "[words]\n\"よろ\" = \"よろしく\"\n\"a\" = \"b\"\n")
	free_all(context.temp_allocator)
}

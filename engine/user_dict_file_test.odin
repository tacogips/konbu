#+test
package engine

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"

// Tiny line-based test fixture reader matching `User_Dict_TOML_Reader` (NOT a TOML parser —
// just interprets synthetic `input=phrase` test fixtures and `BAD` / `UNKNOWN` markers so every
// rule of TASK.md Section 2b is tested against the exact plug-in boundary).
@(private = "file")
test_fixture_toml_reader :: proc(
	bytes: []u8,
	allocator: runtime.Allocator,
) -> (
	entries: []User_Dict_File_Entry,
	errors: []User_Dict_File_Error,
	unknown_ignored: bool,
	alloc_err: runtime.Allocator_Error,
) {
	ent_dyn, e1 := make([dynamic]User_Dict_File_Entry, 0, 8, allocator)
	if e1 != .None {
		return nil, nil, false, e1
	}
	err_dyn, e2 := make([dynamic]User_Dict_File_Error, 0, 4, allocator)
	if e2 != .None {
		delete(ent_dyn)
		return nil, nil, false, e2
	}
	s := string(bytes)
	line_no := 0
	pos := 0
	for pos <= len(s) {
		end := pos
		for end < len(s) && s[end] != '\n' {
			end += 1
		}
		line := s[pos:end]
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
		line_no += 1
		if len(line) > 0 && line[0] != '#' && line != "[words]" {
			if strings.has_prefix(line, "UNKNOWN") {
				unknown_ignored = true
			} else if strings.has_prefix(line, "BAD") {
				_, _ = append(&err_dyn, User_Dict_File_Error{line = line_no})
			} else if eq := strings.index_byte(line, '='); eq > 0 {
				// Exact zero-copy slices into `bytes`!
				k := line[:eq]
				v := line[eq + 1:]
				_, _ = append(&ent_dyn, User_Dict_File_Entry{
					input  = k,
					phrase = v,
					line   = line_no,
				})
			} else {
				_, _ = append(&err_dyn, User_Dict_File_Error{line = line_no})
			}
		}
		if end >= len(s) {
			break
		}
		pos = end + 1
	}
	if len(ent_dyn) > 0 {
		out_e, oe := make([]User_Dict_File_Entry, len(ent_dyn), allocator)
		if oe != .None {
			delete(ent_dyn)
			delete(err_dyn)
			return nil, nil, false, oe
		}
		copy(out_e, ent_dyn[:])
		entries = out_e
	}
	if len(err_dyn) > 0 {
		out_er, oer := make([]User_Dict_File_Error, len(err_dyn), allocator)
		if oer != .None {
			if entries != nil do delete(entries, allocator)
			delete(ent_dyn)
			delete(err_dyn)
			return nil, nil, false, oer
		}
		copy(out_er, err_dyn[:])
		errors = out_er
	}
	delete(ent_dyn)
	delete(err_dyn)
	return entries, errors, unknown_ignored, .None
}

@(private = "file")
make_ud_temp_dir :: proc(t: ^testing.T, tag: string) -> (string, bool) {
	prefix := strings.concatenate({"konbu-ud-", tag, "-*"})
	defer delete(prefix)
	dir, err := os.make_directory_temp("", prefix, context.allocator)
	if err != nil {
		testing.expect(t, false, "make_directory_temp failed")
		return "", false
	}
	return dir, true
}

@(private = "file")
rm_ud_file :: proc(p: string) {
	cb := make([]u8, len(p) + 1)
	defer delete(cb)
	copy(cb, transmute([]u8)p)
	cb[len(p)] = 0
	_ = posix.unlink(cstring(raw_data(cb)))
}

@(private = "file")
rm_ud_dir :: proc(p: string) {
	cb := make([]u8, len(p) + 1)
	defer delete(cb)
	copy(cb, transmute([]u8)p)
	cb[len(p)] = 0
	_ = posix.rmdir(cstring(raw_data(cb)))
}

@(test)
test_user_dict_file_zero_copy_order_dedup_and_no_reader :: proc(t: ^testing.T) {
	dir, ok := make_ud_temp_dir(t, "zc")
	if !ok do return
	defer {
		rm_ud_dir(dir)
		delete(dir)
	}

	fpath, _ := filepath.join({dir, "dictionary.toml"})
	defer delete(fpath)
	defer rm_ud_file(fpath)

	content := "[words]\nよろ=よろしくお願いいたします。\nじゅうしょ=東京都千代田区\nじゅうしょ=大阪府大阪市\n"
	testing.expect(t, os.write_entire_file(fpath, transmute([]u8)content) == nil)

	macos := [?]User_Dict_Input_Entry{
		{"じゅうしょ", "東京都千代田区"}, // duplicate of file -> dropped!
		{"じゅうしょ", "京都府京都市"},     // after both file entries!
		{"おせわ", "お世話になっております。"},
	}

	// 1. Without a reader (`nil`), file counts as absent and only macOS entries load.
	{
		ud, st, _, err := user_dict_load_combined(fpath, nil, macos[:])
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect(t, !st.reader_present)
		testing.expect(t, !st.file_exists)
		testing.expect_value(t, st.file_entries, 0)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.None)
		testing.expect_value(t, ud.file_entry_count, 0)
		testing.expect_value(t, ud.macos_entry_count, 3)
	}

	// 2. With injected reader: zero-copy slices inside `ud.file_buf`, file entries first, no dupes!
	{
		ud, st, _, err := user_dict_load_combined(fpath, test_fixture_toml_reader, macos[:])
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect(t, st.reader_present)
		testing.expect(t, st.file_exists)
		testing.expect_value(t, st.file_entries, 3)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.None)
		testing.expect_value(t, ud.file_entry_count, 3)
		testing.expect_value(t, ud.macos_entry_count, 2)
		testing.expect(t, ud.file_buf != nil)

		// Verify EVERY file entry is zero-copy (points directly into `ud.file_buf`, not individually cloned)!
		bp := uintptr(raw_data(ud.file_buf))
		bend := bp + uintptr(len(ud.file_buf))
		file_seen := 0
		for e in ud.entries {
			if e.source == .File {
				file_seen += 1
				testing.expect(t, !e.input_owned)
				testing.expect(t, !e.phrase_owned)
				ip := uintptr(raw_data(e.input))
				pp := uintptr(raw_data(e.phrase))
				testing.expect(t, ip >= bp && ip + uintptr(len(e.input)) <= bend)
				testing.expect(t, pp >= bp && pp + uintptr(len(e.phrase)) <= bend)
			}
		}
		testing.expect_value(t, file_seen, 3)

		// Verify exact lookup order: file entries first in file order, then macOS, without duplicates!
		hits: [8]^User_Dict_Entry
		n := user_dict_find_exact(&ud, .Kana, "じゅうしょ", hits[:])
		testing.expect_value(t, n, 3)
		testing.expect_value(t, hits[0].phrase, "東京都千代田区")
		testing.expect_value(t, hits[1].phrase, "大阪府大阪市")
		testing.expect_value(t, hits[2].phrase, "京都府京都市")

		// Verify prediction picks file entry first over macOS entry for same input.
		best, _, exact, bok := user_dict_find_best_prediction(&ud, .Kana, "じゅうしょ")
		testing.expect(t, bok && exact)
		testing.expect_value(t, best.phrase, "東京都千代田区")
	}
}

@(test)
test_user_dict_file_errors_symlink_rename_and_bounds :: proc(t: ^testing.T) {
	dir, ok := make_ud_temp_dir(t, "err")
	if !ok do return
	defer {
		rm_ud_dir(dir)
		delete(dir)
	}

	fpath, _ := filepath.join({dir, "dictionary.toml"})
	defer delete(fpath)

	// 1. Line 3 parse error skips ONLY line 3, keeps good entries, note has exact line and NO file text!
	{
		secret := "よろ=秘密フレーズ本文\nBAD SECRET_TOKEN_DO_NOT_LEAK\nおせわ=お世話になっております。\n"
		// Make line 3 the bad line:
		content := "[words]\nよろ=よろしくお願いいたします。\nBAD SECRET_TOKEN_DO_NOT_LEAK\nおせわ=お世話になっております。\n"
		_ = secret
		testing.expect(t, os.write_entire_file(fpath, transmute([]u8)content) == nil)
		defer rm_ud_file(fpath)

		ud, st, _, err := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.Parse_Error)
		testing.expect_value(t, st.error_line, 3)
		testing.expect_value(t, st.file_entries, 2)

		nbuf: [128]u8
		note := format_user_dict_file_note(st, nbuf[:])
		testing.expect_value(t, note, "dictionary.toml: 3行目に誤り")
		testing.expect(t, !strings.contains(note, "SECRET_TOKEN"))

		// Good entries stay usable!
		best, _, _, bok := user_dict_find_best_prediction(&ud, .Kana, "おせわ")
		testing.expect(t, bok)
		testing.expect_value(t, best.phrase, "お世話になっております。")
	}

	// 2. Unknown table/key ignored with note; good entries stay.
	{
		content := "[words]\nUNKNOWN_TABLE\nよろ=よろしくお願いいたします。\n"
		testing.expect(t, os.write_entire_file(fpath, transmute([]u8)content) == nil)
		defer rm_ud_file(fpath)
		ud, st, _, err := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.Unknown_Ignored)
		testing.expect(t, st.unknown_ignored)
		testing.expect_value(t, st.file_entries, 1)
	}

	// 3. Non-UTF-8 file -> note + 0 entries.
	{
		bad_utf8 := [?]u8{0xFF, 0xFE, 0x80, 'a'}
		testing.expect(t, os.write_entire_file(fpath, bad_utf8[:]) == nil)
		defer rm_ud_file(fpath)
		ud, st, _, err := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.Invalid_UTF8)
		testing.expect_value(t, st.file_entries, 0)
	}

	// 4. File > 1 MiB -> note + 0 entries.
	{
		big := make([]u8, USER_DICT_FILE_MAX_BYTES + 16)
		defer delete(big)
		for &b in big { b = 'a' }
		testing.expect(t, os.write_entire_file(fpath, big) == nil)
		defer rm_ud_file(fpath)
		ud, st, _, err := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.Too_Large)
		testing.expect_value(t, st.file_entries, 0)
	}

	// 5. Directory at `dictionary.toml` -> Not_Regular note + 0 entries.
	{
		testing.expect(t, os.make_directory(fpath) == nil)
		defer _ = os.remove(fpath)
		ud, st, _, err := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud)
		testing.expect_value(t, err, runtime.Allocator_Error.None)
		testing.expect_value(t, st.note_kind, User_Dict_File_Note_Kind.Not_Regular)
		testing.expect(t, !st.file_exists)
		testing.expect_value(t, st.file_entries, 0)
	}

	// 6. Symlink to regular file is followed for reading, and atomic rename / target change changes stat!
	{
		target1, _ := filepath.join({dir, "dotfiles_dict.toml"})
		target2, _ := filepath.join({dir, "dotfiles_dict_new.toml"})
		defer delete(target1)
		defer delete(target2)
		defer rm_ud_file(target1)
		defer rm_ud_file(target2)
		defer rm_ud_file(fpath)

		testing.expect(t, os.write_entire_file(target1, transmute([]u8)string("[words]\nよろ=初回フレーズ\n")) == nil)
		c_t1 := strings.clone_to_cstring(target1)
		defer delete(c_t1)
		c_fp := strings.clone_to_cstring(fpath)
		defer delete(c_fp)
		testing.expect(t, posix.symlink(c_t1, c_fp) == .OK)

		ud1, st1, fst1, err1 := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud1)
		testing.expect_value(t, err1, runtime.Allocator_Error.None)
		testing.expect_value(t, st1.file_entries, 1)
		best1, _, _, bok1 := user_dict_find_best_prediction(&ud1, .Kana, "よろ")
		testing.expect(t, bok1)
		testing.expect_value(t, best1.phrase, "初回フレーズ")

		// Atomic rename over the symlink target (editor save) changes inode -> stat changes!
		testing.expect(t, os.write_entire_file(target2, transmute([]u8)string("[words]\nよろ=更新後フレーズ！\n")) == nil)
		c_t2 := strings.clone_to_cstring(target2)
		defer delete(c_t2)
		testing.expect(t, posix.rename(c_t2, c_t1) == 0)

		fst2 := user_dict_file_stat(fpath)
		testing.expect(t, fst2 != fst1)

		ud2, st2, _, err2 := user_dict_load_combined(fpath, test_fixture_toml_reader, nil)
		defer user_dict_destroy(&ud2)
		testing.expect_value(t, err2, runtime.Allocator_Error.None)
		testing.expect_value(t, st2.file_entries, 1)
		best2, _, _, bok2 := user_dict_find_best_prediction(&ud2, .Kana, "よろ")
		testing.expect(t, bok2)
		testing.expect_value(t, best2.phrase, "更新後フレーズ！")
	}
}

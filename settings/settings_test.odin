#+test
package settings

import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"

@(test)
test_defaults_and_roundtrip_all_variants :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	paths, perr := paths_for_dir(tmp_dir, context.allocator)
	testing.expect_value(t, perr, Error.None)
	defer destroy_paths(&paths, context.allocator)

	// Missing file returns defaults and does NOT create the file.
	missing := load(paths.settings_file, context.allocator)
	testing.expect_value(t, missing.status, Load_Status.Not_Found)
	testing.expect_value(t, missing.settings, defaults())
	testing.expect(t, !os.exists(paths.settings_file), "load on missing file must not create file")

	// Round-trip every combination of live, model, use_context, punctuation, and context_range samples.
	models := [?]Model_Choice{.Genmai_90M, .Genmai_310M, .None}
	puncts := [?]Punctuation{.Kuten_Touten, .Comma_Period, .Kuten_Period, .Comma_Touten, .Ascii_Comma_Touten, .Ascii_Comma_Period, .Kuten_Ascii_Period, .Comma_Ascii_Period, .Ascii_Comma_Ascii_Period}
	ranges := [?]Context_Range{
		{kind = .Chars, chars = 1},
		default_context_range(),
		{kind = .Chars, chars = 80},
		{kind = .Chars, chars = 200},
		context_range_line(),
	}
	for live in ([2]bool{true, false}) {
		for ctx in ([2]bool{true, false}) {
			for m in models {
				for p in puncts {
					want := Settings{
						live          = live,
						model         = m,
						use_context   = ctx,
						context_range = ranges[int(p) % len(ranges)],
						punctuation   = p,
					}
					serr := save(paths.settings_file, want, context.allocator)
					testing.expect_value(t, serr, Error.None)

					got := load(paths.settings_file, context.allocator)
					testing.expect_value(t, got.status, Load_Status.Ok)
					testing.expect_value(t, got.invalid_context_range, false)
					testing.expect_value(t, got.settings, want)
					testing.expect(t, got.has_mtime, "mtime populated on load")
				}
			}
		}
	}

	// Verify no temporary files were left behind after atomic writes.
	entries, derr := os.read_all_directory_by_path(tmp_dir, context.allocator)
	testing.expect(t, derr == nil, "read dir")
	defer os.file_info_slice_delete(entries, context.allocator)
	testing.expect_value(t, len(entries), 1)
	if len(entries) == 1 {
		testing.expect_value(t, entries[0].name, "settings.json")
	}
}

@(test)
test_unknown_fields_preserved_across_save :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-unknown-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)

	initial := `{
  "live": true,
  "model": "genmai-90M",
  "context": true,
  "punctuation": "kuten_touten",
  "future_flag": true,
  "future_count": 42,
  "future_label": "日本語",
  "future_nested": {"a": [1, "two", null, false]}
}
`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)initial) == nil, "seed settings")

	loaded := load(sf, context.allocator)
	testing.expect_value(t, loaded.status, Load_Status.Ok)
	testing.expect_value(t, loaded.legacy_model, Legacy_Model.None)
	testing.expect_value(t, loaded.settings, defaults())

	updated := Settings{
		live          = false,
		model         = .Genmai_310M,
		use_context   = false,
		context_range = context_range_line(),
		punctuation   = .Comma_Period,
	}
	testing.expect_value(t, save(sf, updated, context.allocator), Error.None)

	reloaded := load(sf, context.allocator)
	testing.expect_value(t, reloaded.status, Load_Status.Ok)
	testing.expect_value(t, reloaded.settings, updated)

	raw, rerr := os.read_entire_file_from_path(sf, context.allocator)
	testing.expect(t, rerr == nil, "read raw saved json")
	defer delete(raw)

	val, jerr := json.parse(raw, .JSON, true, context.allocator)
	testing.expect_value(t, jerr, json.Error.None)
	defer json.destroy_value(val, context.allocator)

	obj, is_obj := val.(json.Object)
	testing.expect(t, is_obj, "root is json object")
	if is_obj {
		testing.expect_value(t, obj["live"].(json.Boolean), json.Boolean(false))
		testing.expect_value(t, obj["model"].(json.String), json.String("genmai-310M"))
		testing.expect_value(t, obj["context"].(json.Boolean), json.Boolean(false))
		testing.expect_value(t, obj["punctuation"].(json.String), json.String("comma_period"))

		ff, has_ff := obj["future_flag"].(json.Boolean)
		testing.expect(t, has_ff && bool(ff) == true, "future_flag preserved")
		fc, has_fc := obj["future_count"].(json.Integer)
		testing.expect(t, has_fc && fc == 42, "future_count preserved")
		fl, has_fl := obj["future_label"].(json.String)
		testing.expect(t, has_fl && string(fl) == "日本語", "future_label preserved")
		fn, has_fn := obj["future_nested"].(json.Object)
		testing.expect(t, has_fn, "future_nested object preserved")
		if has_fn {
			arr, has_arr := fn["a"].(json.Array)
			testing.expect(t, has_arr && len(arr) == 4, "future_nested.a preserved")
		}
	}
}

@(test)
test_broken_file_returns_defaults_and_is_not_overwritten :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-broken-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)

	cases := [?]string{
		`{not valid json`,
		``,
		`[1, 2, 3]`,
		`"just a string"`,
		`{"live": "yes"}`,
		`{"model": "unknown-model"}`,
		`{"model": 123}`,
		`{"context": 1}`,
		`{"punctuation": "invalid"}`,
	}

	for raw_in, idx in cases {
		testing.expect(t, os.write_entire_file(sf, transmute([]u8)raw_in) == nil, "write broken case")
		res := load(sf, context.allocator)
		testing.expect_value(t, res.status, Load_Status.Broken)
		testing.expect_value(t, res.settings, defaults())

		after, rerr := os.read_entire_file_from_path(sf, context.allocator)
		testing.expect(t, rerr == nil, "read broken file after load")
		testing.expect(t, string(after) == raw_in, "broken file must not be overwritten by load")
		delete(after)
		_ = idx
	}

	// Explicit save after user action replaces a broken file atomically with valid JSON.
	want := Settings{live = false, model = .None, use_context = true, context_range = default_context_range(), punctuation = .Kuten_Period}
	testing.expect_value(t, save(sf, want, context.allocator), Error.None)
	ok_res := load(sf, context.allocator)
	testing.expect_value(t, ok_res.status, Load_Status.Ok)
	testing.expect_value(t, ok_res.settings, want)
}

@(test)
test_resolve_paths_respects_konbu_home :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-home-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	prev, had_prev := os.lookup_env("KONBU_HOME", context.allocator)
	defer {
		if had_prev {
			_ = os.set_env("KONBU_HOME", prev)
			delete(prev)
		} else {
			_ = os.unset_env("KONBU_HOME")
		}
	}

	testing.expect(t, os.set_env("KONBU_HOME", tmp_dir) == nil, "set KONBU_HOME")
	paths, err := resolve_paths(context.allocator)
	testing.expect_value(t, err, Error.None)
	defer destroy_paths(&paths, context.allocator)

	testing.expect_value(t, paths.data_dir, strings.trim_right(tmp_dir, "/"))
	testing.expect(t, strings.has_suffix(paths.settings_file, "/settings.json"), "settings.json suffix")
	testing.expect(t, strings.has_suffix(paths.models_dir, "/models"), "models dir suffix")
	testing.expect(t, !strings.contains(paths.settings_file, "Library/Application Support"), "KONBU_HOME overrides ~/Library")

	// Partial JSON with missing fields fills remaining fields with defaults.
	partial := `{"live":false}`
	testing.expect(t, os.write_entire_file(paths.settings_file, transmute([]u8)partial) == nil, "write partial")
	res := load(paths.settings_file, context.allocator)
	testing.expect_value(t, res.status, Load_Status.Ok)
	testing.expect_value(t, res.settings.live, false)
	testing.expect_value(t, res.settings.model, Model_Choice.Genmai_90M)
	testing.expect_value(t, res.settings.use_context, true)
	testing.expect_value(t, res.settings.punctuation, Punctuation.Kuten_Touten)

	// When KONBU_HOME is unset, resolve_paths uses <HOME>/Library/Application Support/konbu.
	prev_home, had_home := os.lookup_env("HOME", context.allocator)
	defer {
		if had_home {
			_ = os.set_env("HOME", prev_home)
			delete(prev_home)
		} else {
			_ = os.unset_env("HOME")
		}
	}
	testing.expect(t, os.unset_env("KONBU_HOME"), "unset KONBU_HOME")
	testing.expect(t, os.set_env("HOME", tmp_dir) == nil, "set temp HOME")
	hp, herr := resolve_paths(context.allocator)
	testing.expect_value(t, herr, Error.None)
	defer destroy_paths(&hp, context.allocator)
	testing.expect(t, strings.has_suffix(hp.data_dir, "/Library/Application Support/konbu"), "HOME fallback data_dir")
	testing.expect(t, strings.has_prefix(hp.settings_file, strings.trim_right(tmp_dir, "/")), "HOME fallback rooted in temp HOME")
	testing.expect(t, !os.exists(hp.data_dir), "resolve_paths does not create directories")

	// Invalid arguments to save fail cleanly.
	testing.expect_value(t, save("", defaults(), context.allocator), Error.Invalid_Argument)
	testing.expect_value(t, save("bad\x00path", defaults(), context.allocator), Error.Invalid_Argument)
}

@(test)
test_lp14_unreadable_file_and_large_unknown_numbers :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-lp14-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	// Case 1: Large unsigned 64-bit integer and high-precision decimal in unknown fields
	// must round-trip losslessly (not truncated to -1 via i64).
	sf_num, _ := filepath.join({tmp_dir, "num.json"}, context.allocator)
	defer delete(sf_num)
	initial_num := `{
  "live": true,
  "model": "genmai-90M",
  "context": true,
  "punctuation": "kuten_touten",
  "future_u64": 18446744073709551615,
  "future_huge": 999999999999999999999999999999,
  "future_sci": 1e-10
}
`
	testing.expect(t, os.write_entire_file(sf_num, transmute([]u8)initial_num) == nil, "seed num.json")
	lr := load(sf_num, context.allocator)
	testing.expect_value(t, lr.status, Load_Status.Ok)
	testing.expect_value(t, save(sf_num, lr.settings, context.allocator), Error.None)

	after_num, rerr := os.read_entire_file_from_path(sf_num, context.allocator)
	testing.expect(t, rerr == nil, "read num.json after save")
	defer delete(after_num)
	after_str := string(after_num)
	testing.expect(t, strings.contains(after_str, "18446744073709551615"), "large u64 preserved exactly")
	testing.expect(t, strings.contains(after_str, "999999999999999999999999999999"), "arbitrary-precision int preserved exactly")
	testing.expect(t, strings.contains(after_str, "1e-10"), "scientific notation preserved")
	testing.expect(t, !strings.contains(after_str, ": -1"), "must not wrap u64 max to -1")

	// Case 2: Unreadable existing file must NOT be overwritten by save.
	sf_unreadable, _ := filepath.join({tmp_dir, "unreadable.json"}, context.allocator)
	defer delete(sf_unreadable)
	secret_json := `{"live": true, "context": false, "future": "keep"}`
	testing.expect(t, os.write_entire_file(sf_unreadable, transmute([]u8)secret_json) == nil, "seed unreadable.json")

	cpath, _ := strings.clone_to_cstring(sf_unreadable, context.allocator)
	defer delete(cpath)
	testing.expect(t, posix.chmod(cpath, {}) == .OK, "chmod 0000")
	defer _ = posix.chmod(cpath, {.IRUSR, .IWUSR})

	serr := save(sf_unreadable, defaults(), context.allocator)
	testing.expect(t, serr != .None, "save must refuse to overwrite unreadable file")

	_ = posix.chmod(cpath, {.IRUSR, .IWUSR})
	intact, ierr := os.read_entire_file_from_path(sf_unreadable, context.allocator)
	testing.expect(t, ierr == nil, "read back unreadable.json")
	defer delete(intact)
	testing.expect_value(t, string(intact), secret_json)

	// Case 3: Two independent snapshots using save_fields preserve each other's changes
	// and preserve nested unknown large numbers, decimals, strings, arrays, and objects.
	sf_merge, _ := filepath.join({tmp_dir, "merge.json"}, context.allocator)
	defer delete(sf_merge)
	seed_merge := `{
  "live": true,
  "model": "genmai-90M",
  "context": true,
  "punctuation": "kuten_touten",
  "nested": {"big": 18446744073709551615, "dec": 0.12345678901234567890, "arr": [1, "日本語", null, true]}
}
`
	testing.expect(t, os.write_entire_file(sf_merge, transmute([]u8)seed_merge) == nil, "seed merge.json")

	snap_a := load(sf_merge, context.allocator).settings
	snap_b := load(sf_merge, context.allocator).settings

	snap_a.use_context = false
	merged_a, err_a := save_fields(sf_merge, snap_a, {.Context}, context.allocator)
	testing.expect_value(t, err_a, Error.None)
	testing.expect_value(t, merged_a.use_context, false)

	snap_b.live = false
	merged_b, err_b := save_fields(sf_merge, snap_b, {.Live}, context.allocator)
	testing.expect_value(t, err_b, Error.None)
	testing.expect_value(t, merged_b.live, false)
	testing.expect_value(t, merged_b.use_context, false)

	final_raw, ferr := os.read_entire_file_from_path(sf_merge, context.allocator)
	testing.expect(t, ferr == nil, "read merge.json")
	defer delete(final_raw)
	fstr := string(final_raw)
	testing.expect(t, strings.contains(fstr, "18446744073709551615"), "nested u64 preserved")
	testing.expect(t, strings.contains(fstr, "0.12345678901234567890"), "nested high-precision decimal preserved")
	testing.expect(t, strings.contains(fstr, "日本語"), "nested UTF-8 string preserved")

	// Case 4: Concatenated JSON objects are rejected as Broken.
	sf_concat, _ := filepath.join({tmp_dir, "concat.json"}, context.allocator)
	defer delete(sf_concat)
	testing.expect(t, os.write_entire_file(sf_concat, transmute([]u8)string(`{"live":true}{"live":false}`)) == nil, "seed concat")
	testing.expect_value(t, load(sf_concat, context.allocator).status, Load_Status.Broken)
}

@(test)
test_g3_legacy_models_migrate_to_genmai_without_overwriting_until_save :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-g3-legacy-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	Case :: struct {
		raw_name: string,
		want:     Legacy_Model,
	}
	cases := [?]Case{
		{"zenz-v3.5-xsmall", .Zenz_V3_5_XSmall},
		{"nagamochi-v1-stage2", .Nagamochi_V1_Stage2},
	}

	for tc in cases {
		sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
		defer delete(sf)

		raw_in := strings.concatenate({
			`{"live": false, "model": "`,
			tc.raw_name,
			`", "context": false, "punctuation": "comma_period", "unknown_u64": 18446744073709551615, "custom_note": "keep"}`,
		})
		defer delete(raw_in)
		testing.expect(t, os.write_entire_file(sf, transmute([]u8)raw_in) == nil, "seed legacy settings")

		lr := load(sf, context.allocator)
		testing.expect_value(t, lr.status, Load_Status.Ok)
		testing.expect_value(t, lr.legacy_model, tc.want)
		testing.expect_value(t, legacy_model_name(lr.legacy_model), tc.raw_name)
		testing.expect_value(t, lr.settings.model, Model_Choice.Genmai_90M)
		testing.expect_value(t, lr.settings.live, false)
		testing.expect_value(t, lr.settings.use_context, false)
		testing.expect_value(t, lr.settings.punctuation, Punctuation.Comma_Period)

		// File on disk MUST NOT be overwritten by load().
		after_load, rerr := os.read_entire_file_from_path(sf, context.allocator)
		testing.expect(t, rerr == nil, "read file after load")
		testing.expect_value(t, string(after_load), raw_in)
		delete(after_load)

		// Saving an unrelated field persists the migrated genmai-90M and keeps other + unknown fields.
		want_cfg := lr.settings
		want_cfg.live = true
		merged, serr := save_fields(sf, want_cfg, {.Live}, context.allocator)
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, merged.model, Model_Choice.Genmai_90M)
		testing.expect_value(t, merged.live, true)
		testing.expect_value(t, merged.use_context, false)
		testing.expect_value(t, merged.punctuation, Punctuation.Comma_Period)

		reloaded := load(sf, context.allocator)
		testing.expect_value(t, reloaded.status, Load_Status.Ok)
		testing.expect_value(t, reloaded.legacy_model, Legacy_Model.None)
		testing.expect_value(t, reloaded.settings, merged)

		after_save, rerr2 := os.read_entire_file_from_path(sf, context.allocator)
		testing.expect(t, rerr2 == nil, "read file after save")
		defer delete(after_save)
		s := string(after_save)
		testing.expect(t, strings.contains(s, `"genmai-90M"`), "saved model migrated to genmai-90M")
		testing.expect(t, strings.contains(s, "18446744073709551615"), "unknown u64 preserved")
		testing.expect(t, strings.contains(s, `"custom_note": "keep"`), "unknown string preserved")
	}
}

@(test)
test_s08c_context_range_parsing_validation_and_note :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-ctxrange-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// 1. Missing context_range defaults to 80 with no note.
	missing_raw := `{"live": false, "model": "genmai-310M", "context": true, "punctuation": "kuten_touten"}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)missing_raw) == nil)
	lr0 := load(sf, context.allocator)
	testing.expect_value(t, lr0.status, Load_Status.Ok)
	testing.expect_value(t, lr0.invalid_context_range, false)
	testing.expect_value(t, lr0.settings.context_range, default_context_range())
	testing.expect_value(t, lr0.settings.context_range, Context_Range{kind = .Chars, chars = 80})
	testing.expect_value(t, lr0.settings.live, false)
	testing.expect_value(t, lr0.settings.model, Model_Choice.Genmai_310M)

	// 2. Valid boundary values (1, explicit 40 preserved, 80 default, 200, "line").
	valid_cases := [?]struct {
		raw:  string,
		want: Context_Range,
	}{
		{`{"context_range": 1}`, Context_Range{kind = .Chars, chars = 1}},
		{`{"context_range": 40}`, Context_Range{kind = .Chars, chars = 40}},
		{`{"context_range": 80}`, default_context_range()},
		{`{"context_range": 200}`, Context_Range{kind = .Chars, chars = 200}},
		{`{"context_range": "line"}`, context_range_line()},
	}
	for vc in valid_cases {
		testing.expect(t, os.write_entire_file(sf, transmute([]u8)vc.raw) == nil)
		lr := load(sf, context.allocator)
		testing.expect_value(t, lr.status, Load_Status.Ok)
		testing.expect_value(t, lr.invalid_context_range, false)
		testing.expect_value(t, lr.settings.context_range, vc.want)
	}

	// 3. Invalid context_range gives 80 and a note, keeps other valid fields, and does NOT overwrite the file.
	bad_values := [?]string{
		`0`, `-1`, `201`, `40.5`, `40.0`, `1e2`, `"40"`, `"LINE"`, `"paragraph"`, `true`, `null`, `[]`, `{}`,
	}
	for bv in bad_values {
		raw_in := strings.concatenate({`{"live": false, "context": false, "context_range": `, bv, `, "extra": 99}`})
		defer delete(raw_in)
		testing.expect(t, os.write_entire_file(sf, transmute([]u8)raw_in) == nil)

		lr := load(sf, context.allocator)
		testing.expect_value(t, lr.status, Load_Status.Ok)
		testing.expect_value(t, lr.invalid_context_range, true)
		testing.expect_value(t, lr.settings.context_range, default_context_range())
		testing.expect_value(t, lr.settings.live, false)
		testing.expect_value(t, lr.settings.use_context, false)

		after, rerr := os.read_entire_file_from_path(sf, context.allocator)
		testing.expect(t, rerr == nil)
		testing.expect_value(t, string(after), raw_in)
		delete(after)
	}

	// 4. Saving merges context_range cleanly and clears the invalid note while preserving unknown fields.
	save_cfg := defaults()
	save_cfg.context_range = context_range_line()
	merged, serr := save_fields(sf, save_cfg, {.Context_Range}, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, merged.context_range, context_range_line())
	testing.expect_value(t, merged.live, false)
	testing.expect_value(t, merged.use_context, false)

	reloaded := load(sf, context.allocator)
	testing.expect_value(t, reloaded.status, Load_Status.Ok)
	testing.expect_value(t, reloaded.invalid_context_range, false)
	testing.expect_value(t, reloaded.settings.context_range, context_range_line())
	raw_saved, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(raw_saved)
	testing.expect(t, strings.contains(string(raw_saved), `"context_range": "line"`))
	testing.expect(t, strings.contains(string(raw_saved), `"extra": 99`))

	// 5. Saving an invalid context_range is rejected with .Invalid_Argument.
	bad_cfg := defaults()
	bad_cfg.context_range = Context_Range{kind = .Chars, chars = 0}
	testing.expect_value(t, save(sf, bad_cfg, context.allocator), Error.Invalid_Argument)
	bad_cfg.context_range = Context_Range{kind = .Chars, chars = 201}
	testing.expect_value(t, save(sf, bad_cfg, context.allocator), Error.Invalid_Argument)
}

@(test)
test_file_stamp_detects_create_grow_replace_and_remove :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "konbu-settings-stamp-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}

	// Directory itself is not a regular file.
	testing.expect(t, !file_stamp(dir).exists)

	p, _ := filepath.join({dir, "konbu.weights"}, context.allocator)
	defer delete(p)
	tmp_p, _ := filepath.join({dir, "konbu.weights.tmp"}, context.allocator)
	defer delete(tmp_p)

	s0 := file_stamp(p)
	testing.expect(t, !s0.exists)

	// Half-written file appears.
	testing.expect(t, os.write_entire_file(p, transmute([]u8)string("partial")) == nil)
	s1 := file_stamp(p)
	testing.expect(t, s1.exists)
	testing.expect_value(t, s1.size, i64(7))
	testing.expect(t, s1 != s0)
	testing.expect_value(t, file_stamp(p), s1)

	// Growing the file changes the stamp.
	testing.expect(t, os.write_entire_file(p, transmute([]u8)string("partial-complete-weights")) == nil)
	s2 := file_stamp(p)
	testing.expect(t, s2.exists)
	testing.expect(t, s2 != s1)

	// Atomic replacement with the same size changes inode/stamp.
	testing.expect(t, os.write_entire_file(tmp_p, transmute([]u8)string("REPLACED-complete-weight")) == nil)
	testing.expect(t, os.rename(tmp_p, p) == nil)
	s3 := file_stamp(p)
	testing.expect(t, s3.exists)
	testing.expect(t, s3 != s2)

	// Removing the file flips exists back to false.
	testing.expect(t, os.remove(p) == nil)
	s4 := file_stamp(p)
	testing.expect(t, !s4.exists)
	testing.expect(t, s4 != s3)
}

@(test)
test_latin_keys_setting_roundtrip_merge_and_validation :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "konbu-settings-latin-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	sf, _ := filepath.join({dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// Default is .Event ("event").
	testing.expect_value(t, defaults().latin_keys, Latin_Keys.Event)
	testing.expect_value(t, latin_keys_name(.Event), "event")
	testing.expect_value(t, latin_keys_name(.US), "us")

	// Missing latin_keys in existing JSON falls back to .Event.
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"live": true, "extra_key": 7}`)) == nil)
	lr0 := load(sf, context.allocator)
	testing.expect_value(t, lr0.status, Load_Status.Ok)
	testing.expect_value(t, lr0.settings.latin_keys, Latin_Keys.Event)

	// Save .US via save_fields preserves unknown keys and reloads cleanly.
	cfg := defaults()
	cfg.latin_keys = .US
	merged, serr := save_fields(sf, cfg, {.Latin_Keys}, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, merged.latin_keys, Latin_Keys.US)

	lr1 := load(sf, context.allocator)
	testing.expect_value(t, lr1.status, Load_Status.Ok)
	testing.expect_value(t, lr1.settings.latin_keys, Latin_Keys.US)
	raw1, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(raw1)
	testing.expect(t, strings.contains(string(raw1), `"latin_keys": "us"`))
	testing.expect(t, strings.contains(string(raw1), `"extra_key": 7`))

	// Save .Event round-trips cleanly.
	cfg.latin_keys = .Event
	_, serr2 := save_fields(sf, cfg, {.Latin_Keys}, context.allocator)
	testing.expect_value(t, serr2, Error.None)
	lr2 := load(sf, context.allocator)
	testing.expect_value(t, lr2.status, Load_Status.Ok)
	testing.expect_value(t, lr2.settings.latin_keys, Latin_Keys.Event)

	// Invalid values produce Broken without overwriting the file.
	for bad in ([?]string{`{"latin_keys": "jis"}`, `{"latin_keys": 1}`, `{"latin_keys": true}`}) {
		testing.expect(t, os.write_entire_file(sf, transmute([]u8)bad) == nil)
		br := load(sf, context.allocator)
		testing.expect_value(t, br.status, Load_Status.Broken)
		testing.expect_value(t, br.settings.latin_keys, Latin_Keys.Event)
	}
}

@(test)
test_space_after_english_setting_roundtrip :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "konbu-settings-space-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	sf, _ := filepath.join({dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// Default is true.
	testing.expect_value(t, defaults().space_after_english, true)

	// Missing field in existing file defaults to true.
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"live": true, "keep_me": 42}`)) == nil)
	lr0 := load(sf, context.allocator)
	testing.expect_value(t, lr0.status, Load_Status.Ok)
	testing.expect_value(t, lr0.settings.space_after_english, true)

	// Save false via save_fields preserves unknown keys and reloads as false.
	cfg := defaults()
	cfg.space_after_english = false
	merged, serr := save_fields(sf, cfg, {.Space_After_English}, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, merged.space_after_english, false)

	lr1 := load(sf, context.allocator)
	testing.expect_value(t, lr1.status, Load_Status.Ok)
	testing.expect_value(t, lr1.settings.space_after_english, false)
	raw1, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(raw1)
	testing.expect(t, strings.contains(string(raw1), `"space_after_english": false`))
	testing.expect(t, strings.contains(string(raw1), `"keep_me": 42`))

	// Invalid non-bool produces Broken without overwriting.
	bad := `{"space_after_english": "yes"}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)bad) == nil)
	br := load(sf, context.allocator)
	testing.expect_value(t, br.status, Load_Status.Broken)
	after_bad, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(after_bad)
	testing.expect_value(t, string(after_bad), bad)
}

@(test)
test_keys_table_defaults_roundtrip_and_refusals :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "konbu-settings-keys-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	sf, _ := filepath.join({dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// 1. Defaults are valid and match every default action in TASK.md A.1.
	defs := default_keys()
	testing.expect(t, key_map_valid(defs), "default key map is valid")
	testing.expect(t, action_has_chord(defs[.Next_Candidate], Key_Chord{keycode = VK_DOWN}))
	testing.expect(t, action_has_chord(defs[.Next_Candidate], Key_Chord{keycode = VK_N, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Prev_Candidate], Key_Chord{keycode = VK_UP}))
	testing.expect(t, action_has_chord(defs[.Prev_Candidate], Key_Chord{keycode = VK_P, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Open_Candidates], Key_Chord{keycode = VK_SPACE}))
	testing.expect(t, action_has_chord(defs[.Open_Candidates], Key_Chord{keycode = VK_DOWN}))
	testing.expect(t, action_has_chord(defs[.Open_Candidates], Key_Chord{keycode = VK_N, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Word_Left], Key_Chord{keycode = VK_LEFT}))
	testing.expect(t, action_has_chord(defs[.Word_Left], Key_Chord{keycode = VK_J, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Word_Right], Key_Chord{keycode = VK_RIGHT}))
	testing.expect(t, action_has_chord(defs[.Word_Right], Key_Chord{keycode = VK_K, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Shrink_Word], Key_Chord{keycode = VK_LEFT, mods = {.Shift}}))
	testing.expect(t, action_has_chord(defs[.Shrink_Word], Key_Chord{keycode = VK_B, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Extend_Word], Key_Chord{keycode = VK_RIGHT, mods = {.Shift}}))
	testing.expect(t, action_has_chord(defs[.Extend_Word], Key_Chord{keycode = VK_F, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Erase], Key_Chord{keycode = VK_BACKSPACE}))
	testing.expect(t, action_has_chord(defs[.Erase], Key_Chord{keycode = VK_H, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Cancel], Key_Chord{keycode = VK_ESCAPE}))
	testing.expect(t, action_has_chord(defs[.Cancel], Key_Chord{keycode = VK_G, mods = {.Control}}))
	testing.expect(t, action_has_chord(defs[.Take_Prediction], Key_Chord{keycode = VK_TAB}))
	testing.expect(t, action_has_chord(defs[.Range_Check], Key_Chord{keycode = VK_R, mods = {.Control, .Shift}}))
	testing.expect(t, action_has_chord(defs[.Undo], Key_Chord{keycode = VK_BACKSPACE, mods = {.Control}}))

	// 2. Chord parser/formatter roundtrip.
	for tc in ([?]struct {
		text: string,
		want: Key_Chord,
		disp: string,
	}{
		{"ctrl+n", Key_Chord{keycode = VK_N, mods = {.Control}}, "Control+N"},
		{"shift+right", Key_Chord{keycode = VK_RIGHT, mods = {.Shift}}, "Shift+Right"},
		{"ctrl+shift+r", Key_Chord{keycode = VK_R, mods = {.Control, .Shift}}, "Control+Shift+R"},
		{"ctrl+backspace", Key_Chord{keycode = VK_BACKSPACE, mods = {.Control}}, "Control+Backspace"},
		{"opt+cmd+f7", Key_Chord{keycode = VK_F7, mods = {.Option, .Command}}, "Option+Command+F7"},
		{"tab", Key_Chord{keycode = VK_TAB}, "Tab"},
	}) {
		c, ok := parse_chord(tc.text)
		testing.expect(t, ok, tc.text)
		testing.expect_value(t, c, tc.want)
		buf: [64]u8
		f, fok := format_chord(c, buf[:])
		testing.expect(t, fok && f == tc.text, tc.text)
		d, dok := format_chord_display(c, buf[:])
		testing.expect(t, dok && d == tc.disp, tc.disp)
	}

	// 3. Only differing actions are written to settings.json; swapping a chord between two actions round-trips.
	cfg := defaults()
	cfg.keys[.Erase] = Key_Binding{chords = {0 = {keycode = VK_BACKSPACE}}, count = 1}
	cfg.keys[.Cancel] = Key_Binding{
		chords = {0 = {keycode = VK_ESCAPE}, 1 = {keycode = VK_H, mods = {.Control}}},
		count = 2,
	}
	cfg.keys[.Undo] = Key_Binding{chords = {0 = {keycode = VK_U, mods = {.Control}}}, count = 1}
	testing.expect_value(t, save(sf, cfg, context.allocator), Error.None)

	raw_saved, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(raw_saved)
	raw_s := string(raw_saved)
	testing.expect(t, strings.contains(raw_s, `"erase": ["backspace"]`))
	testing.expect(t, strings.contains(raw_s, `"cancel": ["escape", "ctrl+h"]`))
	testing.expect(t, strings.contains(raw_s, `"undo": ["ctrl+u"]`))
	testing.expect(t, !strings.contains(raw_s, `"next_candidate"`), "unchanged defaults omitted")

	lr := load(sf, context.allocator)
	testing.expect_value(t, lr.status, Load_Status.Ok)
	testing.expect_value(t, lr.invalid_keys, false)
	testing.expect(t, key_map_equal(lr.settings.keys, cfg.keys), "custom keys round-tripped")

	// Resetting to defaults omits "keys".
	def_cfg := defaults()
	_, serr_rst := save_fields(sf, def_cfg, {.Keys}, context.allocator)
	testing.expect_value(t, serr_rst, Error.None)
	raw_def, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(raw_def)
	testing.expect(t, !strings.contains(string(raw_def), `"keys"`), "default keys omitted from JSON")

	// 4. Unknown action, unreadable chord, plain typing, reserved basic hijack, and duplicates
	//    are refused with invalid_keys=true, defaults of refused actions stay, file is NOT overwritten.
	refusal_cases := [?]struct {
		name:     string,
		json_str: string,
		check_a:  Key_Action,
	}{
		{"unknown_action", `{"keys": {"fly_away": ["ctrl+x"]}}`, .Next_Candidate},
		{"unreadable_chord", `{"keys": {"undo": ["ctrl+bogus"]}}`, .Undo},
		{"plain_letter", `{"keys": {"undo": ["a"]}}`, .Undo},
		{"shift_letter", `{"keys": {"undo": ["shift+a"]}}`, .Undo},
		{"plain_digit", `{"keys": {"undo": ["1"]}}`, .Undo},
		{"plain_symbol", `{"keys": {"undo": ["/"]}}`, .Undo},
		{"reserved_return", `{"keys": {"cancel": ["return"]}}`, .Cancel},
		{"reserved_space_wrong", `{"keys": {"cancel": ["space"]}}`, .Cancel},
		{"reserved_escape_wrong", `{"keys": {"erase": ["escape"]}}`, .Erase},
		{"reserved_backspace_wrong", `{"keys": {"cancel": ["backspace"]}}`, .Cancel},
		{"reserved_left_wrong", `{"keys": {"word_right": ["left"]}}`, .Word_Right},
		{"dup_in_action", `{"keys": {"undo": ["ctrl+u", "ctrl+u"]}}`, .Undo},
		{"dup_with_default", `{"keys": {"cancel": ["escape", "ctrl+h"]}}`, .Cancel},
		{"dup_two_custom", `{"keys": {"undo": ["ctrl+q"], "range_check": ["ctrl+q"]}}`, .Undo},
		{"non_object_keys", `{"keys": ["ctrl+n"]}`, .Next_Candidate},
	}
	for rc in refusal_cases {
		testing.expect(t, os.write_entire_file(sf, transmute([]u8)rc.json_str) == nil, rc.name)
		res := load(sf, context.allocator)
		testing.expect_value(t, res.status, Load_Status.Ok)
		testing.expect(t, res.invalid_keys, rc.name)
		testing.expect(t, key_binding_equal(res.settings.keys[rc.check_a], defs[rc.check_a]), rc.name)
		// File MUST NOT be overwritten on load.
		after, _ := os.read_entire_file_from_path(sf, context.allocator)
		testing.expect_value(t, string(after), rc.json_str)
		delete(after)
	}

	// 5. Partial validity: valid action keeps custom chords while invalid sibling keeps default.
	partial := `{"keys": {"undo": ["ctrl+u"], "cancel": ["a"]}}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)partial) == nil)
	pr := load(sf, context.allocator)
	testing.expect_value(t, pr.status, Load_Status.Ok)
	testing.expect(t, pr.invalid_keys)
	testing.expect(t, action_has_chord(pr.settings.keys[.Undo], Key_Chord{keycode = VK_U, mods = {.Control}}))
	testing.expect(t, key_binding_equal(pr.settings.keys[.Cancel], defs[.Cancel]))

	// Saving an unrelated field preserves raw "keys" verbatim without overwriting it.
	unrel := pr.settings
	unrel.live = false
	_, uerr := save_fields(sf, unrel, {.Live}, context.allocator)
	testing.expect_value(t, uerr, Error.None)
	raw_after_unrel, _ := os.read_entire_file_from_path(sf, context.allocator)
	defer delete(raw_after_unrel)
	testing.expect(t, strings.contains(string(raw_after_unrel), `"cancel": ["a"]`))

	// 6. Open_Candidates and Next_Candidate may share a custom chord (disjoint phases).
	shared_ok := `{"keys": {"open_candidates": ["space", "ctrl+o"], "next_candidate": ["down", "ctrl+o"]}}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)shared_ok) == nil)
	sr := load(sf, context.allocator)
	testing.expect_value(t, sr.status, Load_Status.Ok)
	testing.expect_value(t, sr.invalid_keys, false)
	testing.expect(t, action_has_chord(sr.settings.keys[.Open_Candidates], Key_Chord{keycode = VK_O, mods = {.Control}}))
	testing.expect(t, action_has_chord(sr.settings.keys[.Next_Candidate], Key_Chord{keycode = VK_O, mods = {.Control}}))
}

@(test)
test_parse_macos_symbolic_hotkeys_60_61 :: proc(t: ^testing.T) {
	sample := `{
		"AppleSymbolicHotKeys": {
			"60": {
				"enabled": true,
				"value": { "parameters": [32, 49, 262144], "type": "standard" }
			},
			"61": {
				"enabled": true,
				"value": { "parameters": [32, 49, 786432], "type": "standard" }
			},
			"64": {
				"enabled": true,
				"value": { "parameters": [32, 49, 1048576], "type": "standard" }
			}
		}
	}`
	hks, cnt := parse_symbolic_hotkeys_json(transmute([]u8)sample, context.allocator)
	testing.expect_value(t, cnt, 2)
	testing.expect_value(t, hks[0].id, 60)
	testing.expect_value(t, hks[0].chord, Key_Chord{keycode = VK_SPACE, mods = {.Control}})
	testing.expect_value(t, hks[1].id, 61)
	testing.expect_value(t, hks[1].chord, Key_Chord{keycode = VK_SPACE, mods = {.Control, .Option}})

	cid, hit := find_system_hotkey_conflict(hks[:cnt], Key_Chord{keycode = VK_SPACE, mods = {.Control}})
	testing.expect(t, hit && cid == 60)
	cid2, hit2 := find_system_hotkey_conflict(hks[:cnt], Key_Chord{keycode = VK_SPACE, mods = {.Control, .Option}})
	testing.expect(t, hit2 && cid2 == 61)
	_, hit3 := find_system_hotkey_conflict(hks[:cnt], Key_Chord{keycode = VK_N, mods = {.Control}})
	testing.expect(t, !hit3)

	// Disabled 60 is ignored; enabled 61 still detected.
	disabled_sample := `{
		"AppleSymbolicHotKeys": {
			"60": { "enabled": false, "value": { "parameters": [32, 49, 262144], "type": "standard" } },
			"61": { "enabled": 1, "value": { "parameters": [32, 49, 786432], "type": "standard" } }
		}
	}`
	hks2, cnt2 := parse_symbolic_hotkeys_json(transmute([]u8)disabled_sample, context.allocator)
	testing.expect_value(t, cnt2, 1)
	testing.expect_value(t, hks2[0].id, 61)

	// Broken JSON returns 0 cleanly.
	_, cnt_bad := parse_symbolic_hotkeys_json(transmute([]u8)string("{broken"), context.allocator)
	testing.expect_value(t, cnt_bad, 0)
}

@(test)
test_auto_download_model_setting :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-autodl-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// Default is true when missing.
	testing.expect_value(t, defaults().auto_download_model, true)
	r_missing := load(sf, context.allocator)
	testing.expect_value(t, r_missing.status, Load_Status.Not_Found)
	testing.expect_value(t, r_missing.settings.auto_download_model, true)

	// Missing key in an existing settings file defaults to true.
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"model": "genmai-90M"}`)) == nil)
	r_default := load(sf, context.allocator)
	testing.expect_value(t, r_default.status, Load_Status.Ok)
	testing.expect_value(t, r_default.settings.auto_download_model, true)

	// Saving only .Auto_Download_Model = false preserves other fields.
	want := r_default.settings
	want.auto_download_model = false
	want.live = false // NOT in fields bitset, must not overwrite
	merged, serr := save_fields(sf, want, {.Auto_Download_Model}, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, merged.auto_download_model, false)
	testing.expect_value(t, merged.live, true)

	reloaded := load(sf, context.allocator)
	testing.expect_value(t, reloaded.status, Load_Status.Ok)
	testing.expect_value(t, reloaded.settings.auto_download_model, false)
	testing.expect_value(t, reloaded.settings.live, true)

	// Non-boolean auto_download_model marks file .Broken and leaves it untouched.
	bad_json := `{"auto_download_model": "yes"}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)bad_json) == nil)
	r_bad := load(sf, context.allocator)
	testing.expect_value(t, r_bad.status, Load_Status.Broken)
	testing.expect_value(t, r_bad.settings.auto_download_model, true)
}

@(test)
test_predict_setting_default_roundtrip_and_invalid :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-predict-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// Default predict is true when file or key is missing.
	testing.expect_value(t, defaults().predict, true)
	r_missing := load(sf, context.allocator)
	testing.expect_value(t, r_missing.status, Load_Status.Not_Found)
	testing.expect_value(t, r_missing.settings.predict, true)

	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"live": true}`)) == nil)
	r_default := load(sf, context.allocator)
	testing.expect_value(t, r_default.status, Load_Status.Ok)
	testing.expect_value(t, r_default.settings.predict, true)

	// Saving only .Predict = false preserves unrelated fields.
	want := r_default.settings
	want.predict = false
	want.live = false
	merged, serr := save_fields(sf, want, {.Predict}, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, merged.predict, false)
	testing.expect_value(t, merged.live, true)

	reloaded := load(sf, context.allocator)
	testing.expect_value(t, reloaded.status, Load_Status.Ok)
	testing.expect_value(t, reloaded.settings.predict, false)
	testing.expect_value(t, reloaded.settings.live, true)

	// Paths resolve cleanly alongside settings.json (no learning_file).
	p, perr := paths_for_dir(tmp_dir, context.allocator)
	testing.expect_value(t, perr, Error.None)
	defer destroy_paths(&p, context.allocator)
	testing.expect(t, strings.has_suffix(p.settings_file, "/settings.json"))

	// Non-boolean predict marks file .Broken and leaves it untouched.
	bad_json := `{"predict": 1}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)bad_json) == nil)
	r_bad := load(sf, context.allocator)
	testing.expect_value(t, r_bad.status, Load_Status.Broken)
	testing.expect_value(t, r_bad.settings.predict, true)
}

@(test)
test_paths_dictionary_file_location :: proc(t: ^testing.T) {
	p1, err1 := paths_for_dir("/tmp/konbu_test_home", context.allocator)
	testing.expect_value(t, err1, Error.None)
	defer destroy_paths(&p1, context.allocator)
	testing.expect_value(t, p1.dictionary_file, "/tmp/konbu_test_home/dictionary.toml")

	// With KONBU_HOME unset and custom HOME, dictionary_file lives at <HOME>/.config/konbu/dictionary.toml.
	prev_kh, had_kh := os.lookup_env("KONBU_HOME", context.allocator)
	defer {
		if had_kh {
			_ = os.set_env("KONBU_HOME", prev_kh)
			delete(prev_kh)
		} else {
			_ = os.unset_env("KONBU_HOME")
		}
	}
	prev_home, had_home := os.lookup_env("HOME", context.allocator)
	defer {
		if had_home {
			_ = os.set_env("HOME", prev_home)
			delete(prev_home)
		}
	}
	_ = os.unset_env("KONBU_HOME")
	_ = os.set_env("HOME", "/tmp/konbu_fake_user")
	p2, err2 := resolve_paths(context.allocator)
	testing.expect_value(t, err2, Error.None)
	defer destroy_paths(&p2, context.allocator)
	testing.expect_value(t, p2.dictionary_file, "/tmp/konbu_fake_user/.config/konbu/dictionary.toml")
	testing.expect_value(t, p2.settings_file, "/tmp/konbu_fake_user/Library/Application Support/konbu/settings.json")
}

@(test)
test_learn_choices_setting_paths_and_delete :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-settings-choices-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)

	// Default learn_choices is true when file or key is missing.
	testing.expect_value(t, defaults().learn_choices, true)
	r_missing := load(sf, context.allocator)
	testing.expect_value(t, r_missing.status, Load_Status.Not_Found)
	testing.expect_value(t, r_missing.settings.learn_choices, true)

	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"live": true}`)) == nil)
	r_default := load(sf, context.allocator)
	testing.expect_value(t, r_default.status, Load_Status.Ok)
	testing.expect_value(t, r_default.settings.learn_choices, true)

	// Saving only .Learn_Choices = false preserves unrelated fields.
	want := r_default.settings
	want.learn_choices = false
	want.live = false
	merged, serr := save_fields(sf, want, {.Learn_Choices}, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, merged.learn_choices, false)
	testing.expect_value(t, merged.live, true)

	reloaded := load(sf, context.allocator)
	testing.expect_value(t, reloaded.status, Load_Status.Ok)
	testing.expect_value(t, reloaded.settings.learn_choices, false)
	testing.expect_value(t, reloaded.settings.live, true)

	// Paths include choices_file and choices_key alongside settings.json (covered by KONBU_HOME).
	p, perr := paths_for_dir(tmp_dir, context.allocator)
	testing.expect_value(t, perr, Error.None)
	defer destroy_paths(&p, context.allocator)
	testing.expect(t, strings.has_suffix(p.choices_file, "/choices.bin"))
	testing.expect(t, strings.has_suffix(p.choices_key, "/choices.key"))

	// Non-boolean learn_choices marks file .Broken and leaves it untouched.
	bad_json := `{"learn_choices": "no"}`
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)bad_json) == nil)
	r_bad := load(sf, context.allocator)
	testing.expect_value(t, r_bad.status, Load_Status.Broken)
	testing.expect_value(t, r_bad.settings.learn_choices, true)

	// delete_choice_record: atomically replaces choices.key with a new 16-byte key (0600) and deletes choices.bin.
	old_key := [16]u8{9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 1, 2, 3, 4, 5, 6}
	testing.expect(t, os.write_entire_file(p.choices_key, old_key[:]) == nil)
	testing.expect(t, os.write_entire_file(p.choices_file, transmute([]u8)string("KOC1dummy")) == nil)

	testing.expect_value(t, delete_choice_record(p.choices_key, p.choices_file, context.allocator), Error.None)
	testing.expect(t, !os.exists(p.choices_file), "choices.bin unlinked")
	testing.expect(t, os.exists(p.choices_key), "choices.key exists with new key")
	new_key, rkerr := os.read_entire_file_from_path(p.choices_key, context.allocator)
	testing.expect(t, rkerr == nil && len(new_key) == 16, "new key is 16 bytes")
	testing.expect(t, string(new_key) != string(old_key[:]), "new key differs from old key")
	delete(new_key)

	// Permissions of choices.key must be 0600.
	cpath, _ := strings.clone_to_cstring(p.choices_key, context.allocator)
	defer delete(cpath)
	st_buf: posix.stat_t
	testing.expect(t, posix.stat(cpath, &st_buf) == .OK)
	testing.expect_value(t, u32(transmute(u16)st_buf.st_mode) & 0o777, u32(0o600))

	// Deleting again when choices.bin does not exist still succeeds and rotates key again.
	testing.expect_value(t, delete_choice_record(p.choices_key, p.choices_file, context.allocator), Error.None)
	testing.expect(t, !os.exists(p.choices_file))
}

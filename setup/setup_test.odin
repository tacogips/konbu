#+test
#+build darwin
package setup

// Steps shared by `konbu setup` and the settings window, with fake macOS operations.

import "base:runtime"
import "core:strings"
import "core:testing"

@(private = "file")
APP :: "/Users/alice/Library/Input Methods/Konbu.app"

@(private = "file")
Fake :: struct {
	running, starts, open_ok, register_ok: bool,
	listed_after_register:                 bool,
	parent:                                TIS_Source_State,
	sources:                               [Source_Kind]TIS_Source_State,
	refuse:                                string,
	other_copy:                            string,
	log:                                   strings.Builder,
}

@(private = "file")
fake_state :: proc(f: ^Fake, id: string) -> TIS_Source_State {
	switch id {
	case KONBU_BUNDLE_ID:     return f.parent
	case INPUT_MODE_JAPANESE: return f.sources[.Romaji]
	case INPUT_MODE_KANA:     return f.sources[.Kana]
	}
	return .Unknown
}

@(private = "file")
fake_ops :: proc(f: ^Fake) -> Setup_Ops {
	return Setup_Ops{
		user = f,
		resolve_app_for_bundle_id = proc(user: rawptr, bundle_id: string, allocator: runtime.Allocator) -> string {
			return strings.clone((^Fake)(user).other_copy, allocator)
		},
		is_app_running = proc(user: rawptr, bundle_path, bundle_id: string) -> bool {
			return (^Fake)(user).running
		},
		open_app = proc(user: rawptr, bundle_path: string) -> (bool, i32) {
			f := (^Fake)(user)
			strings.write_string(&f.log, "open;")
			f.running = f.open_ok && f.starts
			return f.open_ok, 0 if f.open_ok else 7
		},
		register_bundle = proc(user: rawptr) -> (bool, i32) {
			f := (^Fake)(user)
			strings.write_string(&f.log, "register;")
			if !f.register_ok {
				return false, -50
			}
			if f.listed_after_register {
				f.parent = .Disabled
				f.sources = {.Romaji = .Disabled, .Kana = .Disabled}
			}
			return true, 0
		},
		source_state = proc(user: rawptr, id: string) -> TIS_Source_State {
			return fake_state((^Fake)(user), id)
		},
		enable_source = proc(user: rawptr, id: string) -> (bool, i32) {
			f := (^Fake)(user)
			strings.write_string(&f.log, id)
			strings.write_string(&f.log, ";")
			if id == f.refuse {
				return false, -4
			}
			return true, 0
		},
	}
}

@(test)
test_start_app_results :: proc(t: ^testing.T) {
	id := Setup_Identity{APP, KONBU_BUNDLE_ID}
	Case :: struct {
		fake: Fake,
		id:   Setup_Identity,
		want: Start_Result,
		code: i32,
		log:  string,
	}
	cases := [?]Case{
		{{running = true}, id, .Already_Running, 0, ""},
		{{}, {"", KONBU_BUNDLE_ID}, .No_Bundle, 0, ""},
		{{}, id, .Open_Failed, 7, "open;"},
		{{open_ok = true}, id, .Not_Seen, 0, "open;"},
		{{open_ok = true, starts = true}, id, .Started, 0, "open;"},
	}
	for &c in cases {
		defer strings.builder_destroy(&c.fake.log)
		res, code := start_app(fake_ops(&c.fake), c.id)
		testing.expect_value(t, res, c.want)
		testing.expect_value(t, code, c.code)
		testing.expect_value(t, strings.to_string(c.fake.log), c.log)
	}
	no_ops, _ := start_app({}, id)
	testing.expect_value(t, no_ops, Start_Result.Unavailable)
}

@(test)
test_add_source_touches_only_its_own_source :: proc(t: ^testing.T) {
	id := Setup_Identity{APP, KONBU_BUNDLE_ID}
	Case :: struct {
		fake: Fake,
		kind: Source_Kind,
		want: Source_Result,
		log:  string,
	}
	PARENT :: KONBU_BUNDLE_ID + ";"
	cases := [?]Case{
		// Listed: no registration.
		{{parent = .Enabled, sources = {.Romaji = .Disabled, .Kana = .Disabled}}, .Romaji, .Requested, INPUT_MODE_JAPANESE + ";"},
		{{parent = .Disabled, sources = {.Romaji = .Disabled, .Kana = .Disabled}}, .Kana, .Requested, PARENT + INPUT_MODE_KANA + ";"},
		{{parent = .Enabled, sources = {.Romaji = .Enabled, .Kana = .Disabled}}, .Romaji, .Already_Enabled, ""},
		// Not listed: registers first.
		{{register_ok = true, listed_after_register = true}, .Kana, .Requested, "register;" + PARENT + INPUT_MODE_KANA + ";"},
		{{register_ok = true}, .Kana, .Not_Listed, "register;"},
		{{}, .Romaji, .Register_Failed, "register;"},
		// Refusals.
		{{parent = .Disabled, sources = {.Romaji = .Disabled, .Kana = .Disabled}, refuse = KONBU_BUNDLE_ID}, .Romaji, .Parent_Refused, PARENT},
		{{parent = .Enabled, sources = {.Romaji = .Disabled, .Kana = .Disabled}, refuse = INPUT_MODE_KANA}, .Kana, .Refused, INPUT_MODE_KANA + ";"},
	}
	for &c, i in cases {
		defer strings.builder_destroy(&c.fake.log)
		res, _ := add_source(fake_ops(&c.fake), id, c.kind)
		testing.expectf(t, res == c.want, "case %d: got %v, want %v", i, res, c.want)
		testing.expectf(t, strings.to_string(c.fake.log) == c.log, "case %d: calls %q", i, strings.to_string(c.fake.log))
	}
}

@(test)
test_read_state_changes_nothing :: proc(t: ^testing.T) {
	f := Fake{running = true, sources = {.Romaji = .Enabled, .Kana = .Disabled}, other_copy = "/tmp/Konbu.app"}
	defer strings.builder_destroy(&f.log)
	st := read_state(fake_ops(&f), {APP, KONBU_BUNDLE_ID}, context.allocator)
	defer delete(st.shadow_path)
	testing.expect(t, st.has_bundle && st.running)
	testing.expect_value(t, st.sources, f.sources)
	testing.expect_value(t, st.shadow_path, "/tmp/Konbu.app")
	testing.expect_value(t, strings.to_string(f.log), "")

	outside := read_state(fake_ops(&f), {"", KONBU_BUNDLE_ID}, context.allocator)
	testing.expect(t, !outside.has_bundle && !outside.running)
	testing.expect_value(t, outside.shadow_path, "")
}

@(test)
test_setup_incomplete :: proc(t: ^testing.T) {
	done := Setup_State{has_bundle = true, running = true, sources = {.Romaji = .Not_Listed, .Kana = .Enabled}}
	testing.expect(t, !setup_incomplete(done, false), "one input source is enough")
	testing.expect(t, setup_incomplete(done, true), "model missing")
	stopped := done
	stopped.running = false
	testing.expect(t, setup_incomplete(stopped, false), "not running")
	none := done
	none.sources[.Kana] = .Disabled
	testing.expect(t, setup_incomplete(none, false), "no input source")
}

@(test)
test_settings_window_is_not_the_input_method :: proc(t: ^testing.T) {
	testing.expect(t, is_input_method_program(APP + "/Contents/MacOS/konbu"))
	testing.expect(t, !is_input_method_program(APP + "/Contents/MacOS/konbu-ui"))
	testing.expect(t, !is_input_method_program(APP + "/Contents/MacOS/konbu-model"))
	testing.expect(t, is_input_method_program(""), "unknown counts as running")
}

@(test)
test_tis_helper_answers :: proc(t: ^testing.T) {
	Case :: struct {
		text:  string,
		value: i32,
		ok:    bool,
		state: TIS_Source_State,
	}
	cases := [?]Case{
		{"TIS 0\n", 0, true, .Not_Listed},
		{"TIS 1\n", 1, true, .Disabled},
		{"TIS 2\n", 2, true, .Enabled},
		{"TIS 3\n", 3, true, .Unknown},
		{"TIS -50\n", -50, true, .Unknown},
		{"", 0, false, .Unknown},
		{"TIS \n", 0, false, .Unknown},
		{"TIS x\n", 0, false, .Unknown},
		{"TIS 99999999999\n", 0, false, .Unknown},
	}
	for c in cases {
		value, ok := parse_tis_answer(c.text)
		testing.expectf(t, value == c.value && ok == c.ok, "%q: %v %v", c.text, value, ok)
		testing.expect_value(t, tis_state_of_answer(value, ok), c.state)
	}

	// Wrong calls of the helper make no system call.
	testing.expect_value(t, tis_helper_main({}), 2)
	testing.expect_value(t, tis_helper_main({"enable"}), 2)
	testing.expect_value(t, tis_helper_main({"register", "x"}), 2)

	// Programs which give no answer: missing, and ending without output.
	_, missing := ask_tis_helper("/no/such/program", "state", "x")
	testing.expect(t, !missing)
	_, silent := ask_tis_helper("/usr/bin/true", "state", "x")
	testing.expect(t, !silent)
	_, failed := ask_tis_helper("/usr/bin/false", "state", "x")
	testing.expect(t, !failed)
}

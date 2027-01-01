#+build darwin
package setup

// Input source calls for the settings window.
//
// Text Input Source Services are not thread safe, and a long-lived process can see an old list.
// So the worker thread of the window does not call them. It starts the same program once more
// with `--tis ACTION [ID]`, and that short process makes one call on its own main thread and
// prints `TIS <number>`: a TIS_Source_State for the two state actions, else the OSStatus.

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

TIS_HELPER_FLAG :: "--tis"

// Runs in the helper process. `args` are the arguments after TIS_HELPER_FLAG.
tis_helper_main :: proc(args: []string) -> int {
	action := args[0] if len(args) > 0 else ""
	id := args[1] if len(args) > 1 else ""
	value: i32
	switch {
	case action == "register" && len(args) == 1:
		_, value = darwin_register_bundle(nil)
	case action == "state" && len(args) == 2:
		value = i32(darwin_source_state(nil, id))
	case action == "state-now" && len(args) == 2:
		value = i32(darwin_source_state_now(nil, id))
	case action == "enable" && len(args) == 2:
		_, value = darwin_enable_source(nil, id)
	case:
		return 2
	}
	fmt.printfln("TIS %d", value)
	return 0
}

@(private)
parse_tis_answer :: proc(text: string) -> (value: i32, ok: bool) {
	line := strings.trim_space(text)
	if !strings.has_prefix(line, "TIS ") {
		return 0, false
	}
	n := strconv.parse_i64_of_base(line[len("TIS "):], 10) or_return
	if n < i64(min(i32)) || n > i64(max(i32)) {
		return 0, false
	}
	return i32(n), true
}

@(private)
tis_state_of_answer :: proc "contextless" (value: i32, ok: bool) -> TIS_Source_State {
	if !ok || value < 0 || value > i32(TIS_Source_State.Enabled) {
		return .Unknown
	}
	return TIS_Source_State(value)
}

@(private)
ask_tis_helper :: proc(helper, action, id: string) -> (value: i32, ok: bool) {
	if len(helper) == 0 {
		return 0, false
	}
	parts := [4]string{helper, TIS_HELPER_FLAG, action, id}
	argv: [5]cstring
	defer for a in argv { delete(a) }
	for p, i in parts {
		if len(p) == 0 {
			break // no ID
		}
		cs, err := strings.clone_to_cstring(p)
		if err != nil {
			return 0, false
		}
		argv[i] = cs
	}

	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {
		return 0, false
	}
	pid, _ := spawn_child(argv[:], fds[1], false)
	_ = posix.close(fds[1])
	defer _ = posix.close(fds[0])
	if pid <= 0 {
		return 0, false
	}
	buf: [64]u8
	n := 0
	for n < len(buf) {
		got := posix.read(fds[0], raw_data(buf[n:]), uint(len(buf) - n))
		if got < 0 && posix.errno() == .EINTR {
			continue
		}
		if got <= 0 {
			break
		}
		n += int(got)
	}
	code, waited := wait_child(pid)
	if !waited || code != 0 {
		return 0, false
	}
	return parse_tis_answer(string(buf[:n]))
}

// The same operations as darwin_setup_ops, but safe on a worker thread. The window downloads
// models with its own manager, so there is no fetch_model.
window_setup_ops :: proc(ctx: ^Darwin_Setup_Ctx) -> Setup_Ops {
	status :: proc(user: rawptr, action, id: string) -> (bool, i32) {
		value, ok := ask_tis_helper((^Darwin_Setup_Ctx)(user).tis_helper, action, id)
		if !ok {
			return false, -1
		}
		return value == 0, value
	}
	ops := darwin_setup_ops(ctx)
	ops.fetch_model = nil
	ops.register_bundle = proc(user: rawptr) -> (bool, i32) {
		return status(user, "register", "")
	}
	ops.source_state = proc(user: rawptr, source_id: string) -> TIS_Source_State {
		return tis_state_of_answer(ask_tis_helper((^Darwin_Setup_Ctx)(user).tis_helper, "state", source_id))
	}
	ops.source_state_now = proc(user: rawptr, source_id: string) -> TIS_Source_State {
		return tis_state_of_answer(ask_tis_helper((^Darwin_Setup_Ctx)(user).tis_helper, "state-now", source_id))
	}
	ops.enable_source = proc(user: rawptr, source_id: string) -> (bool, i32) {
		return status(user, "enable", source_id)
	}
	return ops
}

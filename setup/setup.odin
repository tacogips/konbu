package setup

// Decisions and steps of the first setup, shared by `konbu setup` (app/konbu) and the
// セットアップ page of the settings window (app/konbu-ui). Every system call goes through
// `Setup_Ops`, so tests exercise each path without touching real input sources, System
// Settings, ~/Library or the network. The texts belong to the two callers.

import "base:runtime"

// The same identifiers as in `imk`, which the settings window must not import. `app/konbu`
// imports both and compares them at compile time.
KONBU_BUNDLE_ID         :: "dev.tacogips.inputmethod.konbu"
KONBU_DEV_BUNDLE_ID     :: "dev.tacogips.inputmethod.konbu.dev"
INPUT_MODE_JAPANESE     :: "dev.tacogips.inputmethod.konbu.Japanese"
INPUT_MODE_KANA         :: "dev.tacogips.inputmethod.konbu.Kana"
INPUT_MODE_DEV_JAPANESE :: "dev.tacogips.inputmethod.konbu.dev.Japanese"
INPUT_MODE_DEV_KANA     :: "dev.tacogips.inputmethod.konbu.dev.Kana"

Setup_Identity :: struct {
	bundle_path: string,
	bundle_id:   string,
}

Bundle_Shadow_Status :: enum u8 {
	Match,
	Unresolved,
	Shadowed,
}

App_Launch_Action :: enum u8 {
	No_Bundle,
	Already_Running,
	Start_With_Open,
}

// Pure path normalizer stripping trailing slashes (preserving "/").
normalize_bundle_path :: proc "contextless" (p: string) -> string {
	s := p
	for len(s) > 1 && s[len(s) - 1] == '/' {
		s = s[:len(s) - 1]
	}
	return s
}

// Pure decision: does LaunchServices resolve the released bundle ID to another copy?
decide_bundle_shadow :: proc "contextless" (own_bundle_path, resolved_release_path: string) -> Bundle_Shadow_Status {
	own := normalize_bundle_path(own_bundle_path)
	res := normalize_bundle_path(resolved_release_path)
	if len(own) == 0 || len(res) == 0 {
		return .Unresolved
	}
	if own == res {
		return .Match
	}
	return .Shadowed
}

// Pure decision: should `konbu setup` start the installed app via `open`?
decide_app_launch :: proc "contextless" (own_bundle_path: string, is_running: bool) -> App_Launch_Action {
	if len(normalize_bundle_path(own_bundle_path)) == 0 {
		return .No_Bundle
	}
	if is_running {
		return .Already_Running
	}
	return .Start_With_Open
}

// Pure helper returning parent and mode TIS source IDs matching `bundle_id`.
setup_source_ids :: proc "contextless" (bundle_id: string) -> (parent_id, romaji_id, kana_id: string) {
	if bundle_id == KONBU_DEV_BUNDLE_ID {
		return KONBU_DEV_BUNDLE_ID, INPUT_MODE_DEV_JAPANESE, INPUT_MODE_DEV_KANA
	}
	return KONBU_BUNDLE_ID, INPUT_MODE_JAPANESE, INPUT_MODE_KANA
}

TIS_Source_State :: enum u8 {
	Not_Listed,
	Disabled,
	Enabled,
	Unknown, // only in the settings window, when its helper process gave no answer
}

Source_Setup_Action :: enum u8 {
	Fail_Not_Listed,
	Request_Enable,
	Already_Listed_Enabled,
}

// Pure decision: how should `konbu setup` handle one target input source?
// Never disables or toggles a source off/on: TISDisableInputSource + TISEnableInputSource
// does not persist to com.apple.inputsources or change macOS's input menu.
decide_source_setup :: proc "contextless" (state: TIS_Source_State) -> Source_Setup_Action {
	switch state {
	case .Not_Listed, .Unknown:
		return .Fail_Not_Listed
	case .Disabled:
		return .Request_Enable
	case .Enabled:
		return .Already_Listed_Enabled
	}
	return .Fail_Not_Listed
}

Setup_Progress_Proc :: #type proc(user: rawptr, stage: string, percent: int)

Setup_Ops :: struct {
	user: rawptr,

	resolve_app_for_bundle_id:   proc(user: rawptr, bundle_id: string, allocator: runtime.Allocator) -> string,
	is_app_running:              proc(user: rawptr, bundle_path: string, bundle_id: string) -> bool,
	open_app:                    proc(user: rawptr, bundle_path: string) -> (ok: bool, err_code: i32),
	register_bundle:             proc(user: rawptr) -> (ok: bool, err_code: i32),
	source_state:                proc(user: rawptr, source_id: string) -> TIS_Source_State,
	// Optional: one look without waiting for a fresh registration to appear. Nil uses source_state.
	source_state_now:            proc(user: rawptr, source_id: string) -> TIS_Source_State,
	enable_source:               proc(user: rawptr, source_id: string) -> (ok: bool, err_code: i32),
	open_input_sources_settings: proc(user: rawptr) -> bool,
	model_installed:             proc(user: rawptr, models_dir: string, model_name: string) -> bool,
	fetch_model: proc(
		user: rawptr,
		model_name: string,
		models_dir: string,
		manifest_path: string,
		on_progress: Setup_Progress_Proc,
		progress_user: rawptr,
	) -> (exit_code: i32, err_msg: string),

	write_out: proc(user: rawptr, text: string),
	write_err: proc(user: rawptr, text: string),
	is_tty:    bool,
}

// ---- steps ----------------------------------------------------------------------------

Start_Result :: enum u8 {
	Started,
	Already_Running,
	No_Bundle,
	Unavailable,
	Open_Failed,
	Not_Seen, // `open` succeeded, but the app does not run: often the first-start question of macOS
}

// Second half of starting the app, after decide_app_launch said Start_With_Open.
open_and_confirm :: proc(ops: Setup_Ops, identity: Setup_Identity) -> (res: Start_Result, code: i32) {
	if ops.open_app == nil {
		return .Unavailable, 0
	}
	if ok, err := ops.open_app(ops.user, identity.bundle_path); !ok {
		return .Open_Failed, err
	}
	if ops.is_app_running != nil {
		parent_id, _, _ := setup_source_ids(identity.bundle_id)
		if !ops.is_app_running(ops.user, identity.bundle_path, parent_id) {
			return .Not_Seen, 0
		}
	}
	return .Started, 0
}

app_running :: proc(ops: Setup_Ops, identity: Setup_Identity) -> bool {
	parent_id, _, _ := setup_source_ids(identity.bundle_id)
	return ops.is_app_running != nil && ops.is_app_running(ops.user, identity.bundle_path, parent_id)
}

start_app :: proc(ops: Setup_Ops, identity: Setup_Identity) -> (res: Start_Result, code: i32) {
	switch decide_app_launch(identity.bundle_path, app_running(ops, identity)) {
	case .No_Bundle:
		return .No_Bundle, 0
	case .Already_Running:
		return .Already_Running, 0
	case .Start_With_Open:
	}
	return open_and_confirm(ops, identity)
}

Source_Result :: enum u8 {
	Requested, // macOS accepted the request; this does not prove that the input menu shows it
	Already_Enabled,
	Unavailable,
	Register_Failed,
	Parent_Refused,
	Not_Listed,
	Refused,
}

// Enables the input method itself when it is listed but off; its modes need that.
enable_parent :: proc(ops: Setup_Ops, identity: Setup_Identity) -> (ok: bool, code: i32) {
	if ops.source_state == nil || ops.enable_source == nil {
		return true, 0 // enable_source_id reports this
	}
	parent_id, _, _ := setup_source_ids(identity.bundle_id)
	if ops.source_state(ops.user, parent_id) != .Disabled {
		return true, 0
	}
	return ops.enable_source(ops.user, parent_id)
}

enable_source_id :: proc(ops: Setup_Ops, source_id: string) -> (res: Source_Result, code: i32) {
	if ops.source_state == nil || ops.enable_source == nil {
		return .Unavailable, 0
	}
	switch decide_source_setup(ops.source_state(ops.user, source_id)) {
	case .Fail_Not_Listed:
		return .Not_Listed, 0
	case .Already_Listed_Enabled:
		return .Already_Enabled, 0
	case .Request_Enable:
		if ok, err := ops.enable_source(ops.user, source_id); !ok {
			return .Refused, err
		}
	}
	return .Requested, 0
}

Source_Kind :: enum u8 {
	Romaji,
	Kana,
}

source_id_of :: proc "contextless" (identity: Setup_Identity, kind: Source_Kind) -> string {
	_, romaji_id, kana_id := setup_source_ids(identity.bundle_id)
	return romaji_id if kind == .Romaji else kana_id
}

@(private = "file")
look :: proc(ops: Setup_Ops, source_id: string) -> TIS_Source_State {
	if ops.source_state_now != nil {
		return ops.source_state_now(ops.user, source_id)
	}
	if ops.source_state != nil {
		return ops.source_state(ops.user, source_id)
	}
	return .Unknown
}

// Adds one input source: registers the bundle if macOS does not list the source yet, then
// requests enabling. Never touches the other input source.
add_source :: proc(ops: Setup_Ops, identity: Setup_Identity, kind: Source_Kind) -> (res: Source_Result, code: i32) {
	id := source_id_of(identity, kind)
	if st := look(ops, id); st == .Not_Listed || st == .Unknown {
		if ops.register_bundle == nil {
			return .Unavailable, 0
		}
		if ok, err := ops.register_bundle(ops.user); !ok {
			return .Register_Failed, err
		}
	}
	if ok, err := enable_parent(ops, identity); !ok {
		return .Parent_Refused, err
	}
	return enable_source_id(ops, id)
}

// ---- present state --------------------------------------------------------------------

Setup_State :: struct {
	has_bundle:  bool,
	running:     bool,
	sources:     [Source_Kind]TIS_Source_State,
	shadow_path: string, // other copy which macOS would start instead; owned, often empty
}

// Only reads. The caller deletes `shadow_path` with the same allocator.
read_state :: proc(ops: Setup_Ops, identity: Setup_Identity, allocator: runtime.Allocator) -> (st: Setup_State) {
	st.has_bundle = len(normalize_bundle_path(identity.bundle_path)) > 0
	st.running = st.has_bundle && app_running(ops, identity)
	for kind in Source_Kind {
		st.sources[kind] = look(ops, source_id_of(identity, kind))
	}
	st.shadow_path = shadowing_copy(ops, identity, allocator)
	return st
}

// Path of the other copy that the released bundle ID resolves to, or "". Owned by the caller.
shadowing_copy :: proc(ops: Setup_Ops, identity: Setup_Identity, allocator: runtime.Allocator) -> string {
	if ops.resolve_app_for_bundle_id == nil || len(normalize_bundle_path(identity.bundle_path)) == 0 {
		return ""
	}
	resolved := ops.resolve_app_for_bundle_id(ops.user, KONBU_BUNDLE_ID, allocator)
	if decide_bundle_shadow(identity.bundle_path, resolved) == .Shadowed {
		return resolved
	}
	if len(resolved) > 0 {
		delete(resolved, allocator)
	}
	return ""
}

// Is there something left to do? One enabled input source is enough: many people want only one.
setup_incomplete :: proc "contextless" (st: Setup_State, model_missing: bool) -> bool {
	any_source := st.sources[.Romaji] == .Enabled || st.sources[.Kana] == .Enabled
	return !st.running || !any_source || model_missing
}

// An app bundle holds three programs under one bundle ID. Only `konbu` is the input method;
// an open settings window (`konbu-ui`) must not count as a running Konbu. An unknown path counts.
is_input_method_program :: proc "contextless" (exe_path: string) -> bool {
	if len(exe_path) == 0 {
		return true
	}
	start := 0
	for i in 0 ..< len(exe_path) {
		if exe_path[i] == '/' {
			start = i + 1
		}
	}
	return exe_path[start:] == "konbu"
}

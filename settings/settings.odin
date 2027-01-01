package settings

// Settings file reader, atomic writer, and path resolver (design 4.3).
//
// File location:
//   - When KONBU_HOME is set and non-empty: <KONBU_HOME>/settings.json
//   - Otherwise: <HOME>/Library/Application Support/konbu/settings.json
//
// Semantics:
//   - Missing file returns defaults() with status .Not_Found and writes nothing.
//   - Unreadable, syntactically broken, non-object, or type/enum-invalid JSON returns
//     defaults() with status .Broken and NEVER overwrites the file.
//   - Saving refuses to overwrite an existing file that cannot be read (I/O error).
//   - Saving via `save_fields` merges only the requested fields onto the latest readable
//     file on disk, preserving unrelated known fields written by other writers and
//     preserving unknown top-level JSON values losslessly (exact raw JSON lexemes,
//     including integers outside i64 range).
//   - Writes are atomic (sibling temp file + fsync + close + rename).

import "base:runtime"
import "core:crypto"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"

Model_Choice :: enum u8 {
	Genmai_90M,  // "genmai-90M" (default)
	Genmai_310M, // "genmai-310M" (more accurate, more memory)
	None,        // "none"
}

// Retired model names accepted during load for automatic migration to genmai-90M.
Legacy_Model :: enum u8 {
	None,
	Zenz_V3_5_XSmall,    // "zenz-v3.5-xsmall"
	Nagamochi_V1_Stage2, // "nagamochi-v1-stage2"
}

Punctuation :: enum u8 {
	Kuten_Touten, // "kuten_touten" -> "、。" (default)
	Comma_Period, // "comma_period" -> "，．"
	Kuten_Period, // "kuten_period" -> "、．"
	Comma_Touten, // "comma_touten" -> "，。"
	Ascii_Comma_Touten, // ,。
	Ascii_Comma_Period, // ,．
	Kuten_Ascii_Period, // 、.
	Comma_Ascii_Period, // ，.
	Ascii_Comma_Ascii_Period, // ,.
}

Latin_Keys :: enum u8 {
	Event, // "event" (default; event's character)
	US,    // "us" (key code and Shift read as a US keyboard)
}

DEFAULT_CONTEXT_RANGE :: u16(80)
MIN_CONTEXT_RANGE     :: u16(1)
MAX_CONTEXT_RANGE     :: u16(200)

Context_Range_Kind :: enum u8 {
	Chars, // whole number of characters per side in [1, 200]
	Line,  // "line": whole line on both sides to line break
}

Context_Range :: struct {
	kind:  Context_Range_Kind,
	chars: u16,
}

Settings :: struct {
	live:                bool,
	model:               Model_Choice,
	auto_download_model: bool, // serialized as JSON key "auto_download_model" (default true)
	use_context:         bool, // serialized as JSON key "context"
	context_range:       Context_Range, // serialized as JSON key "context_range" (1..200 or "line")
	punctuation:         Punctuation,
	latin_keys:          Latin_Keys, // serialized as JSON key "latin_keys" ("event" or "us")
	space_after_english: bool, // serialized as JSON key "space_after_english" (default true)
	predict:             bool, // serialized as JSON key "predict" (default true)
	learn_choices:       bool, // serialized as JSON key "learn_choices" (default true)
	keys:                Key_Map, // serialized as JSON key "keys" (only actions differing from defaults)
}

Field :: enum u8 {
	Live,
	Model,
	Auto_Download_Model,
	Context,
	Context_Range,
	Punctuation,
	Latin_Keys,
	Space_After_English,
	Predict,
	Keys,
	Learn_Choices,
}

Fields :: bit_set[Field; u16]

ALL_FIELDS :: Fields{.Live, .Model, .Auto_Download_Model, .Context, .Context_Range, .Punctuation, .Latin_Keys, .Space_After_English, .Predict, .Keys, .Learn_Choices}

Paths :: struct {
	data_dir:        string,
	settings_file:   string,
	models_dir:      string,
	dictionary_file: string, // ~/.config/konbu/dictionary.toml (or <KONBU_HOME>/dictionary.toml)
	choices_file:    string,
	choices_key:     string,
}

Load_Status :: enum u8 {
	Ok,
	Not_Found,
	Broken,
}

Load_Result :: struct {
	settings:              Settings,
	status:                Load_Status,
	legacy_model:          Legacy_Model,
	invalid_context_range: bool,
	invalid_keys:          bool,
	mod_time:              time.Time,
	has_mtime:             bool,
}

Error :: enum u8 {
	None,
	Invalid_Argument,
	No_Home,
	IO_Failed,
	Allocation,
}

default_context_range :: proc "contextless" () -> Context_Range {
	return Context_Range{kind = .Chars, chars = DEFAULT_CONTEXT_RANGE}
}

context_range_chars :: proc "contextless" (n: int) -> (Context_Range, bool) {
	if n < int(MIN_CONTEXT_RANGE) || n > int(MAX_CONTEXT_RANGE) {
		return default_context_range(), false
	}
	return Context_Range{kind = .Chars, chars = u16(n)}, true
}

context_range_line :: proc "contextless" () -> Context_Range {
	return Context_Range{kind = .Line}
}

context_range_valid :: proc "contextless" (cr: Context_Range) -> bool {
	switch cr.kind {
	case .Chars:
		return cr.chars >= MIN_CONTEXT_RANGE && cr.chars <= MAX_CONTEXT_RANGE
	case .Line:
		return true
	}
	return false
}

defaults :: proc "contextless" () -> Settings {
	return Settings{
		live                = true,
		model               = .Genmai_90M,
		auto_download_model = true,
		use_context         = true,
		context_range       = default_context_range(),
		punctuation         = .Kuten_Touten,
		latin_keys          = .Event,
		space_after_english = true,
		predict             = true,
		learn_choices       = true,
		keys                = default_keys(),
	}
}

model_name :: proc "contextless" (m: Model_Choice) -> string {
	switch m {
	case .Genmai_90M:
		return "genmai-90M"
	case .Genmai_310M:
		return "genmai-310M"
	case .None:
		return "none"
	}
	return "genmai-90M"
}

parse_model :: proc "contextless" (s: string) -> (Model_Choice, bool) {
	switch s {
	case "genmai-90M":
		return .Genmai_90M, true
	case "genmai-310M":
		return .Genmai_310M, true
	case "none":
		return .None, true
	}
	return .Genmai_90M, false
}

legacy_model_name :: proc "contextless" (m: Legacy_Model) -> string {
	switch m {
	case .None:
		return ""
	case .Zenz_V3_5_XSmall:
		return "zenz-v3.5-xsmall"
	case .Nagamochi_V1_Stage2:
		return "nagamochi-v1-stage2"
	}
	return ""
}

parse_legacy_model :: proc "contextless" (s: string) -> (Legacy_Model, bool) {
	switch s {
	case "zenz-v3.5-xsmall":
		return .Zenz_V3_5_XSmall, true
	case "nagamochi-v1-stage2":
		return .Nagamochi_V1_Stage2, true
	}
	return .None, false
}

punctuation_name :: proc "contextless" (p: Punctuation) -> string {
	switch p {
	case .Kuten_Touten:
		return "kuten_touten"
	case .Comma_Period:
		return "comma_period"
	case .Kuten_Period:
		return "kuten_period"
	case .Comma_Touten:
		return "comma_touten"
	case .Ascii_Comma_Touten:
		return "ascii_comma_touten"
	case .Ascii_Comma_Period:
		return "ascii_comma_period"
	case .Kuten_Ascii_Period:
		return "kuten_ascii_period"
	case .Comma_Ascii_Period:
		return "comma_ascii_period"
	case .Ascii_Comma_Ascii_Period:
		return "ascii_comma_ascii_period"
	}
	return "kuten_touten"
}

punctuation_label :: proc "contextless" (p: Punctuation) -> string {
	switch p {
	case .Kuten_Touten:
		return "、。"
	case .Comma_Period:
		return "，．"
	case .Kuten_Period:
		return "、．"
	case .Comma_Touten:
		return "，。"
	case .Ascii_Comma_Touten:
		return ",。"
	case .Ascii_Comma_Period:
		return ",．"
	case .Kuten_Ascii_Period:
		return "、."
	case .Comma_Ascii_Period:
		return "，."
	case .Ascii_Comma_Ascii_Period:
		return ",."
	}
	return "、。"
}

parse_punctuation :: proc "contextless" (s: string) -> (Punctuation, bool) {
	switch s {
	case "kuten_touten":
		return .Kuten_Touten, true
	case "comma_period":
		return .Comma_Period, true
	case "kuten_period":
		return .Kuten_Period, true
	case "comma_touten":
		return .Comma_Touten, true
	case "ascii_comma_touten":
		return .Ascii_Comma_Touten, true
	case "ascii_comma_period":
		return .Ascii_Comma_Period, true
	case "kuten_ascii_period":
		return .Kuten_Ascii_Period, true
	case "comma_ascii_period":
		return .Comma_Ascii_Period, true
	case "ascii_comma_ascii_period":
		return .Ascii_Comma_Ascii_Period, true
	}
	return .Kuten_Touten, false
}

latin_keys_name :: proc "contextless" (lk: Latin_Keys) -> string {
	switch lk {
	case .Event:
		return "event"
	case .US:
		return "us"
	}
	return "event"
}

parse_latin_keys :: proc "contextless" (s: string) -> (Latin_Keys, bool) {
	switch s {
	case "event":
		return .Event, true
	case "us":
		return .US, true
	}
	return .Event, false
}

// paths_for_dir constructs owned Paths rooted at `data_dir`.
// Caller owns the returned strings and must free them with `destroy_paths`.
paths_for_dir :: proc(data_dir: string, allocator := context.allocator) -> (Paths, Error) {
	if len(data_dir) == 0 || allocator.procedure == nil {
		return {}, .Invalid_Argument
	}
	cleaned := strings.trim_right(data_dir, "/")
	if len(cleaned) == 0 {
		cleaned = "/"
	}
	dd, err1 := strings.clone(cleaned, allocator)
	if err1 != nil {
		return {}, .Allocation
	}
	sf, err2 := filepath.join({dd, "settings.json"}, allocator)
	if err2 != nil {
		delete(dd, allocator)
		return {}, .Allocation
	}
	md, err3 := filepath.join({dd, "models"}, allocator)
	if err3 != nil {
		delete(sf, allocator)
		delete(dd, allocator)
		return {}, .Allocation
	}
	df, err4 := filepath.join({dd, "dictionary.toml"}, allocator)
	if err4 != nil {
		delete(md, allocator)
		delete(sf, allocator)
		delete(dd, allocator)
		return {}, .Allocation
	}
	cf, err5 := filepath.join({dd, "choices.bin"}, allocator)
	if err5 != nil {
		delete(df, allocator)
		delete(md, allocator)
		delete(sf, allocator)
		delete(dd, allocator)
		return {}, .Allocation
	}
	ck, err6 := filepath.join({dd, "choices.key"}, allocator)
	if err6 != nil {
		delete(cf, allocator)
		delete(df, allocator)
		delete(md, allocator)
		delete(sf, allocator)
		delete(dd, allocator)
		return {}, .Allocation
	}
	return Paths{
		data_dir        = dd,
		settings_file   = sf,
		models_dir      = md,
		dictionary_file = df,
		choices_file    = cf,
		choices_key     = ck,
	}, .None
}

// resolve_paths is the single source of truth for konbu runtime paths (design 4.3).
// When KONBU_HOME is set and non-empty, it replaces Application Support/konbu and ~/.config/konbu.
resolve_paths :: proc(allocator := context.allocator) -> (Paths, Error) {
	if allocator.procedure == nil {
		return {}, .Invalid_Argument
	}
	konbu_home, kh_ok := os.lookup_env("KONBU_HOME", allocator)
	if kh_ok {
		defer delete(konbu_home, allocator)
		trimmed := strings.trim_space(konbu_home)
		if len(trimmed) > 0 {
			return paths_for_dir(trimmed, allocator)
		}
	}

	home, h_ok := os.lookup_env("HOME", allocator)
	if !h_ok {
		return {}, .No_Home
	}
	defer delete(home, allocator)
	trimmed_home := strings.trim_space(home)
	if len(trimmed_home) == 0 {
		return {}, .No_Home
	}

	app_dir, jerr := filepath.join({trimmed_home, "Library", "Application Support", "konbu"}, allocator)
	if jerr != nil {
		return {}, .Allocation
	}
	defer delete(app_dir, allocator)
	p, perr := paths_for_dir(app_dir, allocator)
	if perr != .None {
		return {}, perr
	}
	cfg_dict, derr := filepath.join({trimmed_home, ".config", "konbu", "dictionary.toml"}, allocator)
	if derr != nil {
		destroy_paths(&p, allocator)
		return {}, .Allocation
	}
	delete(p.dictionary_file, allocator)
	p.dictionary_file = cfg_dict
	return p, .None
}

destroy_paths :: proc(p: ^Paths, allocator := context.allocator) {
	if p == nil {
		return
	}
	if len(p.data_dir) > 0 {
		delete(p.data_dir, allocator)
	}
	if len(p.settings_file) > 0 {
		delete(p.settings_file, allocator)
	}
	if len(p.models_dir) > 0 {
		delete(p.models_dir, allocator)
	}
	if len(p.dictionary_file) > 0 {
		delete(p.dictionary_file, allocator)
	}
	if len(p.choices_file) > 0 {
		delete(p.choices_file, allocator)
	}
	if len(p.choices_key) > 0 {
		delete(p.choices_key, allocator)
	}
	p^ = {}
}

file_mtime :: proc(path: string) -> (time.Time, bool) {
	if len(path) == 0 {
		return {}, false
	}
	mt, err := os.modification_time_by_path(path)
	if err != nil {
		return {}, false
	}
	return mt, true
}

// File_Stamp captures filesystem identity and modification metadata for a regular file
// without reading its contents (used to detect model weights appearance, replacement,
// repair, or removal across activations).
File_Stamp :: struct {
	exists:     bool,
	size:       i64,
	mtime_sec:  i64,
	mtime_nsec: i64,
	dev:        u64,
	ino:        u64,
}

file_stamp :: proc(path: string) -> File_Stamp {
	if len(path) == 0 || strings.index_byte(path, 0) >= 0 {
		return {}
	}
	stack_buf: [1024]u8
	cpath: cstring
	heap_cpath: cstring
	defer if heap_cpath != nil {
		delete(heap_cpath, context.allocator)
	}
	if len(path) < len(stack_buf) {
		copy(stack_buf[:len(path)], transmute([]u8)path)
		stack_buf[len(path)] = 0
		cpath = cstring(&stack_buf[0])
	} else {
		var_c, cerr := strings.clone_to_cstring(path, context.allocator)
		if cerr != nil {
			return {}
		}
		heap_cpath = var_c
		cpath = var_c
	}
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK {
		return {}
	}
	if !posix.S_ISREG(st.st_mode) {
		return {}
	}
	return File_Stamp{
		exists     = true,
		size       = i64(st.st_size),
		mtime_sec  = i64(st.st_mtim.tv_sec),
		mtime_nsec = i64(st.st_mtim.tv_nsec),
		dev        = u64(st.st_dev),
		ino        = u64(st.st_ino),
	}
}

@(private = "file")
parse_context_range_raw :: proc(raw: string, allocator: runtime.Allocator) -> (Context_Range, bool) {
	if len(raw) == 0 {
		return default_context_range(), false
	}
	if raw[0] == '"' {
		s, sok := parse_string_raw(raw, allocator)
		if !sok {
			return default_context_range(), false
		}
		defer delete(s, allocator)
		if s == "line" {
			return context_range_line(), true
		}
		return default_context_range(), false
	}
	// Must be a whole decimal integer in 1..=200 (no sign, decimal point, exponent, or leading zero).
	if len(raw) > 3 || raw[0] < '1' || raw[0] > '9' {
		return default_context_range(), false
	}
	val := 0
	for i := 0; i < len(raw); i += 1 {
		b := raw[i]
		if b < '0' || b > '9' {
			return default_context_range(), false
		}
		val = val * 10 + int(b - '0')
	}
	return context_range_chars(val)
}

@(private = "file")
parse_settings_members :: proc(members: []Raw_Member, strict: bool, allocator: runtime.Allocator) -> (Settings, Legacy_Model, bool, bool, bool) {
	cfg := defaults()
	legacy := Legacy_Model.None
	invalid_ctx_range := false
	invalid_keys := false
	for m in members {
		switch m.key {
		case "live":
			b, ok := parse_bool_raw(m.raw_value)
			if !ok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.live = b
		case "model":
			s, sok := parse_string_raw(m.raw_value, allocator)
			if !sok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			defer delete(s, allocator)
			if mv, mok := parse_model(s); mok {
				cfg.model = mv
				legacy = .None
			} else if lm, lok := parse_legacy_model(s); lok {
				cfg.model = .Genmai_90M
				legacy = lm
			} else {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
		case "auto_download_model":
			b, ok := parse_bool_raw(m.raw_value)
			if !ok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.auto_download_model = b
		case "context":
			b, ok := parse_bool_raw(m.raw_value)
			if !ok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.use_context = b
		case "context_range":
			cr, ok := parse_context_range_raw(m.raw_value, allocator)
			if !ok {
				// Wrong context_range falls back to default (80) with a note and is not overwritten until save.
				cfg.context_range = default_context_range()
				invalid_ctx_range = true
				continue
			}
			cfg.context_range = cr
			invalid_ctx_range = false
		case "punctuation":
			s, sok := parse_string_raw(m.raw_value, allocator)
			if !sok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			defer delete(s, allocator)
			pv, pok := parse_punctuation(s)
			if !pok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.punctuation = pv
		case "latin_keys":
			s, sok := parse_string_raw(m.raw_value, allocator)
			if !sok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			defer delete(s, allocator)
			lk, lkok := parse_latin_keys(s)
			if !lkok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.latin_keys = lk
		case "space_after_english":
			b, ok := parse_bool_raw(m.raw_value)
			if !ok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.space_after_english = b
		case "predict":
			b, ok := parse_bool_raw(m.raw_value)
			if !ok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.predict = b
		case "learn_choices":
			b, ok := parse_bool_raw(m.raw_value)
			if !ok {
				if strict { return defaults(), .None, false, false, false }
				continue
			}
			cfg.learn_choices = b
		case "keys":
			km, bad_k := parse_keys_raw(m.raw_value, allocator)
			cfg.keys = km
			invalid_keys = bad_k
		}
	}
	return cfg, legacy, invalid_ctx_range, invalid_keys, true
}

@(private = "file")
Read_State :: enum u8 {
	Ok,
	Not_Found,
	IO_Error,
	Allocation,
}

@(private = "file")
read_file_strict :: proc(path: string, allocator: runtime.Allocator) -> (data: []u8, state: Read_State) {
	if strings.index_byte(path, 0) >= 0 {
		return nil, .IO_Error
	}
	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return nil, .Allocation
	}
	defer delete(cpath, allocator)

	fd: posix.FD = -1
	for {
		fd = posix.open(cpath, {})
		if fd < 0 && posix.errno() == .EINTR {
			continue
		}
		break
	}
	if fd < 0 {
		if posix.errno() == .ENOENT {
			return nil, .Not_Found
		}
		return nil, .IO_Error
	}
	defer _ = posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		return nil, .IO_Error
	}
	if posix.S_ISDIR(st.st_mode) {
		return nil, .IO_Error
	}

	buf := make([dynamic]u8, 0, int(max(st.st_size, 0)), allocator)
	defer delete(buf)

	tmp: [4096]u8
	for {
		n := posix.read(fd, raw_data(tmp[:]), len(tmp))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return nil, .IO_Error
		}
		if n == 0 {
			break
		}
		if _, aerr := append(&buf, ..tmp[:int(n)]); aerr != nil {
			return nil, .Allocation
		}
	}

	out, merr := make([]u8, len(buf), allocator)
	if merr != nil {
		return nil, .Allocation
	}
	if len(buf) > 0 {
		copy(out, buf[:])
	}
	return out, .Ok
}

// load reads and parses `path`. Missing files return defaults with .Not_Found.
// Broken or invalid files return defaults with .Broken and are NEVER overwritten.
load :: proc(path: string, allocator := context.allocator) -> Load_Result {
	res := Load_Result{
		settings = defaults(),
		status   = .Not_Found,
	}
	if len(path) == 0 || allocator.procedure == nil {
		res.status = .Broken
		return res
	}

	fi, serr := os.stat(path, allocator)
	if serr != nil {
		if serr == os.General_Error.Not_Exist {
			return res
		}
		res.status = .Broken
		return res
	}
	res.mod_time = fi.modification_time
	res.has_mtime = true
	is_dir := fi.type == .Directory
	os.file_info_delete(fi, allocator)
	if is_dir {
		res.status = .Broken
		return res
	}

	data, rstate := read_file_strict(path, allocator)
	if rstate != .Ok {
		res.status = .Not_Found if rstate == .Not_Found else .Broken
		return res
	}
	defer delete(data, allocator)

	members, mok := parse_top_level_object(data, allocator)
	if !mok {
		res.status = .Broken
		return res
	}
	defer destroy_raw_members(&members, allocator)

	cfg, legacy, invalid_ctx_range, invalid_keys, ok := parse_settings_members(members[:], true, allocator)
	if !ok {
		res.status = .Broken
		return res
	}
	res.settings = cfg
	res.legacy_model = legacy
	res.invalid_context_range = invalid_ctx_range
	res.invalid_keys = invalid_keys
	res.status = .Ok
	return res
}

@(private = "file")
settings_valid :: proc "contextless" (s: Settings) -> bool {
	switch s.model {
	case .Genmai_90M, .Genmai_310M, .None:
	case:
		return false
	}
	if !context_range_valid(s.context_range) {
		return false
	}
	switch s.punctuation {
	case .Kuten_Touten, .Comma_Period, .Kuten_Period, .Comma_Touten,
	     .Ascii_Comma_Touten, .Ascii_Comma_Period, .Kuten_Ascii_Period, .Comma_Ascii_Period, .Ascii_Comma_Ascii_Period:
	case:
		return false
	}
	switch s.latin_keys {
	case .Event, .US:
	case:
		return false
	}
	if !key_map_valid(s.keys) {
		return false
	}
	return true
}

@(private = "file")
write_all_fd :: proc(fd: posix.FD, bytes: []u8) -> bool {
	off := 0
	for off < len(bytes) {
		rem := len(bytes) - off
		n := posix.write(fd, raw_data(bytes[off:]), uint(rem))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		if n == 0 {
			return false
		}
		off += int(n)
	}
	return true
}

@(private = "file")
write_atomic :: proc(path: string, content: []u8, allocator: runtime.Allocator) -> Error {
	if strings.index_byte(path, 0) >= 0 {
		return .Invalid_Argument
	}
	dir := filepath.dir(path)
	if len(dir) > 0 && dir != "." {
		merr := os.make_directory_all(dir)
		if merr != nil && merr != os.General_Error.Exist {
			return .IO_Failed
		}
	}

	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return .Allocation
	}
	defer delete(cpath, allocator)

	pid := posix.getpid()
	tick := time.tick_now()._nsec
	for attempt in 0 ..< 16 {
		tmp_name := fmt.aprintf(".settings.tmp.%d.%d.%d", pid, tick, attempt, allocator = allocator)
		defer delete(tmp_name, allocator)
		tmp_path, jerr := filepath.join({dir, tmp_name}, allocator)
		if jerr != nil {
			return .Allocation
		}
		defer delete(tmp_path, allocator)
		ctmp, tcerr := strings.clone_to_cstring(tmp_path, allocator)
		if tcerr != nil {
			return .Allocation
		}
		defer delete(ctmp, allocator)

		fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL}, {.IRUSR, .IWUSR, .IRGRP, .IROTH})
		if fd < 0 {
			if posix.errno() == .EEXIST {
				continue
			}
			return .IO_Failed
		}

		write_ok := write_all_fd(fd, content)
		sync_ok := write_ok && (posix.fsync(fd) == .OK)
		close_ok := posix.close(fd) == .OK
		if !write_ok || !sync_ok || !close_ok {
			_ = posix.unlink(ctmp)
			return .IO_Failed
		}
		if posix.rename(ctmp, cpath) != 0 {
			_ = posix.unlink(ctmp)
			return .IO_Failed
		}
		return .None
	}
	return .IO_Failed
}

// save_fields merges only `fields` from `s` into the latest readable document at `path`
// and replaces it atomically, preserving unrelated known fields and preserving unknown
// top-level JSON values losslessly. Refuses to overwrite an existing file that cannot be read.
save_fields :: proc(path: string, s: Settings, fields: Fields, allocator := context.allocator) -> (merged: Settings, err: Error) {
	if len(path) == 0 || allocator.procedure == nil || !settings_valid(s) || strings.index_byte(path, 0) >= 0 {
		return defaults(), .Invalid_Argument
	}

	existing_bytes, rstate := read_file_strict(path, allocator)
	switch rstate {
	case .IO_Error:
		return defaults(), .IO_Failed
	case .Allocation:
		return defaults(), .Allocation
	case .Not_Found, .Ok:
	}
	defer if existing_bytes != nil {
		delete(existing_bytes, allocator)
	}

	members: [dynamic]Raw_Member
	has_members := false
	defer if has_members {
		destroy_raw_members(&members, allocator)
	}

	base := defaults()
	if rstate == .Ok {
		parsed, pok := parse_top_level_object(existing_bytes, allocator)
		if pok {
			members = parsed
			has_members = true
			base, _, _, _, _ = parse_settings_members(members[:], false, allocator)
		}
	}

	merged = base
	if .Live in fields                { merged.live = s.live }
	if .Model in fields               { merged.model = s.model }
	if .Auto_Download_Model in fields { merged.auto_download_model = s.auto_download_model }
	if .Context in fields             { merged.use_context = s.use_context }
	if .Context_Range in fields       { merged.context_range = s.context_range }
	if .Punctuation in fields         { merged.punctuation = s.punctuation }
	if .Latin_Keys in fields          { merged.latin_keys = s.latin_keys }
	if .Space_After_English in fields { merged.space_after_english = s.space_after_english }
	if .Predict in fields             { merged.predict = s.predict }
	if .Learn_Choices in fields       { merged.learn_choices = s.learn_choices }
	if .Keys in fields                { merged.keys = s.keys }

	Out_Entry :: struct {
		key:       string,
		raw_value: string,
	}
	out_entries := make([dynamic]Out_Entry, 0, len(members) + 12, allocator)
	defer delete(out_entries)

	existing_keys_raw := ""
	has_existing_keys_raw := false
	if has_members {
		for m in members {
			if m.key == "live" || m.key == "model" || m.key == "auto_download_model" || m.key == "context" || m.key == "context_range" ||
			   m.key == "punctuation" || m.key == "latin_keys" || m.key == "space_after_english" || m.key == "predict" || m.key == "learn_choices" {
				continue
			}
			if m.key == "keys" {
				existing_keys_raw = m.raw_value
				has_existing_keys_raw = true
				continue
			}
			if _, aerr := append(&out_entries, Out_Entry{key = m.key, raw_value = m.raw_value}); aerr != nil {
				return defaults(), .Allocation
			}
		}
	}

	model_json := fmt.aprintf("\"%s\"", model_name(merged.model), allocator = allocator)
	defer delete(model_json, allocator)
	punct_json := fmt.aprintf("\"%s\"", punctuation_name(merged.punctuation), allocator = allocator)
	defer delete(punct_json, allocator)
	latin_keys_json := fmt.aprintf("\"%s\"", latin_keys_name(merged.latin_keys), allocator = allocator)
	defer delete(latin_keys_json, allocator)
	ctx_range_json: string
	if merged.context_range.kind == .Line {
		ctx_range_json = fmt.aprintf("\"line\"", allocator = allocator)
	} else {
		ctx_range_json = fmt.aprintf("%d", merged.context_range.chars, allocator = allocator)
	}
	defer delete(ctx_range_json, allocator)

	keys_json_owned := ""
	defer if len(keys_json_owned) > 0 {
		delete(keys_json_owned, allocator)
	}
	if .Keys in fields {
		kj, has_diff, kok := format_keys_diff_json(merged.keys, allocator)
		if !kok {
			return defaults(), .Allocation
		}
		if has_diff {
			keys_json_owned = kj
			if _, aerr := append(&out_entries, Out_Entry{key = "keys", raw_value = keys_json_owned}); aerr != nil {
				return defaults(), .Allocation
			}
		}
	} else if has_existing_keys_raw {
		if _, aerr := append(&out_entries, Out_Entry{key = "keys", raw_value = existing_keys_raw}); aerr != nil {
			return defaults(), .Allocation
		}
	}

	known := [10]Out_Entry{
		{key = "live",                raw_value = "true" if merged.live else "false"},
		{key = "model",               raw_value = model_json},
		{key = "auto_download_model", raw_value = "true" if merged.auto_download_model else "false"},
		{key = "context",             raw_value = "true" if merged.use_context else "false"},
		{key = "context_range",       raw_value = ctx_range_json},
		{key = "punctuation",         raw_value = punct_json},
		{key = "latin_keys",          raw_value = latin_keys_json},
		{key = "space_after_english", raw_value = "true" if merged.space_after_english else "false"},
		{key = "predict",             raw_value = "true" if merged.predict else "false"},
		{key = "learn_choices",       raw_value = "true" if merged.learn_choices else "false"},
	}
	for k in known {
		if _, aerr := append(&out_entries, k); aerr != nil {
			return defaults(), .Allocation
		}
	}

	slice.sort_by(out_entries[:], proc(a, b: Out_Entry) -> bool {
		return a.key < b.key
	})

	sb, berr := strings.builder_make(0, 256, allocator)
	if berr != nil {
		return defaults(), .Allocation
	}
	defer strings.builder_destroy(&sb)

	if _, werr := strings.write_string(&sb, "{\n"); werr != nil {
		return defaults(), .Allocation
	}
	for ent, idx in out_entries {
		if _, werr := strings.write_string(&sb, "  "); werr != nil {
			return defaults(), .Allocation
		}
		if !write_json_string(&sb, ent.key) {
			return defaults(), .Allocation
		}
		if _, werr := strings.write_string(&sb, ": "); werr != nil {
			return defaults(), .Allocation
		}
		if _, werr := strings.write_string(&sb, ent.raw_value); werr != nil {
			return defaults(), .Allocation
		}
		if idx + 1 < len(out_entries) {
			if _, werr := strings.write_string(&sb, ",\n"); werr != nil {
				return defaults(), .Allocation
			}
		} else {
			if _, werr := strings.write_byte(&sb, '\n'); werr != nil {
				return defaults(), .Allocation
			}
		}
	}
	if _, werr := strings.write_string(&sb, "}\n"); werr != nil {
		return defaults(), .Allocation
	}

	werr := write_atomic(path, sb.buf[:], allocator)
	if werr != .None {
		return defaults(), werr
	}
	return merged, .None
}

// save writes all canonical fields of `s` atomically to `path`, preserving unknown
// top-level JSON fields losslessly and refusing to overwrite an unreadable file.
save :: proc(path: string, s: Settings, allocator := context.allocator) -> Error {
	_, err := save_fields(path, s, ALL_FIELDS, allocator)
	return err
}

// delete_choice_record atomically replaces `choices_key_path` with a new 16-byte random key
// (mode 0600, O_EXCL|O_NOFOLLOW temp + fsync + rename) and then unlinks `choices_file_path`
// (design-docs/own-choices.md §9). Any existing choices.bin becomes unreadable from the first step on, and the
// input method adopts the new key and drops its in-memory record on the next activation or save.
delete_choice_record :: proc(choices_key_path: string, choices_file_path: string, allocator := context.allocator) -> Error {
	if len(choices_key_path) == 0 || len(choices_file_path) == 0 || allocator.procedure == nil ||
	   strings.index_byte(choices_key_path, 0) >= 0 || strings.index_byte(choices_file_path, 0) >= 0 {
		return .Invalid_Argument
	}
	dir := filepath.dir(choices_key_path)
	if len(dir) > 0 && dir != "." {
		if merr := os.make_directory_all(dir); merr != nil && merr != os.General_Error.Exist {
			return .IO_Failed
		}
	}

	ckey, kcerr := strings.clone_to_cstring(choices_key_path, allocator)
	if kcerr != nil {
		return .Allocation
	}
	defer delete(ckey, allocator)

	new_key: [16]u8
	crypto.rand_bytes(new_key[:])

	pid := posix.getpid()
	tick := time.tick_now()._nsec
	replaced := false
	for attempt in 0 ..< 32 {
		tmp_name := fmt.aprintf(".choices.key.tmp.%d.%d.%d", pid, tick, attempt, allocator = allocator)
		defer delete(tmp_name, allocator)
		tmp_path, jerr := filepath.join({dir, tmp_name}, allocator)
		if jerr != nil {
			return .Allocation
		}
		defer delete(tmp_path, allocator)
		ctmp, tcerr := strings.clone_to_cstring(tmp_path, allocator)
		if tcerr != nil {
			return .Allocation
		}
		defer delete(ctmp, allocator)

		fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW}, {.IRUSR, .IWUSR})
		if fd < 0 {
			if posix.errno() == .EEXIST {
				continue
			}
			return .IO_Failed
		}
		write_ok := write_all_fd(fd, new_key[:])
		sync_ok := write_ok && (posix.fsync(fd) == .OK)
		close_ok := posix.close(fd) == .OK
		if !write_ok || !sync_ok || !close_ok {
			_ = posix.unlink(ctmp)
			return .IO_Failed
		}
		if posix.rename(ctmp, ckey) != 0 {
			_ = posix.unlink(ctmp)
			return .IO_Failed
		}
		replaced = true
		break
	}
	if !replaced {
		return .IO_Failed
	}

	cbin, bcerr := strings.clone_to_cstring(choices_file_path, allocator)
	if bcerr != nil {
		return .Allocation
	}
	defer delete(cbin, allocator)
	if posix.unlink(cbin) != .OK {
		e := posix.errno()
		if e != .ENOENT {
			return .IO_Failed
		}
	}
	return .None
}

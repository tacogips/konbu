package model_fetch

// Safe cleanup planner and executor for certainly unused model files (S14-model-cleanup).
// Shared by `cmd/konbu-model clean` and the `app/konbu-ui` Models page so both show and
// delete the exact same list.
//
// Invariants:
//   - Only inspects and touches paths strictly inside `models_dir`.
//   - Never follows symlinks (lstat / O_NOFOLLOW checked on every directory and file).
//   - Explicit allowlist only: files konbu did not create, licence/notice texts, and settings
//     files are never listed or deleted.
//   - Chosen model weights (which hold both Metal and CPU fallback sections) are never listed.
//   - Non-chosen installed manifest models' weights are never listed by general clean; they
//     are listed only when explicitly named by the user.
//   - Downloaded source files of a manifest model are listed only when its konbu.weights
//     passes full metadata + tokenizer verification (and source_sha256 match).
//   - Retired models (zenz-v3.5-xsmall, nagamochi-v1-stage2) are listed by general clean.
//   - Running downloads (active flock on .staging-*.lock) and open models (active LOCK_SH on
//     konbu.weights) are left alone, with re-verification immediately before each unlink.
//   - Failures in the middle are reported and never corrupt or leave an installed model unusable.

import "base:runtime"
import "core:c"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"

when ODIN_OS == .Darwin {
	foreign import clean_libc "system:System"
} else {
	foreign import clean_libc "system:c"
}

@(private = "file", default_calling_convention = "c")
foreign clean_libc {
	@(link_name = "flock")
	clean_flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private = "file")
CLEAN_LOCK_EX :: c.int(0x02)
@(private = "file")
CLEAN_LOCK_NB :: c.int(0x04)
@(private = "file")
CLEAN_LOCK_UN :: c.int(0x08)

@(private = "file")
MAX_STAGING_WALK_DEPTH :: 8

Clean_Reason :: enum u8 {
	Verified_Model_Source,
	Stale_Download_Leftover,
	Retired_Model_File,
	Named_Unused_Model_File,
}

clean_reason_label :: proc "contextless" (r: Clean_Reason) -> string {
	switch r {
	case .Verified_Model_Source:
		return "verified model source"
	case .Stale_Download_Leftover:
		return "stale download leftover"
	case .Retired_Model_File:
		return "retired model file"
	case .Named_Unused_Model_File:
		return "named unused model"
	}
	return "unused model file"
}

format_clean_bytes :: proc(n: u64, allocator := context.allocator) -> string {
	if n >= 1_000_000_000 {
		return fmt.aprintf("%.2f GB", f64(n) / 1_000_000_000.0, allocator = allocator)
	}
	if n >= 1_000_000 {
		return fmt.aprintf("%.1f MB", f64(n) / 1_000_000.0, allocator = allocator)
	}
	if n >= 1_000 {
		return fmt.aprintf("%.1f KB", f64(n) / 1_000.0, allocator = allocator)
	}
	return fmt.aprintf("%d B", n, allocator = allocator)
}

Clean_Item :: struct {
	rel_path:   string,
	abs_path:   string,
	model_name: string,
	size:       u64,
	reason:     Clean_Reason,
	is_dir:     bool,
	is_weights: bool,
}

Clean_Skip :: struct {
	model_name: string,
	reason:     string,
}

Clean_Plan :: struct {
	allocator:   runtime.Allocator,
	models_dir:  string,
	items:       [dynamic]Clean_Item,
	skips:       [dynamic]Clean_Skip,
	total_bytes: u64,
	err_msg:     string,
	ok:          bool,
}

Clean_Options :: struct {
	models_dir:    string,
	manifest_path: string,
	chosen_model:  string, // e.g. "genmai-90M", "genmai-310M", "none", or ""
	named_model:   string, // optional: explicitly named non-chosen model to remove
	converters:    []Converter_Entry,
}

Clean_Failure :: struct {
	rel_path: string,
	err_msg:  string,
}

Clean_Delete_Result :: struct {
	allocator:     runtime.Allocator,
	deleted_count: int,
	deleted_bytes: u64,
	failures:      [dynamic]Clean_Failure,
	ok:            bool,
}

destroy_clean_plan :: proc(p: ^Clean_Plan) {
	if p == nil {
		return
	}
	al := p.allocator
	if al.procedure != nil {
		delete(p.models_dir, al)
		for it in p.items {
			delete(it.rel_path, al)
			delete(it.abs_path, al)
			delete(it.model_name, al)
		}
		delete(p.items)
		for sk in p.skips {
			delete(sk.model_name, al)
			delete(sk.reason, al)
		}
		delete(p.skips)
		delete(p.err_msg, al)
	}
	p^ = {}
}

destroy_clean_delete_result :: proc(r: ^Clean_Delete_Result) {
	if r == nil {
		return
	}
	al := r.allocator
	if al.procedure != nil {
		for f in r.failures {
			delete(f.rel_path, al)
			delete(f.err_msg, al)
		}
		delete(r.failures)
	}
	r^ = {}
}

@(private = "file")
Retired_Model_Spec :: struct {
	name:         string,
	source_files: []string,
}

@(private = "file")
RETIRED_ZENZ_FILES := [5]string{
	"model.safetensors",
	"config.json",
	"tokenizer_config.json",
	"vocab.json",
	"merges.txt",
}

@(private = "file")
RETIRED_NAGAMOCHI_FILES := [6]string{
	"model.safetensors",
	"config.json",
	"tokenizer_config.json",
	"tokenizer.json",
	"modeling_rwkv7.py",
	"configuration_rwkv7.py",
}

@(private = "file")
retired_models :: proc() -> [2]Retired_Model_Spec {
	return [2]Retired_Model_Spec{
		{name = "zenz-v3.5-xsmall", source_files = RETIRED_ZENZ_FILES[:]},
		{name = "nagamochi-v1-stage2", source_files = RETIRED_NAGAMOCHI_FILES[:]},
	}
}

@(private = "file")
find_retired_model :: proc(name: string) -> (Retired_Model_Spec, bool) {
	for spec in retired_models() {
		if spec.name == name {
			return spec, true
		}
	}
	return {}, false
}

// read_chosen_model_from_settings reads the active model choice from a settings.json file
// without mutating it. Missing, broken, or retired values safely fall back to "genmai-90M".
read_chosen_model_from_settings :: proc(settings_path: string, allocator := context.allocator) -> string {
	default_model := "genmai-90M"
	if len(settings_path) == 0 || strings.index_byte(settings_path, 0) >= 0 {
		return strings.clone(default_model, allocator)
	}
	data, rerr := os.read_entire_file_from_path(settings_path, allocator)
	if rerr != nil {
		return strings.clone(default_model, allocator)
	}
	defer delete(data, allocator)

	val, jerr := json.parse(data, .JSON, true, allocator)
	if jerr != .None {
		return strings.clone(default_model, allocator)
	}
	defer json.destroy_value(val, allocator)

	root, is_obj := val.(json.Object)
	if !is_obj {
		return strings.clone(default_model, allocator)
	}
	mv, ok_m := root["model"].(json.String)
	if !ok_m {
		return strings.clone(default_model, allocator)
	}
	s := string(mv)
	switch s {
	case "genmai-90M", "genmai-310M", "none":
		return strings.clone(s, allocator)
	case "zenz-v3.5-xsmall", "nagamochi-v1-stage2":
		return strings.clone(default_model, allocator)
	case:
		return strings.clone(default_model, allocator)
	}
}

@(private = "file")
is_safe_component :: proc(name: string) -> bool {
	if len(name) == 0 || name == "." || name == ".." {
		return false
	}
	for i := 0; i < len(name); i += 1 {
		b := name[i]
		if b == '/' || b == '\\' || b == 0 {
			return false
		}
	}
	return true
}

@(private = "file")
is_protected_filename :: proc(name: string, allocator: runtime.Allocator) -> bool {
	lower, err := strings.to_lower(name, allocator)
	if err != nil {
		return true
	}
	defer delete(lower, allocator)
	if lower == "settings.json" {
		return true
	}
	if strings.contains(lower, "license") ||
	   strings.contains(lower, "licence") ||
	   strings.contains(lower, "notice") ||
	   strings.contains(lower, "copying") ||
	   strings.contains(lower, "cc-by") {
		return true
	}
	return false
}

@(private)
Path_Kind :: enum u8 {
	Missing,
	Regular,
	Directory,
	Symlink,
	Other,
}

@(private)
lstat_path :: proc(path: string, allocator: runtime.Allocator) -> (kind: Path_Kind, size: u64) {
	if len(path) == 0 || strings.index_byte(path, 0) >= 0 {
		return .Other, 0
	}
	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return .Other, 0
	}
	defer delete(cpath, allocator)

	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK {
		if posix.errno() == .ENOENT || posix.errno() == .ENOTDIR {
			return .Missing, 0
		}
		return .Other, 0
	}
	if posix.S_ISLNK(st.st_mode) {
		return .Symlink, 0
	}
	if posix.S_ISDIR(st.st_mode) {
		return .Directory, 0
	}
	if posix.S_ISREG(st.st_mode) {
		return .Regular, u64(max(st.st_size, 0))
	}
	return .Other, 0
}

@(private = "file")
is_file_flock_busy :: proc(path: string, allocator: runtime.Allocator) -> bool {
	if len(path) == 0 || strings.index_byte(path, 0) >= 0 {
		return true
	}
	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return true
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {.NOFOLLOW, .CLOEXEC})
	if fd < 0 {
		e := posix.errno()
		if e == .ENOENT {
			return false
		}
		// Symlink (ELOOP) or unreadable file: treat conservatively as busy/untouchable.
		return true
	}
	defer {
		_ = clean_flock(fd, CLEAN_LOCK_UN)
		_ = posix.close(fd)
	}

	if clean_flock(fd, CLEAN_LOCK_EX | CLEAN_LOCK_NB) != 0 {
		e := posix.errno()
		if e == .EWOULDBLOCK || e == .EAGAIN {
			return true
		}
	}
	return false
}

@(private = "file")
has_active_download_lock :: proc(model_dir: string, allocator: runtime.Allocator) -> bool {
	kind, _ := lstat_path(model_dir, allocator)
	if kind != .Directory {
		return false
	}
	entries, derr := os.read_all_directory_by_path(model_dir, allocator)
	if derr != nil {
		return true // Conservative: if directory cannot be read, do not touch it.
	}
	defer os.file_info_slice_delete(entries, allocator)

	for ent in entries {
		if !strings.has_prefix(ent.name, ".staging-") || !strings.has_suffix(ent.name, ".lock") {
			continue
		}
		lock_path, lerr := filepath.join({model_dir, ent.name}, allocator)
		if lerr != nil {
			return true
		}
		defer delete(lock_path, allocator)
		lkind, _ := lstat_path(lock_path, allocator)
		if lkind != .Regular {
			continue
		}
		if is_file_flock_busy(lock_path, allocator) {
			return true
		}
	}
	return false
}

@(private = "file")
is_model_weights_open :: proc(model_dir: string, allocator: runtime.Allocator) -> bool {
	wpath, jerr := filepath.join({model_dir, "konbu.weights"}, allocator)
	if jerr != nil {
		return true
	}
	defer delete(wpath, allocator)
	kind, _ := lstat_path(wpath, allocator)
	if kind == .Missing {
		return false
	}
	if kind != .Regular {
		return true
	}
	return is_file_flock_busy(wpath, allocator)
}

// verify_weights_source_sha checks that the 32-byte source_sha256 field in the konbu.weights
// header (bytes 112..144) matches the manifest's .safetensors file SHA-256 when present.
@(private = "file")
verify_weights_source_sha :: proc(model_dir: string, entry: Model_Entry, allocator: runtime.Allocator) -> bool {
	expected_sha := ""
	for f in entry.files {
		if strings.has_suffix(f.name, ".safetensors") {
			expected_sha = f.sha256
			break
		}
	}
	if len(expected_sha) != 64 {
		return true
	}

	wpath, jerr := filepath.join({model_dir, "konbu.weights"}, allocator)
	if jerr != nil {
		return false
	}
	defer delete(wpath, allocator)
	cpath, cerr := strings.clone_to_cstring(wpath, allocator)
	if cerr != nil {
		return false
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {.NOFOLLOW, .CLOEXEC})
	if fd < 0 {
		return false
	}
	defer _ = posix.close(fd)

	hdr: [144]u8
	got := 0
	for got < len(hdr) {
		n := posix.read(fd, &hdr[got], uint(len(hdr) - got))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		if n == 0 {
			return false
		}
		got += int(n)
	}

	sha_bytes := hdr[112:144]
	all_zero := true
	for b in sha_bytes {
		if b != 0 {
			all_zero = false
			break
		}
	}
	if all_zero {
		return false
	}

	hx := hex.encode(sha_bytes, allocator)
	defer delete(hx, allocator)
	got_hex := strings.to_lower(string(hx), allocator)
	defer delete(got_hex, allocator)
	exp_hex := strings.to_lower(expected_sha, allocator)
	defer delete(exp_hex, allocator)
	return got_hex == exp_hex
}

@(private = "file")
append_plan_item :: proc(
	plan: ^Clean_Plan,
	rel_path, abs_path, model_name: string,
	size: u64,
	reason: Clean_Reason,
	is_dir := false,
	is_weights := false,
) -> bool {
	al := plan.allocator
	r_s, e1 := strings.clone(rel_path, al)
	a_s, e2 := strings.clone(abs_path, al)
	m_s, e3 := strings.clone(model_name, al)
	if e1 != nil || e2 != nil || e3 != nil {
		delete(r_s, al)
		delete(a_s, al)
		delete(m_s, al)
		return false
	}
	if _, aerr := append(&plan.items, Clean_Item{
		rel_path   = r_s,
		abs_path   = a_s,
		model_name = m_s,
		size       = size,
		reason     = reason,
		is_dir     = is_dir,
		is_weights = is_weights,
	}); aerr != nil {
		delete(r_s, al)
		delete(a_s, al)
		delete(m_s, al)
		return false
	}
	if plan.total_bytes <= max(u64) - size {
		plan.total_bytes += size
	} else {
		plan.total_bytes = max(u64)
	}
	return true
}

@(private = "file")
append_plan_skip :: proc(plan: ^Clean_Plan, model_name, reason: string) {
	al := plan.allocator
	m_s, e1 := strings.clone(model_name, al)
	r_s, e2 := strings.clone(reason, al)
	if e1 != nil || e2 != nil {
		delete(m_s, al)
		delete(r_s, al)
		return
	}
	if _, aerr := append(&plan.skips, Clean_Skip{model_name = m_s, reason = r_s}); aerr != nil {
		delete(m_s, al)
		delete(r_s, al)
	}
}

@(private = "file")
collect_staging_dir_files :: proc(
	plan: ^Clean_Plan,
	model_name: string,
	rel_dir: string,
	abs_dir: string,
	depth: int,
) -> (found_any: bool) {
	if depth > MAX_STAGING_WALK_DEPTH {
		return false
	}
	al := plan.allocator
	entries, derr := os.read_all_directory_by_path(abs_dir, al)
	if derr != nil {
		return false
	}
	defer os.file_info_slice_delete(entries, al)

	for ent in entries {
		if !is_safe_component(ent.name) {
			continue
		}
		if is_protected_filename(ent.name, al) {
			continue
		}
		child_abs, j1 := filepath.join({abs_dir, ent.name}, al)
		if j1 != nil {
			continue
		}
		defer delete(child_abs, al)
		child_rel := fmt.aprintf("%s/%s", rel_dir, ent.name, allocator = al)
		defer delete(child_rel, al)

		ckind, csize := lstat_path(child_abs, al)
		#partial switch ckind {
		case .Regular:
			if append_plan_item(plan, child_rel, child_abs, model_name, csize, .Stale_Download_Leftover) {
				found_any = true
			}
		case .Directory:
			if collect_staging_dir_files(plan, model_name, child_rel, child_abs, depth + 1) {
				found_any = true
			} else {
				// Empty nested directory inside stale staging.
				if append_plan_item(plan, child_rel, child_abs, model_name, 0, .Stale_Download_Leftover, is_dir = true) {
					found_any = true
				}
			}
		case .Symlink:
			// Never follow or list symlinks.
		}
	}
	return found_any
}

@(private = "file")
collect_stale_staging :: proc(plan: ^Clean_Plan, model_name, model_dir: string) {
	al := plan.allocator
	entries, derr := os.read_all_directory_by_path(model_dir, al)
	if derr != nil {
		return
	}
	defer os.file_info_slice_delete(entries, al)

	for ent in entries {
		if !strings.has_prefix(ent.name, ".staging-") || !is_safe_component(ent.name) {
			continue
		}
		abs_p, jerr := filepath.join({model_dir, ent.name}, al)
		if jerr != nil {
			continue
		}
		defer delete(abs_p, al)
		rel_p := fmt.aprintf("%s/%s", model_name, ent.name, allocator = al)
		defer delete(rel_p, al)

		kind, sz := lstat_path(abs_p, al)
		if strings.has_suffix(ent.name, ".lock") {
			if kind == .Regular && !is_file_flock_busy(abs_p, al) {
				_ = append_plan_item(plan, rel_p, abs_p, model_name, sz, .Stale_Download_Leftover)
			}
			continue
		}
		if kind == .Directory {
			has_files := collect_staging_dir_files(plan, model_name, rel_p, abs_p, 0)
			if !has_files {
				_ = append_plan_item(plan, rel_p, abs_p, model_name, 0, .Stale_Download_Leftover, is_dir = true)
			}
		} else if kind == .Regular && !is_protected_filename(ent.name, al) {
			_ = append_plan_item(plan, rel_p, abs_p, model_name, sz, .Stale_Download_Leftover)
		}
	}
}

@(private = "file")
collect_allowlisted_sources :: proc(
	plan: ^Clean_Plan,
	model_name, model_dir: string,
	file_names: []string,
	reason: Clean_Reason,
) {
	al := plan.allocator
	source_dir, jerr := filepath.join({model_dir, "source"}, al)
	if jerr != nil {
		return
	}
	defer delete(source_dir, al)

	skind, _ := lstat_path(source_dir, al)
	if skind == .Symlink {
		append_plan_skip(plan, model_name, "source directory is a symlink")
		return
	}
	if skind != .Directory {
		return
	}

	for fname in file_names {
		if !is_safe_component(fname) || is_protected_filename(fname, al) {
			continue
		}
		fpath, fjerr := filepath.join({source_dir, fname}, al)
		if fjerr != nil {
			continue
		}
		defer delete(fpath, al)
		fkind, fsz := lstat_path(fpath, al)
		if fkind != .Regular {
			continue
		}
		rel_p := fmt.aprintf("%s/source/%s", model_name, fname, allocator = al)
		defer delete(rel_p, al)
		_ = append_plan_item(plan, rel_p, fpath, model_name, fsz, reason)
	}
}

@(private = "file")
collect_manifest_sources :: proc(
	plan: ^Clean_Plan,
	entry: Model_Entry,
	model_dir: string,
	reason: Clean_Reason,
) {
	al := plan.allocator
	names, merr := make([]string, len(entry.files), al)
	if merr != nil {
		return
	}
	defer delete(names, al)
	for f, idx in entry.files {
		names[idx] = f.name
	}
	collect_allowlisted_sources(plan, entry.name, model_dir, names, reason)
}

@(private = "file")
collect_retired_model :: proc(plan: ^Clean_Plan, spec: Retired_Model_Spec) {
	al := plan.allocator
	model_dir, jerr := filepath.join({plan.models_dir, spec.name}, al)
	if jerr != nil {
		return
	}
	defer delete(model_dir, al)

	mkind, _ := lstat_path(model_dir, al)
	if mkind == .Missing {
		return
	}
	if mkind == .Symlink {
		append_plan_skip(plan, spec.name, "directory is a symlink")
		return
	}
	if mkind != .Directory {
		return
	}
	if has_active_download_lock(model_dir, al) {
		append_plan_skip(plan, spec.name, "download in progress")
		return
	}
	if is_model_weights_open(model_dir, al) {
		append_plan_skip(plan, spec.name, "model is currently open")
		return
	}

	collect_stale_staging(plan, spec.name, model_dir)
	collect_allowlisted_sources(plan, spec.name, model_dir, spec.source_files, .Retired_Model_File)

	wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, al)
	if wjerr == nil {
		defer delete(wpath, al)
		wkind, wsz := lstat_path(wpath, al)
		if wkind == .Regular {
			rel_w := fmt.aprintf("%s/konbu.weights", spec.name, allocator = al)
			defer delete(rel_w, al)
			_ = append_plan_item(plan, rel_w, wpath, spec.name, wsz, .Retired_Model_File, is_weights = true)
		}
	}
}

@(private = "file")
plan_fail :: proc(plan: ^Clean_Plan, msg: string) {
	al := plan.allocator
	delete(plan.err_msg, al)
	plan.err_msg = msg
	plan.ok = false
}

// plan_clean builds the exact, deterministic list of certainly unused files inside
// `opts.models_dir` without deleting or modifying anything on disk.
plan_clean :: proc(opts: Clean_Options, allocator := context.allocator) -> Clean_Plan {
	plan := Clean_Plan{
		allocator = allocator,
	}
	if allocator.procedure == nil || len(opts.models_dir) == 0 || strings.index_byte(opts.models_dir, 0) >= 0 {
		plan_fail(&plan, strings.clone("invalid models directory", allocator))
		return plan
	}
	md, mderr := strings.clone(strings.trim_right(opts.models_dir, "/"), allocator)
	if mderr != nil {
		plan_fail(&plan, strings.clone("out of memory", allocator))
		return plan
	}
	if len(md) == 0 {
		delete(md, allocator)
		md = strings.clone("/", allocator)
	}
	plan.models_dir = md

	manifest_path := opts.manifest_path if len(opts.manifest_path) > 0 else "models/models.json"
	entries, mok := load_all_models(manifest_path, allocator)
	if !mok {
		plan_fail(&plan, fmt.aprintf("cannot load model manifest %s", manifest_path, allocator = allocator))
		return plan
	}
	defer destroy_model_entries(entries, allocator)

	// Normalize chosen model (retired names map to genmai-90M, matching settings.load).
	chosen := opts.chosen_model
	if chosen == "zenz-v3.5-xsmall" || chosen == "nagamochi-v1-stage2" {
		chosen = "genmai-90M"
	}

	// Check models_dir with lstat so a symlinked models_dir itself is never followed
	// (symlinked parent directories such as `.raven/models` still lstat as .Directory).
	md_kind, _ := lstat_path(plan.models_dir, allocator)
	if md_kind == .Symlink {
		plan_fail(&plan, fmt.aprintf("refusing to follow symlinked models directory: %s", plan.models_dir, allocator = allocator))
		return plan
	}
	if md_kind != .Missing && md_kind != .Directory {
		plan_fail(&plan, fmt.aprintf("models path is not a directory: %s", plan.models_dir, allocator = allocator))
		return plan
	}

	// If named_model is specified, validate it strictly before inspecting anything.
	if len(opts.named_model) > 0 {
		if !is_safe_component(opts.named_model) {
			plan_fail(&plan, fmt.aprintf("invalid model name %q", opts.named_model, allocator = allocator))
			return plan
		}
		if len(chosen) > 0 && chosen != "none" && opts.named_model == chosen {
			plan_fail(&plan, fmt.aprintf("refusing to delete chosen model %q; switch model in settings first", opts.named_model, allocator = allocator))
			return plan
		}

		if rspec, is_ret := find_retired_model(opts.named_model); is_ret {
			if md_kind == .Directory {
				collect_retired_model(&plan, rspec)
			}
		} else {
			found_idx := -1
			for e, idx in entries {
				if e.name == opts.named_model {
					found_idx = idx
					break
				}
			}
			if found_idx < 0 {
				plan_fail(&plan, fmt.aprintf("unknown model %q (not in manifest or retired list)", opts.named_model, allocator = allocator))
				return plan
			}
			entry := entries[found_idx]
			if md_kind == .Directory {
				model_dir, jerr := filepath.join({plan.models_dir, entry.name}, allocator)
				if jerr != nil {
					plan_fail(&plan, strings.clone("out of memory", allocator))
					return plan
				}
				defer delete(model_dir, allocator)

				mkind, _ := lstat_path(model_dir, allocator)
				if mkind == .Symlink {
					append_plan_skip(&plan, entry.name, "directory is a symlink")
				} else if mkind == .Directory {
					if has_active_download_lock(model_dir, allocator) {
						append_plan_skip(&plan, entry.name, "download in progress")
					} else if is_model_weights_open(model_dir, allocator) {
						append_plan_skip(&plan, entry.name, "model is currently open")
					} else {
						collect_stale_staging(&plan, entry.name, model_dir)
						collect_manifest_sources(&plan, entry, model_dir, .Named_Unused_Model_File)
						wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, allocator)
						if wjerr == nil {
							defer delete(wpath, allocator)
							wkind, wsz := lstat_path(wpath, allocator)
							if wkind == .Regular {
								rel_w := fmt.aprintf("%s/konbu.weights", entry.name, allocator = allocator)
								defer delete(rel_w, allocator)
								_ = append_plan_item(&plan, rel_w, wpath, entry.name, wsz, .Named_Unused_Model_File, is_weights = true)
							}
						}
					}
				}
			}
		}

		slice.sort_by(plan.items[:], proc(a, b: Clean_Item) -> bool {
			return a.rel_path < b.rel_path
		})
		plan.ok = true
		return plan
	}

	// General cleanup: empty plan if models_dir does not exist yet.
	if md_kind == .Missing {
		plan.ok = true
		return plan
	}

	// 1. Current manifest models: stale download leftovers + verified source files only.
	//    Weights of current models are NEVER listed in general cleanup.
	for entry in entries {
		if !is_safe_component(entry.name) {
			continue
		}
		model_dir, jerr := filepath.join({plan.models_dir, entry.name}, allocator)
		if jerr != nil {
			continue
		}
		defer delete(model_dir, allocator)

		mkind, _ := lstat_path(model_dir, allocator)
		if mkind == .Missing {
			continue
		}
		if mkind == .Symlink {
			append_plan_skip(&plan, entry.name, "directory is a symlink")
			continue
		}
		if mkind != .Directory {
			continue
		}
		if has_active_download_lock(model_dir, allocator) {
			append_plan_skip(&plan, entry.name, "download in progress")
			continue
		}

		collect_stale_staging(&plan, entry.name, model_dir)

		wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, allocator)
		if wjerr != nil {
			continue
		}
		defer delete(wpath, allocator)
		wkind, _ := lstat_path(wpath, allocator)
		if wkind != .Regular {
			if wkind == .Symlink {
				append_plan_skip(&plan, entry.name, "konbu.weights is a symlink; keeping sources")
			} else if src_chk, sjerr := filepath.join({model_dir, "source"}, allocator); sjerr == nil {
				if os.exists(src_chk) {
					append_plan_skip(&plan, entry.name, "konbu.weights missing; keeping sources")
				}
				delete(src_chk, allocator)
			}
			continue
		}

		inst_state, _ := inspect_model(plan.models_dir, entry.name, entry.adapter, allocator, opts.converters)
		if inst_state != .Installed || !verify_weights_source_sha(model_dir, entry, allocator) {
			append_plan_skip(&plan, entry.name, "konbu.weights failed verification; keeping sources")
			continue
		}

		collect_manifest_sources(&plan, entry, model_dir, .Verified_Model_Source)
	}

	// 2. Retired models (zenz-v3.5-xsmall and nagamochi-v1-stage2).
	for spec in retired_models() {
		collect_retired_model(&plan, spec)
	}

	slice.sort_by(plan.items[:], proc(a, b: Clean_Item) -> bool {
		return a.rel_path < b.rel_path
	})
	plan.ok = true
	return plan
}

@(private = "file")
path_strictly_inside :: proc(models_dir, abs_path: string) -> bool {
	if len(models_dir) == 0 || len(abs_path) <= len(models_dir) {
		return false
	}
	if !strings.has_prefix(abs_path, models_dir) {
		return false
	}
	if models_dir != "/" && abs_path[len(models_dir)] != '/' {
		return false
	}
	// Reject any ".." segment.
	rem := abs_path[len(models_dir):]
	for seg in strings.split_iterator(&rem, "/") {
		if seg == ".." {
			return false
		}
	}
	return true
}

@(private = "file")
append_failure :: proc(res: ^Clean_Delete_Result, rel_path, msg: string) {
	al := res.allocator
	r_s, e1 := strings.clone(rel_path, al)
	m_s, e2 := strings.clone(msg, al)
	if e1 != nil || e2 != nil {
		delete(r_s, al)
		delete(m_s, al)
		return
	}
	if _, aerr := append(&res.failures, Clean_Failure{rel_path = r_s, err_msg = m_s}); aerr != nil {
		delete(r_s, al)
		delete(m_s, al)
	}
}

@(private = "file")
verify_parent_directories :: proc(models_dir, abs_path: string, allocator: runtime.Allocator) -> (ok: bool, err_msg: string) {
	md_kind, _ := lstat_path(models_dir, allocator)
	if md_kind == .Symlink {
		return false, "refusing to follow symlink"
	}
	if md_kind != .Directory {
		return false, "models directory missing or symlink"
	}

	prev_slash := 0 if models_dir == "/" else len(models_dir)
	depth := 0
	for pos := prev_slash + 1; pos < len(abs_path); pos += 1 {
		if abs_path[pos] != '/' {
			continue
		}
		if pos == prev_slash + 1 {
			return false, "path escapes models directory"
		}
		dir_prefix := abs_path[:pos]
		dkind, _ := lstat_path(dir_prefix, allocator)
		if dkind == .Symlink {
			return false, "refusing to follow symlink"
		}
		if dkind != .Directory {
			if depth == 0 {
				return false, "model directory missing or symlink"
			}
			return false, "parent directory missing or symlink"
		}
		prev_slash = pos
		depth += 1
	}
	return true, ""
}

@(private = "file")
plan_removes_model_weights :: proc(plan: ^Clean_Plan, model_name: string) -> bool {
	if plan == nil {
		return false
	}
	for it in plan.items {
		if it.is_weights && it.model_name == model_name {
			return true
		}
	}
	return false
}

@(private = "file")
try_rmdir_if_empty_real_dir :: proc(models_dir, dir_path: string, allocator: runtime.Allocator) {
	if !path_strictly_inside(models_dir, dir_path) {
		return
	}
	if ok, _ := verify_parent_directories(models_dir, dir_path, allocator); !ok {
		return
	}
	kind, _ := lstat_path(dir_path, allocator)
	if kind != .Directory {
		return
	}
	cpath, cerr := strings.clone_to_cstring(dir_path, allocator)
	if cerr != nil {
		return
	}
	defer delete(cpath, allocator)
	_ = posix.rmdir(cpath)
}

@(private = "file")
delete_one_item :: proc(plan: ^Clean_Plan, item: Clean_Item, res: ^Clean_Delete_Result) -> bool {
	al := res.allocator
	if !path_strictly_inside(plan.models_dir, item.abs_path) {
		append_failure(res, item.rel_path, "path escapes models directory")
		return false
	}
	if !is_safe_component(item.model_name) {
		append_failure(res, item.rel_path, "invalid model name")
		return false
	}
	model_dir, mjerr := filepath.join({plan.models_dir, item.model_name}, al)
	if mjerr != nil {
		append_failure(res, item.rel_path, "out of memory")
		return false
	}
	defer delete(model_dir, al)

	// Re-check models_dir and every directory between models_dir and the target file right
	// before deleting (TOCTOU guard against intermediate directories replaced by symlinks).
	if dirs_ok, dirs_err := verify_parent_directories(plan.models_dir, item.abs_path, al); !dirs_ok {
		append_failure(res, item.rel_path, dirs_err)
		return false
	}
	mkind, _ := lstat_path(model_dir, al)
	if mkind != .Directory {
		append_failure(res, item.rel_path, "model directory missing or symlink")
		return false
	}
	if has_active_download_lock(model_dir, al) {
		append_failure(res, item.rel_path, "download in progress")
		return false
	}
	if !item.is_weights && (item.reason == .Named_Unused_Model_File || item.reason == .Retired_Model_File || plan_removes_model_weights(plan, item.model_name)) {
		if is_model_weights_open(model_dir, al) {
			append_failure(res, item.rel_path, "model is currently open")
			return false
		}
	}

	kind, _ := lstat_path(item.abs_path, al)
	if kind == .Symlink {
		append_failure(res, item.rel_path, "refusing to follow symlink")
		return false
	}
	if kind == .Missing {
		append_failure(res, item.rel_path, "file no longer exists")
		return false
	}

	cpath, cerr := strings.clone_to_cstring(item.abs_path, al)
	if cerr != nil {
		append_failure(res, item.rel_path, "out of memory")
		return false
	}
	defer delete(cpath, al)

	if item.is_dir {
		if kind != .Directory {
			append_failure(res, item.rel_path, "expected directory")
			return false
		}
		if posix.rmdir(cpath) != .OK {
			msg := fmt.aprintf("rmdir failed: %v", posix.errno(), allocator = al)
			append_failure(res, item.rel_path, msg)
			delete(msg, al)
			return false
		}
		res.deleted_count += 1
		return true
	}

	if kind != .Regular {
		append_failure(res, item.rel_path, "not a regular file")
		return false
	}

	// For konbu.weights, acquire LOCK_EX|LOCK_NB and hold it across unlink so an open
	// model can never be unlinked out from under an active reader.
	if item.is_weights {
		wfd := posix.open(cpath, {.NOFOLLOW, .CLOEXEC})
		if wfd < 0 {
			msg := fmt.aprintf("cannot open weights for lock check: %v", posix.errno(), allocator = al)
			append_failure(res, item.rel_path, msg)
			delete(msg, al)
			return false
		}
		// Unlock explicitly: a process forked meanwhile may share the open file.
		defer {
			_ = clean_flock(wfd, CLEAN_LOCK_UN)
			_ = posix.close(wfd)
		}
		if clean_flock(wfd, CLEAN_LOCK_EX | CLEAN_LOCK_NB) != 0 {
			e := posix.errno()
			if e == .EWOULDBLOCK || e == .EAGAIN {
				append_failure(res, item.rel_path, "model is currently open")
				return false
			}
		}
		if posix.unlink(cpath) != .OK {
			msg := fmt.aprintf("unlink failed: %v", posix.errno(), allocator = al)
			append_failure(res, item.rel_path, msg)
			delete(msg, al)
			return false
		}
		res.deleted_count += 1
		res.deleted_bytes += item.size
		return true
	}

	if posix.unlink(cpath) != .OK {
		msg := fmt.aprintf("unlink failed: %v", posix.errno(), allocator = al)
		append_failure(res, item.rel_path, msg)
		delete(msg, al)
		return false
	}
	res.deleted_count += 1
	res.deleted_bytes += item.size
	return true
}

// execute_clean deletes ONLY the exact items recorded in `plan`, re-verifying safety guards
// (boundary, no symlinks, no running download, no open weights) before each deletion.
// Non-weights files are deleted before weights files, and a model's weights file is skipped
// if an earlier deletion for that model failed. Now-empty konbu-owned directories are pruned
// with rmdir (which never removes non-empty directories).
execute_clean :: proc(plan: ^Clean_Plan, allocator := context.allocator) -> Clean_Delete_Result {
	res := Clean_Delete_Result{allocator = allocator}
	if plan == nil || !plan.ok {
		append_failure(&res, "", "invalid clean plan")
		return res
	}

	failed_models := make(map[string]bool, 8, allocator)
	defer delete(failed_models)
	touched_models := make(map[string]bool, 8, allocator)
	defer delete(touched_models)
	removed_weights_models := make(map[string]bool, 8, allocator)
	defer delete(removed_weights_models)
	parent_dirs := make([dynamic]string, 0, len(plan.items), allocator)
	defer {
		for d in parent_dirs {
			delete(d, allocator)
		}
		delete(parent_dirs)
	}

	// Pass 1: delete all non-weights items first (deepest paths first for nested staging dirs).
	non_weights := make([dynamic]int, 0, len(plan.items), allocator)
	defer delete(non_weights)
	for it, idx in plan.items {
		if !it.is_weights {
			_, _ = append(&non_weights, idx)
		}
	}
	// Sort descending by path length so nested files/dirs inside .staging-* are removed before parents.
	for i := 1; i < len(non_weights); i += 1 {
		key := non_weights[i]
		j := i - 1
		for j >= 0 && len(plan.items[non_weights[j]].abs_path) < len(plan.items[key].abs_path) {
			non_weights[j + 1] = non_weights[j]
			j -= 1
		}
		non_weights[j + 1] = key
	}

	for idx in non_weights {
		it := plan.items[idx]
		touched_models[it.model_name] = true
		if delete_one_item(plan, it, &res) {
			pdir := filepath.dir(it.abs_path)
			if path_strictly_inside(plan.models_dir, pdir) {
				if cdir, cerr := strings.clone(pdir, allocator); cerr == nil {
					_, _ = append(&parent_dirs, cdir)
				}
			}
		} else {
			failed_models[it.model_name] = true
		}
	}

	// Pass 2: delete weights items last, skipping any model that already hit a failure.
	for it in plan.items {
		if !it.is_weights {
			continue
		}
		touched_models[it.model_name] = true
		if failed_models[it.model_name] {
			append_failure(&res, it.rel_path, "skipped because an earlier deletion for this model failed")
			continue
		}
		if delete_one_item(plan, it, &res) {
			removed_weights_models[it.model_name] = true
		} else {
			failed_models[it.model_name] = true
		}
	}

	// Best-effort rmdir of now-empty konbu-owned directories (deepest first).
	for i := 1; i < len(parent_dirs); i += 1 {
		key := parent_dirs[i]
		j := i - 1
		for j >= 0 && len(parent_dirs[j]) < len(key) {
			parent_dirs[j + 1] = parent_dirs[j]
			j -= 1
		}
		parent_dirs[j + 1] = key
	}
	for d in parent_dirs {
		cur := d
		for path_strictly_inside(plan.models_dir, cur) {
			base := filepath.base(cur)
			if base == "source" || strings.has_prefix(base, ".staging-") || strings.contains(cur, "/.staging-") {
				try_rmdir_if_empty_real_dir(plan.models_dir, cur, allocator)
			}
			if base == "source" || strings.has_prefix(base, ".staging-") {
				break
			}
			parent := filepath.dir(cur)
			if parent == cur {
				break
			}
			cur = parent
		}
	}
	for mname in touched_models {
		if model_dir, jerr := filepath.join({plan.models_dir, mname}, allocator); jerr == nil {
			defer delete(model_dir, allocator)
			if src_dir, sjerr := filepath.join({model_dir, "source"}, allocator); sjerr == nil {
				try_rmdir_if_empty_real_dir(plan.models_dir, src_dir, allocator)
				delete(src_dir, allocator)
			}
			if removed_weights_models[mname] {
				try_rmdir_if_empty_real_dir(plan.models_dir, model_dir, allocator)
			}
		}
	}

	res.ok = (len(res.failures) == 0)
	return res
}

// delete_installed_model safely removes a manifest model's `konbu.weights`, allowlisted
// `source/` files, and stale `.staging-*` leftovers (refusing symlinks and active downloads,
// never touching user files or licences), and writes `<models_dir>/<model_name>/.user_deleted`
// so automatic background download will not fetch that model again by itself.
delete_installed_model :: proc(
	models_dir: string,
	manifest_path: string,
	model_name: string,
	allocator := context.allocator,
) -> Clean_Delete_Result {
	res := Clean_Delete_Result{allocator = allocator}
	if allocator.procedure == nil || len(models_dir) == 0 || strings.index_byte(models_dir, 0) >= 0 {
		append_failure(&res, "", "invalid models directory")
		return res
	}
	if !is_safe_component(model_name) {
		append_failure(&res, model_name, "invalid model name")
		return res
	}
	md := strings.trim_right(models_dir, "/")
	if len(md) == 0 {
		md = "/"
	}
	md_kind, _ := lstat_path(md, allocator)
	if md_kind == .Symlink {
		append_failure(&res, model_name, "models directory missing or symlink")
		return res
	}
	if md_kind != .Directory {
		// Nothing to delete, still record user preference if possible.
		_ = mark_model_user_deleted(md, model_name, allocator)
		res.ok = true
		return res
	}

	lock_fd, lock_ok, lock_busy := try_acquire_download_mutex(md, allocator)
	if !lock_ok {
		if lock_busy {
			append_failure(&res, model_name, "download in progress")
		} else {
			append_failure(&res, model_name, "cannot acquire download lock")
		}
		return res
	}
	defer release_download_mutex(&lock_fd)

	model_dir, mjerr := filepath.join({md, model_name}, allocator)
	if mjerr != nil {
		append_failure(&res, model_name, "out of memory")
		return res
	}
	defer delete(model_dir, allocator)

	mkind, _ := lstat_path(model_dir, allocator)
	if mkind == .Symlink {
		append_failure(&res, model_name, "model directory missing or symlink")
		return res
	}
	if mkind == .Missing {
		_ = mark_model_user_deleted(md, model_name, allocator)
		res.ok = true
		return res
	}
	if mkind != .Directory {
		append_failure(&res, model_name, "expected directory")
		return res
	}
	if has_active_download_lock(model_dir, allocator) {
		append_failure(&res, model_name, "download in progress")
		return res
	}

	plan := Clean_Plan{
		allocator  = allocator,
		models_dir = strings.clone(md, allocator),
		ok         = true,
	}
	defer destroy_clean_plan(&plan)

	mpath := manifest_path if len(manifest_path) > 0 else "models/models.json"
	if entry, found := load_model_entry(mpath, model_name, allocator); found {
		defer destroy_model_entry(&entry, allocator)
		collect_manifest_sources(&plan, entry, model_dir, .Named_Unused_Model_File)
	}
	collect_stale_staging(&plan, model_name, model_dir)

	// Delete allowlisted source files and stale staging first via execute_clean.
	if len(plan.items) > 0 {
		sub := execute_clean(&plan, allocator)
		res.deleted_count += sub.deleted_count
		res.deleted_bytes += sub.deleted_bytes
		for f in sub.failures {
			append_failure(&res, f.rel_path, f.err_msg)
		}
		destroy_clean_delete_result(&sub)
	}

	// Unlink konbu.weights safely (no symlinks; allowed even if IMK currently has it mmap'd
	// because POSIX unlink preserves the open inode until IMK detects removal at next activate).
	if wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, allocator); wjerr == nil {
		defer delete(wpath, allocator)
		wkind, wsz := lstat_path(wpath, allocator)
		if wkind == .Symlink {
			rel_w := fmt.aprintf("%s/konbu.weights", model_name, allocator = allocator)
			append_failure(&res, rel_w, "refusing to follow symlink")
			delete(rel_w, allocator)
		} else if wkind == .Regular {
			if cw, cwerr := strings.clone_to_cstring(wpath, allocator); cwerr == nil {
				defer delete(cw, allocator)
				if posix.unlink(cw) == .OK {
					res.deleted_count += 1
					res.deleted_bytes += wsz
				} else if posix.errno() != .ENOENT {
					rel_w := fmt.aprintf("%s/konbu.weights", model_name, allocator = allocator)
					msg := fmt.aprintf("unlink failed: %v", posix.errno(), allocator = allocator)
					append_failure(&res, rel_w, msg)
					delete(msg, allocator)
					delete(rel_w, allocator)
				}
			}
		}
	}

	if src_dir, sjerr := filepath.join({model_dir, "source"}, allocator); sjerr == nil {
		try_rmdir_if_empty_real_dir(md, src_dir, allocator)
		delete(src_dir, allocator)
	}

	res.ok = (len(res.failures) == 0)
	if res.ok {
		_ = mark_model_user_deleted(md, model_name, allocator)
	}
	return res
}

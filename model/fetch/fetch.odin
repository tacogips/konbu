package model_fetch

// Shared model manifest loader, SHA-256 verifier, metadata-only installed inspector,
// and weight converter. Used by both `cmd/konbu-model` and `app/konbu-ui`.

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"

import "konbu:model"

DEFAULT_CONNECT_TIMEOUT_SECS :: 30
DEFAULT_STALL_TIMEOUT_MS     :: 60_000

Install_State :: enum u8 {
	Missing,
	Invalid,
	Installed,
}
File_Entry :: struct {
	name:   string,
	size:   u64,
	sha256: string,
}

Model_Entry :: struct {
	name:           string,
	adapter:        string,
	repository:     string,
	revision:       string,
	base_model:     string,
	licence:        string,
	compiled_bytes: u64,
	files:          []File_Entry,
}

Stage :: enum u8 {
	Idle,
	Checking,
	Downloading,
	Verifying,
	Converting,
	Installing,
	Done,
	Cancelled,
	Failed,
}

Progress :: struct {
	stage:       Stage,
	file_index:  int,    // 0-based index of current file
	file_count:  int,    // total files in manifest
	file_name:   string, // borrowed for duration of callback
	bytes_done:  u64,    // cumulative downloaded/verified bytes across all files
	bytes_total: u64,    // sum of all manifest file sizes
	fraction:    f64,    // 0.0 .. 1.0 overall progress
}

Progress_Proc :: #type proc(p: Progress, user: rawptr)

Convert_Stats :: struct {
	rounded_values:   u64,
	rounded_matrices: u64,
	total_tensors:    int,
	file_bytes:       u64,
}

Convert_Input :: struct {
	entry:            Model_Entry,
	staged_paths:     []string,
	staging_dir:      string,
	out_weights_path: string,
	source_sha256:    [32]u8,
	config_override:  rawptr, // optional adapter-specific config pointer for synthetic tests
}

Convert_Proc :: #type proc(
	input: Convert_Input,
	allocator: runtime.Allocator,
) -> (
	stats: Convert_Stats,
	err_msg: string,
	ok: bool,
)

Inspect_Proc :: #type proc(model_dir: string, allocator: runtime.Allocator) -> model.Error

Converter_Entry :: struct {
	adapter: string,
	convert: Convert_Proc,
	inspect: Inspect_Proc,
}

Fetch_Options :: struct {
	model_name:           string,
	out_dir:              string,
	manifest_path:        string,
	base_url:             string, // optional override (e.g. file://... in offline tests)
	connect_timeout_secs: int,    // 0 => DEFAULT_CONNECT_TIMEOUT_SECS (30 s)
	stall_timeout_ms:     int,    // 0 => DEFAULT_STALL_TIMEOUT_MS (60 s)
	config_override:      rawptr, // optional adapter-specific config pointer for synthetic tests
	converters:           []Converter_Entry, // optional registry; defaults to default_converters()
	cancel:               ^u32,          // optional atomic u32; nonzero cancels fetch
	on_progress:          Progress_Proc, // optional progress callback
	progress_user:        rawptr,
}

Fetch_Result :: struct {
	stats:     Convert_Stats,
	err_msg:   string, // owned by allocator when !ok
	ok:        bool,
	cancelled: bool,
	busy:      bool,
}

find_staged_file :: proc(entry: Model_Entry, staged_paths: []string, name: string) -> (string, bool) {
	n := min(len(entry.files), len(staged_paths))
	for idx in 0 ..< n {
		if entry.files[idx].name == name && len(staged_paths[idx]) > 0 {
			return staged_paths[idx], true
		}
	}
	return "", false
}

@(private = "file")
lookup_converter :: proc(converters: []Converter_Entry, adapter: string) -> (Convert_Proc, bool) {
	table := converters if len(converters) > 0 else default_converters()
	for entry in table {
		if entry.adapter == adapter && entry.convert != nil {
			return entry.convert, true
		}
	}
	return nil, false
}

@(private = "file")
lookup_inspector :: proc(converters: []Converter_Entry, adapter: string) -> (Inspect_Proc, bool) {
	table := converters if len(converters) > 0 else default_converters()
	for entry in table {
		if entry.adapter == adapter && entry.inspect != nil {
			return entry.inspect, true
		}
	}
	return nil, false
}

destroy_model_entry :: proc(m: ^Model_Entry, allocator := context.allocator) {
	if m == nil {
		return
	}
	delete(m.name, allocator)
	delete(m.adapter, allocator)
	delete(m.repository, allocator)
	delete(m.revision, allocator)
	delete(m.base_model, allocator)
	delete(m.licence, allocator)
	for f in m.files {
		delete(f.name, allocator)
		delete(f.sha256, allocator)
	}
	delete(m.files, allocator)
	m^ = {}
}

destroy_model_entries :: proc(entries: []Model_Entry, allocator := context.allocator) {
	for i in 0 ..< len(entries) {
		destroy_model_entry(&entries[i], allocator)
	}
	delete(entries, allocator)
}

total_download_size :: proc "contextless" (m: Model_Entry) -> u64 {
	total := u64(0)
	for f in m.files {
		if total > max(u64) - f.size {
			return max(u64)
		}
		total += f.size
	}
	return total
}

// source_url returns an owned URL string for the model's download source.
source_url :: proc(m: Model_Entry, base_url_override: string = "", allocator := context.allocator) -> string {
	if len(base_url_override) > 0 {
		return strings.clone(strings.trim_right(base_url_override, "/"), allocator)
	}
	return fmt.aprintf("https://huggingface.co/%s/resolve/%s", m.repository, m.revision, allocator = allocator)
}

@(private = "file")
parse_model_object :: proc(obj: json.Object, allocator := context.allocator) -> (Model_Entry, bool) {
	nm, ok_n := obj["name"].(json.String)
	ad, ok_a := obj["adapter"].(json.String)
	repo, ok_repo := obj["repository"].(json.String)
	rev, ok_rev := obj["revision"].(json.String)
	lic, ok_lic := obj["licence"].(json.String)
	farr_v, ok_fv := obj["files"]
	farr, is_farr := farr_v.(json.Array)
	if !ok_n || !ok_a || !ok_repo || !ok_rev || !ok_lic || !ok_fv || !is_farr {
		return Model_Entry{}, false
	}

	files, ferr := make([]File_Entry, len(farr), allocator)
	if ferr != nil {
		return Model_Entry{}, false
	}
	e_name, err_n := strings.clone(string(nm), allocator)
	e_ad, err_a := strings.clone(string(ad), allocator)
	e_repo, err_r := strings.clone(string(repo), allocator)
	e_rev, err_v := strings.clone(string(rev), allocator)
	e_lic, err_l := strings.clone(string(lic), allocator)
	e_base := ""
	err_bm: runtime.Allocator_Error
	if bm_val, ok_bm := obj["base_model"].(json.String); ok_bm {
		e_base, err_bm = strings.clone(string(bm_val), allocator)
	}
	c_bytes := u64(0)
	if cb_val, ok_cb := obj["compiled_bytes"].(json.Integer); ok_cb && cb_val > 0 {
		c_bytes = u64(cb_val)
	}
	entry := Model_Entry{
		name           = e_name,
		adapter        = e_ad,
		repository     = e_repo,
		revision       = e_rev,
		base_model     = e_base,
		licence        = e_lic,
		compiled_bytes = c_bytes,
		files          = files,
	}
	if err_n != nil || err_a != nil || err_r != nil || err_v != nil || err_l != nil || err_bm != nil {
		destroy_model_entry(&entry, allocator)
		return Model_Entry{}, false
	}
	ok_all := true
	for fitem, idx in farr {
		fobj, is_fobj := fitem.(json.Object)
		if !is_fobj {
			ok_all = false
			break
		}
		fn, ok_fn := fobj["name"].(json.String)
		fsz, ok_fsz := fobj["size"].(json.Integer)
		fsha, ok_fsha := fobj["sha256"].(json.String)
		if !ok_fn || !ok_fsz || fsz < 0 || !ok_fsha || len(fsha) != 64 {
			ok_all = false
			break
		}
		fn_s, err_fn := strings.clone(string(fn), allocator)
		fsha_s, err_fsha := strings.clone(string(fsha), allocator)
		files[idx] = File_Entry{
			name   = fn_s,
			size   = u64(fsz),
			sha256 = fsha_s,
		}
		if err_fn != nil || err_fsha != nil {
			ok_all = false
			break
		}
	}
	if !ok_all {
		destroy_model_entry(&entry, allocator)
		return Model_Entry{}, false
	}
	return entry, true
}

load_all_models :: proc(manifest_path: string, allocator := context.allocator) -> ([]Model_Entry, bool) {
	data, rerr := os.read_entire_file_from_path(manifest_path, allocator)
	if rerr != nil {
		return nil, false
	}
	defer delete(data, allocator)

	val, jerr := json.parse(data, .JSON, true, allocator)
	if jerr != .None {
		return nil, false
	}
	defer json.destroy_value(val, allocator)

	root, ok_r := val.(json.Object)
	if !ok_r {
		return nil, false
	}
	arr_v, ok_m := root["models"]
	arr, is_arr := arr_v.(json.Array)
	if !ok_m || !is_arr {
		return nil, false
	}

	out, merr := make([]Model_Entry, len(arr), allocator)
	if merr != nil {
		return nil, false
	}
	count := 0
	for item in arr {
		obj, is_obj := item.(json.Object)
		if !is_obj {
			for j in 0 ..< count {
				destroy_model_entry(&out[j], allocator)
			}
			delete(out, allocator)
			return nil, false
		}
		entry, ok := parse_model_object(obj, allocator)
		if !ok {
			for j in 0 ..< count {
				destroy_model_entry(&out[j], allocator)
			}
			delete(out, allocator)
			return nil, false
		}
		out[count] = entry
		count += 1
	}
	return out, true
}

load_model_entry :: proc(manifest_path: string, model_name: string, allocator := context.allocator) -> (Model_Entry, bool) {
	data, rerr := os.read_entire_file_from_path(manifest_path, allocator)
	if rerr != nil {
		return Model_Entry{}, false
	}
	defer delete(data, allocator)

	val, jerr := json.parse(data, .JSON, true, allocator)
	if jerr != .None {
		return Model_Entry{}, false
	}
	defer json.destroy_value(val, allocator)

	root, ok_r := val.(json.Object)
	if !ok_r {
		return Model_Entry{}, false
	}
	arr_v, ok_m := root["models"]
	arr, is_arr := arr_v.(json.Array)
	if !ok_m || !is_arr {
		return Model_Entry{}, false
	}

	for item in arr {
		obj, is_obj := item.(json.Object)
		if !is_obj {
			continue
		}
		nm, ok_n := obj["name"].(json.String)
		if !ok_n || string(nm) != model_name {
			continue
		}
		return parse_model_object(obj, allocator)
	}
	return Model_Entry{}, false
}

verify_file_hash :: proc(path: string, expected_size: u64, expected_sha256: string, allocator := context.allocator) -> ([32]u8, bool) {
	data, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return {}, false
	}
	defer delete(data, allocator)

	if u64(len(data)) != expected_size {
		return {}, false
	}
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
	hex_bytes := hex.encode(digest[:], allocator)
	defer delete(hex_bytes, allocator)
	got := strings.to_lower(string(hex_bytes), allocator)
	defer delete(got, allocator)
	exp := strings.to_lower(expected_sha256, allocator)
	defer delete(exp, allocator)
	return digest, got == exp
}

rename_atomic :: proc(src, dst: string, allocator := context.allocator) -> bool {
	csrc, err1 := strings.clone_to_cstring(src, allocator)
	if err1 != nil {
		return false
	}
	defer delete(csrc, allocator)
	cdst, err2 := strings.clone_to_cstring(dst, allocator)
	if err2 != nil {
		return false
	}
	defer delete(cdst, allocator)
	return posix.rename(csrc, cdst) == 0
}

mkdir_p :: proc(dir: string) -> bool {
	err := os.make_directory_all(dir)
	return err == nil || err == os.General_Error.Exist
}

// detect_weights_adapter reads the common 48-byte prefix of konbu.weights to identify
// which adapter owns the file (e.g. "gpt2").
detect_weights_adapter :: proc(model_dir: string, allocator := context.allocator) -> (string, bool) {
	path, perr := filepath.join({model_dir, "konbu.weights"}, allocator)
	if perr != nil {
		return "", false
	}
	defer delete(path, allocator)
	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return "", false
	}
	defer delete(cpath, allocator)
	fd := posix.open(cpath, {})
	if fd < 0 {
		return "", false
	}
	defer _ = posix.close(fd)
	buf: [48]u8
	if posix.read(fd, raw_data(buf[:]), len(buf)) != len(buf) {
		return "", false
	}
	name_bytes := buf[16:48]
	n := 0
	for n < len(name_bytes) && name_bytes[n] != 0 {
		n += 1
	}
	return strings.clone(string(name_bytes[:n]), allocator), true
}

// inspect_model performs lightweight metadata-only validation of
// `<models_dir>/<model_name>/konbu.weights` using the same header, section, tensor,
// and BPE token checks as the adapter without mapping or loading weight matrices.
inspect_model :: proc(
	models_dir, model_name, expected_adapter: string,
	allocator := context.allocator,
	converters: []Converter_Entry = nil,
) -> (Install_State, model.Error) {
	if len(models_dir) == 0 || len(model_name) == 0 {
		return .Missing, .Not_Found
	}
	model_dir, jerr := filepath.join({models_dir, model_name}, allocator)
	if jerr != nil {
		return .Invalid, .Memory
	}
	defer delete(model_dir, allocator)

	err: model.Error
	if len(expected_adapter) > 0 {
		inspect_fn, has_inspector := lookup_inspector(converters, expected_adapter)
		if has_inspector {
			err = inspect_fn(model_dir, allocator)
		} else {
			wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, allocator)
			if wjerr != nil {
				return .Invalid, .Memory
			}
			defer delete(wpath, allocator)
			if !os.exists(wpath) {
				return .Missing, .Not_Found
			}
			return .Invalid, .Wrong_Model
		}
	} else {
		wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, allocator)
		if wjerr != nil {
			return .Invalid, .Memory
		}
		defer delete(wpath, allocator)
		if !os.exists(wpath) {
			return .Missing, .Not_Found
		}
		ad, ok := detect_weights_adapter(model_dir, allocator)
		if !ok {
			return .Invalid, .Bad_Format
		}
		defer delete(ad, allocator)
		inspect_fn, has_inspector := lookup_inspector(converters, ad)
		if !has_inspector {
			return .Invalid, .Wrong_Model
		}
		err = inspect_fn(model_dir, allocator)
	}

	switch err {
	case .None:
		return .Installed, .None
	case .Not_Found:
		return .Missing, .Not_Found
	case .Bad_Format, .Wrong_Model, .Memory, .Device:
		return .Invalid, err
	}
	return .Invalid, err
}

// model_installed reports whether `<models_dir>/<model_name>/konbu.weights` is valid
// and would open with the default adapter for `expected_adapter`.
model_installed :: proc(
	models_dir, model_name, expected_adapter: string,
	allocator := context.allocator,
	converters: []Converter_Entry = nil,
) -> bool {
	st, _ := inspect_model(models_dir, model_name, expected_adapter, allocator, converters)
	return st == .Installed
}

@(private)
is_cancelled :: proc(cancel: ^u32, dl_lock: ^Download_Lock_Handle = nil, force_lock_check := false) -> bool {
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return true
	}
	if dl_lock != nil && check_download_lock_cancel(dl_lock, force = force_lock_check) {
		return true
	}
	return false
}

@(private)
emit_progress :: proc(opts: Fetch_Options, p: Progress, dl_lock: ^Download_Lock_Handle = nil) {
	if dl_lock != nil && p.stage != .Done && p.stage != .Cancelled && p.stage != .Failed {
		update_download_lock_status(dl_lock, p)
	}
	if opts.on_progress != nil {
		opts.on_progress(p, opts.progress_user)
	}
}

// fetch_model downloads (or reuses verified), checks size & SHA-256, caches each verified
// file immediately into source/, converts to konbu.weights (all sections including f16),
// validates both CPU and default Metal views, and atomically renames konbu.weights into place.
fetch_model :: proc(opts: Fetch_Options, allocator := context.allocator) -> Fetch_Result {
	fail :: proc(opts: Fetch_Options, msg: string, total_bytes: u64, file_count: int, cancelled := false) -> Fetch_Result {
		emit_progress(opts, Progress{
			stage       = .Cancelled if cancelled else .Failed,
			file_count  = file_count,
			bytes_total = total_bytes,
		})
		return Fetch_Result{err_msg = msg, ok = false, cancelled = cancelled}
	}

	if is_cancelled(opts.cancel) {
		return fail(opts, strings.clone("cancelled", allocator), 0, 0, true)
	}

	entry, found := load_model_entry(opts.manifest_path, opts.model_name, allocator)
	if !found {
		return fail(opts, fmt.aprintf("model %q not found in %s", opts.model_name, opts.manifest_path, allocator = allocator), 0, 0)
	}
	defer destroy_model_entry(&entry, allocator)

	total_bytes := total_download_size(entry)
	file_count := len(entry.files)

	converter, has_converter := lookup_converter(opts.converters, entry.adapter)
	if !has_converter {
		return fail(opts, fmt.aprintf("unsupported adapter %q for %s", entry.adapter, entry.name, allocator = allocator), total_bytes, file_count)
	}

	model_dir, _ := filepath.join({opts.out_dir, entry.name}, allocator)
	defer delete(model_dir, allocator)
	source_dir, _ := filepath.join({model_dir, "source"}, allocator)
	defer delete(source_dir, allocator)
	if !mkdir_p(model_dir) || !mkdir_p(source_dir) {
		return fail(opts, fmt.aprintf("cannot create model directory %s", model_dir, allocator = allocator), total_bytes, file_count)
	}

	dl_lock, dl_locked, dl_busy := acquire_download_lock(opts.out_dir, entry.name, allocator)
	if !dl_locked {
		if dl_busy {
			emit_progress(opts, Progress{
				stage       = .Failed,
				file_count  = file_count,
				bytes_total = total_bytes,
			})
			return Fetch_Result{
				err_msg = strings.clone("another download is already in progress", allocator),
				ok      = false,
				busy    = true,
			}
		}
		return fail(opts, fmt.aprintf("cannot acquire download lock in %s", opts.out_dir, allocator = allocator), total_bytes, file_count)
	}
	defer release_download_lock(&dl_lock)

	// An explicit or started fetch clears any earlier user-deleted marker for this model.
	_ = clear_model_user_deleted(opts.out_dir, entry.name, allocator)

	cleanup_stale_staging(model_dir, allocator)

	staging, st_ok := create_locked_staging(model_dir, allocator)
	if !st_ok {
		return fail(opts, fmt.aprintf("cannot create staging dir in %s", model_dir, allocator = allocator), total_bytes, file_count)
	}
	defer destroy_locked_staging(&staging)

	allow_file := strings.has_prefix(opts.base_url, "file://")
	base_url := source_url(entry, opts.base_url, allocator)
	defer delete(base_url, allocator)

	source_sha256: [32]u8
	verified_paths, vperr := make([]string, file_count, allocator)
	if vperr != nil {
		return fail(opts, fmt.aprintf("out of memory allocating verified paths", allocator = allocator), total_bytes, file_count)
	}
	defer {
		for p in verified_paths {
			if len(p) > 0 {
				delete(p, allocator)
			}
		}
		delete(verified_paths, allocator)
	}

	bytes_done := u64(0)
	for f, idx in entry.files {
		if is_cancelled(opts.cancel, &dl_lock, force_lock_check = true) {
			return fail(opts, strings.clone("cancelled", allocator), total_bytes, file_count, true)
		}

		emit_progress(opts, Progress{
			stage       = .Checking,
			file_index  = idx,
			file_count  = file_count,
			file_name   = f.name,
			bytes_done  = bytes_done,
			bytes_total = total_bytes,
			fraction    = 0.85 * (f64(bytes_done) / f64(total_bytes)) if total_bytes > 0 else 0.0,
		}, &dl_lock)

		cached_path, _ := filepath.join({source_dir, f.name}, allocator)
		defer delete(cached_path, allocator)

		if digest, valid := verify_file_hash(cached_path, f.size, f.sha256, allocator); valid {
			verified_paths[idx] = strings.clone(cached_path, allocator)
			if strings.has_suffix(f.name, ".safetensors") {
				source_sha256 = digest
			}
			bytes_done += f.size
			emit_progress(opts, Progress{
				stage       = .Downloading,
				file_index  = idx,
				file_count  = file_count,
				file_name   = f.name,
				bytes_done  = bytes_done,
				bytes_total = total_bytes,
				fraction    = 0.85 * (f64(bytes_done) / f64(total_bytes)) if total_bytes > 0 else 0.85,
			}, &dl_lock)
			continue
		}

		dl_path, _ := filepath.join({staging.dir, f.name}, allocator)
		defer delete(dl_path, allocator)

		url := fmt.aprintf("%s/%s", base_url, f.name, allocator = allocator)
		defer delete(url, allocator)

		emit_progress(opts, Progress{
			stage       = .Downloading,
			file_index  = idx,
			file_count  = file_count,
			file_name   = f.name,
			bytes_done  = bytes_done,
			bytes_total = total_bytes,
			fraction    = 0.85 * (f64(bytes_done) / f64(total_bytes)) if total_bytes > 0 else 0.0,
		}, &dl_lock)

		dl_ok, dl_cancelled, dl_err := download_via_curl(
			url, dl_path, allow_file, opts, &dl_lock,
			idx, file_count, f.name, f.size, bytes_done, total_bytes, allocator,
		)
		if dl_cancelled {
			return fail(opts, dl_err, total_bytes, file_count, true)
		}
		defer delete(dl_err, allocator)
		if !dl_ok {
			return fail(opts, fmt.aprintf("download failed for %s: %s", f.name, dl_err, allocator = allocator), total_bytes, file_count)
		}

		emit_progress(opts, Progress{
			stage       = .Verifying,
			file_index  = idx,
			file_count  = file_count,
			file_name   = f.name,
			bytes_done  = bytes_done + f.size,
			bytes_total = total_bytes,
			fraction    = 0.85 * (f64(bytes_done + f.size) / f64(total_bytes)) if total_bytes > 0 else 0.85,
		}, &dl_lock)

		digest, valid := verify_file_hash(dl_path, f.size, f.sha256, allocator)
		if !valid {
			return fail(opts, fmt.aprintf("size or SHA-256 mismatch for %s", f.name, allocator = allocator), total_bytes, file_count)
		}

		// LL7: Commit each verified file into source_dir immediately.
		if !rename_atomic(dl_path, cached_path, allocator) {
			return fail(opts, fmt.aprintf("failed moving verified source %s into place", f.name, allocator = allocator), total_bytes, file_count)
		}
		verified_paths[idx] = strings.clone(cached_path, allocator)
		if strings.has_suffix(f.name, ".safetensors") {
			source_sha256 = digest
		}
		bytes_done += f.size
	}

	if is_cancelled(opts.cancel, &dl_lock, force_lock_check = true) {
		return fail(opts, strings.clone("cancelled", allocator), total_bytes, file_count, true)
	}

	emit_progress(opts, Progress{
		stage       = .Converting,
		file_index  = file_count,
		file_count  = file_count,
		file_name   = "konbu.weights",
		bytes_done  = total_bytes,
		bytes_total = total_bytes,
		fraction    = 0.90,
	}, &dl_lock)

	staged_weights, _ := filepath.join({staging.dir, "konbu.weights"}, allocator)
	defer delete(staged_weights, allocator)

	cstats, cmsg, cok := converter(Convert_Input{
		entry            = entry,
		staged_paths     = verified_paths,
		staging_dir      = staging.dir,
		out_weights_path = staged_weights,
		source_sha256    = source_sha256,
		config_override  = opts.config_override,
	}, allocator)
	if !cok {
		return fail(opts, cmsg, total_bytes, file_count)
	}
	delete(cmsg, allocator)

	if is_cancelled(opts.cancel, &dl_lock, force_lock_check = true) {
		return fail(opts, strings.clone("cancelled", allocator), total_bytes, file_count, true)
	}

	emit_progress(opts, Progress{
		stage       = .Installing,
		file_index  = file_count,
		file_count  = file_count,
		file_name   = "konbu.weights",
		bytes_done  = total_bytes,
		bytes_total = total_bytes,
		fraction    = 0.96,
	}, &dl_lock)

	final_weights, _ := filepath.join({model_dir, "konbu.weights"}, allocator)
	defer delete(final_weights, allocator)
	if !rename_atomic(staged_weights, final_weights, allocator) {
		return fail(opts, fmt.aprintf("failed atomically renaming konbu.weights into %s", final_weights, allocator = allocator), total_bytes, file_count)
	}

	emit_progress(opts, Progress{
		stage       = .Done,
		file_index  = file_count,
		file_count  = file_count,
		file_name   = "konbu.weights",
		bytes_done  = total_bytes,
		bytes_total = total_bytes,
		fraction    = 1.0,
	})

	return Fetch_Result{stats = cstats, ok = true}
}

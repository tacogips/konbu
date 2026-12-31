package konbu_ui

// Asynchronous model download manager for konbu-ui.
// Runs `model_fetch.fetch_model` (the exact same code as `konbu-model fetch`) on a single
// background worker thread so the gekko UI window stays responsive during downloads.
//
// Thread safety and ownership (per .agents/odin-safety/GUIDE.md):
//   - `Download_Shared` is heap-allocated at a stable address and owned by `Download_Manager`
//     until `download_shutdown` has joined any worker thread.
//   - `Download_Job` is heap-allocated per download and freed only after `thread.destroy`
//     joins the worker thread.
//   - `shared.cancel` is accessed atomically everywhere; all other shared fields are guarded
//     by `shared.mutex`.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"

import window "gekko:window"

import model_fetch "konbu:model/fetch"

Download_Shared :: struct {
	mutex:            sync.Mutex,
	cancel:           u32, // atomic everywhere
	waker:            ^window.Waker, // optional main-thread waker; guarded by mutex
	active:           bool,
	finished:         bool,
	download_id:      u64,
	model_index:      int,
	model_name:       [64]u8,
	model_name_len:   int,
	stage:            model_fetch.Stage,
	file_index:       int,
	file_count:       int,
	file_name:        [128]u8,
	file_name_len:    int,
	bytes_done:       u64,
	bytes_total:      u64,
	fraction:         f64,
	result_ok:        bool,
	result_cancelled: bool,
	error_buf:        [256]u8,
	error_len:        int,
	stats:            model_fetch.Convert_Stats,
	version:          u64,
}

Download_Job :: struct {
	allocator:                runtime.Allocator,
	shared:                   ^Download_Shared,
	model_name:               string,
	out_dir:                  string,
	manifest_path:            string,
	base_url:                 string,
	config_override:          rawptr,
	progress_hook:            model_fetch.Progress_Proc, // optional observer called on worker thread
	progress_user:            rawptr,
}

Download_Snapshot :: struct {
	active:             bool,
	just_finished:      bool,
	external:           bool,
	external_token_buf: [64]u8,
	external_token_len: int,
	download_id:        u64,
	model_index:        int,
	model_name_buf:     [64]u8,
	model_name_len:     int,
	stage:              model_fetch.Stage,
	file_index:         int,
	file_count:         int,
	file_name_buf:      [128]u8,
	file_name_len:      int,
	bytes_done:         u64,
	bytes_total:        u64,
	fraction:           f64,
	result_ok:          bool,
	result_cancelled:   bool,
	error_buf:          [256]u8,
	error_len:          int,
	stats:              model_fetch.Convert_Stats,
	version:            u64,
}

Download_Manager :: struct {
	allocator:        runtime.Allocator,
	shared:           ^Download_Shared,
	worker:           ^thread.Thread,
	job:              ^Download_Job,
	next_download_id: u64,
}

snapshot_model_name :: proc "contextless" (s: ^Download_Snapshot) -> string {
	n := min(max(s.model_name_len, 0), len(s.model_name_buf))
	return string(s.model_name_buf[:n])
}

snapshot_file_name :: proc "contextless" (s: ^Download_Snapshot) -> string {
	n := min(max(s.file_name_len, 0), len(s.file_name_buf))
	return string(s.file_name_buf[:n])
}

snapshot_error :: proc "contextless" (s: ^Download_Snapshot) -> string {
	n := min(max(s.error_len, 0), len(s.error_buf))
	return string(s.error_buf[:n])
}

snapshot_external_token :: proc "contextless" (s: ^Download_Snapshot) -> string {
	n := min(max(s.external_token_len, 0), len(s.external_token_buf))
	return string(s.external_token_buf[:n])
}

download_init :: proc(mgr: ^Download_Manager, allocator := context.allocator) -> bool {
	if mgr == nil || allocator.procedure == nil {
		return false
	}
	sh, err := new(Download_Shared, allocator)
	if err != nil || sh == nil {
		return false
	}
	mgr^ = Download_Manager{
		allocator = allocator,
		shared    = sh,
	}
	return true
}

@(private = "file")
free_job :: proc(job: ^Download_Job) {
	if job == nil {
		return
	}
	al := job.allocator
	delete(job.model_name, al)
	delete(job.out_dir, al)
	delete(job.manifest_path, al)
	delete(job.base_url, al)
	free(job, al)
}

@(private = "file")
reap_worker :: proc(mgr: ^Download_Manager) {
	if mgr == nil {
		return
	}
	if mgr.worker != nil {
		thread.destroy(mgr.worker)
		mgr.worker = nil
	}
	if mgr.job != nil {
		free_job(mgr.job)
		mgr.job = nil
	}
}

download_shutdown :: proc(mgr: ^Download_Manager) {
	if mgr == nil {
		return
	}
	if mgr.shared != nil {
		sync.atomic_store_explicit(&mgr.shared.cancel, 1, .Release)
	}
	reap_worker(mgr)
	if mgr.shared != nil {
		free(mgr.shared, mgr.allocator)
		mgr.shared = nil
	}
	mgr^ = {}
}

download_cancel :: proc(mgr: ^Download_Manager) {
	if mgr == nil || mgr.shared == nil {
		return
	}
	sync.atomic_store_explicit(&mgr.shared.cancel, 1, .Release)
}

// download_set_waker attaches or clears the main-thread waker signalled when download
// progress or completion is published. Clear to nil before releasing the waker.
download_set_waker :: proc(mgr: ^Download_Manager, waker: ^window.Waker) {
	if mgr == nil || mgr.shared == nil {
		return
	}
	sync.mutex_lock(&mgr.shared.mutex)
	mgr.shared.waker = waker
	sync.mutex_unlock(&mgr.shared.mutex)
}

// download_cancel_and_join cancels any active download and synchronously joins its worker
// thread (killing any child curl and cleaning up staging files) while keeping the manager usable.
download_cancel_and_join :: proc(mgr: ^Download_Manager) {
	if mgr == nil {
		return
	}
	if mgr.shared != nil {
		sync.atomic_store_explicit(&mgr.shared.cancel, 1, .Release)
	}
	reap_worker(mgr)
}

@(private = "file")
copy_bounded :: proc(dst: []u8, src: string) -> int {
	n := min(len(dst), len(src))
	if n > 0 {
		copy(dst[:n], src[:n])
	}
	return n
}

@(private = "file")
on_fetch_progress :: proc(p: model_fetch.Progress, user: rawptr) {
	job := (^Download_Job)(user)
	if job == nil || job.shared == nil {
		return
	}
	// Terminal stages (.Done, .Cancelled, .Failed) are published atomically together with
	// active=false, stats, and error_buf by download_worker_proc (S11a L1).
	if p.stage != .Done && p.stage != .Cancelled && p.stage != .Failed {
		sh := job.shared
		sync.mutex_lock(&sh.mutex)
		sh.stage = p.stage
		sh.file_index = p.file_index
		sh.file_count = p.file_count
		sh.file_name_len = copy_bounded(sh.file_name[:], p.file_name)
		sh.bytes_done = p.bytes_done
		sh.bytes_total = p.bytes_total
		sh.fraction = p.fraction
		sh.version += 1
		if sh.waker != nil {
			window.waker_signal(sh.waker)
		}
		sync.mutex_unlock(&sh.mutex)
	}
	if job.progress_hook != nil {
		job.progress_hook(p, job.progress_user)
	}
}

@(private = "file")
download_worker_proc :: proc(job: ^Download_Job) {
	if job == nil || job.shared == nil {
		return
	}
	sh := job.shared
	opts := model_fetch.Fetch_Options{
		model_name      = job.model_name,
		out_dir         = job.out_dir,
		manifest_path   = job.manifest_path,
		base_url        = job.base_url,
		config_override = job.config_override,
		cancel          = &sh.cancel,
		on_progress     = on_fetch_progress,
		progress_user   = rawptr(job),
	}

	res := model_fetch.fetch_model(opts)
	defer delete(res.err_msg)

	sync.mutex_lock(&sh.mutex)
	sh.result_ok = res.ok
	sh.result_cancelled = res.cancelled
	sh.stats = res.stats
	if res.ok {
		sh.stage = .Done
		sh.fraction = 1.0
		sh.error_len = 0
	} else if res.cancelled {
		sh.stage = .Cancelled
		sh.error_len = copy_bounded(sh.error_buf[:], "Download cancelled")
	} else {
		sh.stage = .Failed
		sh.error_len = copy_bounded(sh.error_buf[:], res.err_msg)
	}
	sh.active = false
	sh.finished = true
	sh.version += 1
	if sh.waker != nil {
		window.waker_signal(sh.waker)
	}
	sync.mutex_unlock(&sh.mutex)
}

Download_Request :: struct {
	model_index:     int,
	model_name:      string,
	out_dir:         string,
	manifest_path:   string,
	base_url:        string,
	config_override: rawptr,
	progress_hook:   model_fetch.Progress_Proc,
	progress_user:   rawptr,
}

download_start :: proc(mgr: ^Download_Manager, req: Download_Request) -> bool {
	if mgr == nil || mgr.shared == nil {
		return false
	}
	// If a previous download already finished, join and free it before starting a new one.
	if mgr.worker != nil {
		sync.mutex_lock(&mgr.shared.mutex)
		still_active := mgr.shared.active
		sync.mutex_unlock(&mgr.shared.mutex)
		if still_active {
			return false
		}
		reap_worker(mgr)
	}

	al := mgr.allocator
	job, jerr := new(Download_Job, al)
	if jerr != nil || job == nil {
		return false
	}
	published := false
	defer if !published {
		free_job(job)
	}

	job.allocator = al
	job.shared = mgr.shared
	e1, e2, e3, e4: runtime.Allocator_Error
	job.model_name, e1 = strings.clone(req.model_name, al)
	job.out_dir, e2 = strings.clone(req.out_dir, al)
	job.manifest_path, e3 = strings.clone(req.manifest_path, al)
	job.base_url, e4 = strings.clone(req.base_url, al)
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil {
		return false
	}
	job.config_override = req.config_override
	job.progress_hook = req.progress_hook
	job.progress_user = req.progress_user

	mgr.next_download_id += 1
	dl_id := mgr.next_download_id

	sync.atomic_store_explicit(&mgr.shared.cancel, 0, .Release)
	sync.mutex_lock(&mgr.shared.mutex)
	mgr.shared.active = true
	mgr.shared.finished = false
	mgr.shared.download_id = dl_id
	mgr.shared.model_index = req.model_index
	mgr.shared.model_name_len = copy_bounded(mgr.shared.model_name[:], req.model_name)
	mgr.shared.stage = .Checking
	mgr.shared.file_index = 0
	mgr.shared.file_count = 0
	mgr.shared.file_name_len = 0
	mgr.shared.bytes_done = 0
	mgr.shared.bytes_total = 0
	mgr.shared.fraction = 0.0
	mgr.shared.result_ok = false
	mgr.shared.result_cancelled = false
	mgr.shared.error_len = 0
	mgr.shared.stats = {}
	mgr.shared.version += 1
	sync.mutex_unlock(&mgr.shared.mutex)

	// lifetime: Download_Manager owns job and mgr.shared until thread.destroy joins the worker.
	th := thread.create_and_start_with_poly_data(job, download_worker_proc)
	if th == nil {
		sync.mutex_lock(&mgr.shared.mutex)
		mgr.shared.active = false
		mgr.shared.stage = .Failed
		mgr.shared.error_len = copy_bounded(mgr.shared.error_buf[:], "failed to start download thread")
		mgr.shared.version += 1
		sync.mutex_unlock(&mgr.shared.mutex)
		return false
	}
	mgr.worker = th
	mgr.job = job
	published = true
	return true
}

download_poll :: proc(mgr: ^Download_Manager) -> Download_Snapshot {
	snap: Download_Snapshot
	if mgr == nil || mgr.shared == nil {
		return snap
	}
	sh := mgr.shared
	should_reap := false

	sync.mutex_lock(&sh.mutex)
	snap.active = sh.active
	snap.just_finished = sh.finished
	if sh.finished {
		sh.finished = false
		should_reap = true
	}
	snap.download_id = sh.download_id
	snap.model_index = sh.model_index
	snap.model_name_buf = sh.model_name
	snap.model_name_len = sh.model_name_len
	snap.stage = sh.stage
	snap.file_index = sh.file_index
	snap.file_count = sh.file_count
	snap.file_name_buf = sh.file_name
	snap.file_name_len = sh.file_name_len
	snap.bytes_done = sh.bytes_done
	snap.bytes_total = sh.bytes_total
	snap.fraction = sh.fraction
	snap.result_ok = sh.result_ok
	snap.result_cancelled = sh.result_cancelled
	snap.error_buf = sh.error_buf
	snap.error_len = sh.error_len
	snap.stats = sh.stats
	snap.version = sh.version
	sync.mutex_unlock(&sh.mutex)

	if should_reap {
		reap_worker(mgr)
	}
	return snap
}

package model

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:time"

FAKE_WEIGHTS_MAGIC :: "KNBFAKE1"
FAKE_ADAPTER_NAME :: "fake"
FAKE_HEADER_SIZE :: 40 // 8 magic + 32 adapter name

@(private = "file")
Fake_State :: struct {
	allocator:     runtime.Allocator,
	weights_bytes: i64,
	last_prompt:   [256]u8,
	last_len:      int,
}

fake_adapter :: proc() -> Adapter {
	return Adapter{
		name             = FAKE_ADAPTER_NAME,
		rank_deadline_ms = 60,
		open             = fake_open,
		close            = fake_close,
		info             = fake_info,
		score            = fake_score,
		fits             = fake_fits,
	}
}

@(private = "file")
fake_open :: proc(dir: string, allocator: runtime.Allocator) -> (Handle, Error) {
	path, path_err := filepath.join({dir, "konbu.weights"}, allocator)
	if path_err != nil {
		return nil, .Memory
	}
	defer delete(path, allocator)

	data, read_err := os.read_entire_file_from_path(path, allocator)
	if read_err != nil {
		if read_err == os.General_Error.Not_Exist {
			return nil, .Not_Found
		}
		return nil, .Not_Found
	}
	defer delete(data, allocator)

	if len(data) < FAKE_HEADER_SIZE {
		return nil, .Bad_Format
	}
	if string(data[:8]) != FAKE_WEIGHTS_MAGIC {
		return nil, .Bad_Format
	}
	name_raw := data[8:40]
	name_end := 0
	for name_end < len(name_raw) && name_raw[name_end] != 0 {
		name_end += 1
	}
	if string(name_raw[:name_end]) != FAKE_ADAPTER_NAME {
		return nil, .Wrong_Model
	}

	st, alloc_err := new(Fake_State, allocator)
	if alloc_err != nil {
		return nil, .Memory
	}
	st.allocator = allocator
	st.weights_bytes = i64(len(data))
	return Handle(st), .None
}

@(private = "file")
fake_close :: proc(h: Handle) {
	if h == nil {
		return
	}
	st := (^Fake_State)(h)
	alloc := st.allocator
	free(st, alloc)
}

@(private = "file")
fake_info :: proc(h: Handle) -> Info {
	if h == nil {
		return Info{}
	}
	st := (^Fake_State)(h)
	return Info{
		name             = "fake-model",
		max_tokens       = 256,
		weights_bytes    = st.weights_bytes,
		backend          = "fake",
		rank_deadline_ms = 60,
	}
}

@(private = "file")
fnv1a_bytes :: proc(seed: u64, data: []u8) -> u64 {
	h := seed
	for b in data {
		h ~= u64(b)
		h *= 1099511628211
	}
	return h
}

@(private = "file")
fake_fits :: proc(h: Handle, r: Request) -> bool {
	if h == nil {
		return false
	}
	if len(r.reading) > 240 {
		return false
	}
	for cand in r.candidates {
		if len(cand) > 256 {
			return false
		}
	}
	return true
}

@(private = "file")
fake_score :: proc(h: Handle, r: Request, cancel: ^u32, out: []Score) -> Status {
	if h == nil || len(r.candidates) > MAX_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return .Cancelled
	}
	if r.deadline._nsec != 0 && time.tick_diff(time.tick_now(), r.deadline) <= 0 {
		return .Deadline
	}

	// Reading and candidates must fit within fake's byte budget.
	if !fake_fits(h, r) {
		return .Failed
	}

	st := (^Fake_State)(h)

	// Truncate left/right context using the request's context_range.
	ctx_limit := context_range_limit(r.context_range)
	l_buf: [LINE_MAX_CONTEXT_RUNES]rune
	r_buf: [LINE_MAX_CONTEXT_RUNES]rune
	nl := sanitize_left(r.left, l_buf[:ctx_limit], r.context_range)
	nr := sanitize_right(r.right, r_buf[:ctx_limit], r.context_range)

	prompt_hash := u64(14695981039346656037)
	for i in 0 ..< nl {
		v := u32(l_buf[i])
		b := [4]u8{u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)}
		prompt_hash = fnv1a_bytes(prompt_hash, b[:])
	}
	prompt_hash = fnv1a_bytes(prompt_hash, {0x01})
	for i in 0 ..< nr {
		v := u32(r_buf[i])
		b := [4]u8{u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)}
		prompt_hash = fnv1a_bytes(prompt_hash, b[:])
	}
	prompt_hash = fnv1a_bytes(prompt_hash, {0x02})
	prompt_hash = fnv1a_bytes(prompt_hash, transmute([]u8)r.reading)

	// Record prompt prefix in state to exercise stateful reuse paths.
	n_copy := min(len(r.reading), len(st.last_prompt))
	if n_copy > 0 {
		copy(st.last_prompt[:n_copy], transmute([]u8)r.reading[:n_copy])
	}
	st.last_len = n_copy

	for cand, i in r.candidates {
		if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
			return .Cancelled
		}
		if r.deadline._nsec != 0 && time.tick_diff(time.tick_now(), r.deadline) <= 0 {
			return .Deadline
		}

		ch := fnv1a_bytes(prompt_hash, {0x03})
		ch = fnv1a_bytes(ch, transmute([]u8)cand)

		// Deterministic negative log-probability in [-12.0, -0.1].
		frac := f32(ch % 11901) / 1000.0
		lp := -(0.1 + frac)

		sc := Score{
			log_prob   = lp,
			diverge_at = -1,
		}
		if len(cand) > 0 && (ch & 1) == 1 {
			sc.diverge_at = 0
			sc.wanted[0] = 'a' + u8((ch >> 8) % 26)
			sc.wanted_len = 1
		}
		out[i] = sc
	}
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return .Cancelled
	}
	if r.deadline._nsec != 0 && time.tick_diff(time.tick_now(), r.deadline) <= 0 {
		return .Deadline
	}
	return .Done
}

// write_fake_weights writes a fake konbu.weights file with the given adapter name.
write_fake_weights :: proc(path: string, adapter_name: string, allocator := context.allocator) -> bool {
	buf := make([]u8, FAKE_HEADER_SIZE, allocator)
	defer delete(buf, allocator)
	copy(buf[:8], FAKE_WEIGHTS_MAGIC)
	n := min(len(adapter_name), 32)
	copy(buf[8:8 + n], transmute([]u8)adapter_name[:n])
	return os.write_entire_file(path, buf) == nil
}

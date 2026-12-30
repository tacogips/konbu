package dictfile

import "core:c"
import "core:strings"
import "core:sys/posix"

// Owns a read-only mmap of a compiled `konbu.dict` file.
// Pass by pointer; do not copy a live `File`.
File :: struct {
	data:   []u8,
	header: Header,
	v:      View,
}

// Map `path` read-only and validate its header and section bounds (design 4.2).
// Does not read section payloads.
open :: proc(path: string) -> (File, Error) {
	if len(path) == 0 {
		return File{}, .Bad_Path
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return File{}, .Bad_Path
		}
	}
	cpath, cerr := strings.clone_to_cstring(path, context.allocator)
	if cerr != nil {
		return File{}, .Open_Failed
	}
	defer delete(cpath, context.allocator)

	fd := posix.open(cpath, {})
	if fd < 0 {
		return File{}, .Open_Failed
	}
	defer posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		return File{}, .Stat_Failed
	}
	if st.st_size <= 0 {
		return File{}, .Truncated
	}
	size := c.size_t(st.st_size)

	ptr := posix.mmap(nil, size, {.READ}, {.PRIVATE}, fd, 0)
	if ptr == posix.MAP_FAILED || ptr == nil {
		return File{}, .Map_Failed
	}

	mapped := ([^]u8)(ptr)[:int(size)]
	v, hdr, err := parse_view(mapped)
	if err != .None {
		_ = posix.munmap(ptr, size)
		return File{}, err
	}
	return File{
		data   = mapped,
		header = hdr,
		v      = v,
	}, .None
}

// Borrowed view valid until `close(f)`.
view :: proc(f: ^File) -> View {
	if f == nil {
		return View{}
	}
	return f.v
}

// Unmap and clear `f`. Safe on zero-initialized or already-closed `File`.
close :: proc(f: ^File) {
	if f == nil {
		return
	}
	if len(f.data) > 0 {
		_ = posix.munmap(raw_data(f.data), c.size_t(len(f.data)))
	}
	f^ = File{}
}

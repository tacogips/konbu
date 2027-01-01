package setup

// Paths inside Konbu.app, computed from the path of a program in it. No macOS calls.

import "core:os"
import "core:path/filepath"

// Pure helper: given a symlink-resolved executable path `.../Konbu.app/Contents/MacOS/konbu`,
// returns the `.app` bundle root path (borrowed slice of `real_exe_path`).
bundle_root_from_exe_path :: proc "contextless" (real_exe_path: string) -> (bundle_dir: string, ok: bool) {
	p := real_exe_path
	for len(p) > 1 && p[len(p) - 1] == '/' {
		p = p[:len(p) - 1]
	}
	// Strip executable name -> .../Contents/MacOS
	idx1 := last_slash(p)
	if idx1 <= 0 {
		return "", false
	}
	macos_dir := p[:idx1]
	idx2 := last_slash(macos_dir)
	if idx2 <= 0 || macos_dir[idx2 + 1:] != "MacOS" {
		return "", false
	}
	contents_dir := macos_dir[:idx2]
	idx3 := last_slash(contents_dir)
	if idx3 <= 0 || contents_dir[idx3 + 1:] != "Contents" {
		return "", false
	}
	root := contents_dir[:idx3]
	if len(root) <= 4 || root[len(root) - 4:] != ".app" {
		return "", false
	}
	return root, true
}

@(private = "file")
last_slash :: proc "contextless" (s: string) -> int {
	for i := len(s) - 1; i >= 0; i -= 1 {
		if s[i] == '/' {
			return i
		}
	}
	return -1
}

// Pure helper: join `exe_dir` with `rel_parts` and return the candidate if it exists.
resolve_bundle_file_from_exe_dir :: proc(
	exe_dir: string,
	rel_parts: []string,
	fallback: string,
	allocator := context.allocator,
) -> (path: string, owned: bool) {
	if len(exe_dir) > 0 {
		parts, perr := make([]string, len(rel_parts) + 1, allocator)
		if perr == nil && parts != nil {
			defer delete(parts, allocator)
			parts[0] = exe_dir
			copy(parts[1:], rel_parts)
			cand, join_err := filepath.join(parts, allocator)
			if join_err == .None {
				if os.exists(cand) {
					return cand, true
				}
				delete(cand, allocator)
			}
		}
	}
	return fallback, false
}

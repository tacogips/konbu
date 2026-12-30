#+test
#+build darwin
package engine

// Apple's linker driver ships an ASan runtime without the symbol that the Odin
// compiler references when building with -sanitize:address (see .agents/odin-safety/GUIDE.md).
// Enabled via -define:KONBU_ASAN_SHIM=true when testing `engine` standalone so importing
// packages (such as `imk`, which already receives the symbol from `worker`) do not collide.
when .Address in ODIN_SANITIZER_FLAGS && #config(KONBU_ASAN_SHIM, false) {
	@(export, link_name = "__asan_version_mismatch_check_v8")
	asan_version_mismatch_check :: proc "c" () {}
}

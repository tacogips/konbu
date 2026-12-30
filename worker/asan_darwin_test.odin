#+test
#+build darwin
package worker

// Apple's linker driver ships an ASan runtime without the symbol that the Odin
// compiler references when building with -sanitize:address (see .agents/odin-safety/GUIDE.md).
when .Address in ODIN_SANITIZER_FLAGS {
	@(export, link_name = "__asan_version_mismatch_check_v8")
	asan_version_mismatch_check :: proc "c" () {}
}

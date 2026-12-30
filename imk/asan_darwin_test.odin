#+test
#+build darwin
package imk

// `imk` imports `worker`, whose `worker/asan_darwin_test.odin` supplies
// `__asan_version_mismatch_check_v8` when building macOS ASan test binaries.

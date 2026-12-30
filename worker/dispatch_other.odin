#+build !darwin
package worker

// Fallback dispatch on non-Darwin targets: invokes the callback synchronously.
dispatch_main_async :: proc(ctx: rawptr, work: proc "c" (rawptr)) {
	if work != nil {
		work(ctx)
	}
}

// Fallback hand-off on non-Darwin targets: invokes the callback synchronously
// (or frees the result if no callback was supplied).
dispatch_to_main_queue :: proc(res: ^Result, on_result: Result_Proc, sink_ctx: rawptr) {
	if res == nil {
		return
	}
	if on_result != nil {
		on_result(res, sink_ctx)
	} else {
		free_result(res)
	}
}

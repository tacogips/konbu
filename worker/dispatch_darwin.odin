#+build darwin
package worker

import "base:runtime"
import "core:c"

foreign import system_lib "system:System.framework"

@(private = "file")
Dispatch_Queue :: distinct rawptr

@(private = "file")
Dispatch_Function :: proc "c" (ctx: rawptr)

@(private = "file", default_calling_convention = "c")
foreign system_lib {
	_dispatch_main_q: c.uintptr_t
	dispatch_async_f :: proc(queue: Dispatch_Queue, ctx: rawptr, work: Dispatch_Function) ---
}

@(private = "file")
dispatch_trampoline :: proc "c" (raw: rawptr) {
	context = runtime.default_context()
	res := (^Result)(raw)
	if res == nil {
		return
	}
	on_result := res._on_result
	sink_ctx := res._sink_ctx
	if on_result != nil {
		on_result(res, sink_ctx)
	} else {
		free_result(res)
	}
}

// dispatch_main_async enqueues a C callback on the macOS main dispatch queue.
// Centralizing `_dispatch_main_q` in `worker` prevents duplicate foreign global symbols across packages.
dispatch_main_async :: proc(ctx: rawptr, work: proc "c" (rawptr)) {
	main_queue := Dispatch_Queue(&_dispatch_main_q)
	dispatch_async_f(main_queue, ctx, work)
}

// dispatch_to_main_queue hands a completed Result to the macOS main dispatch queue
// using dispatch_async_f (design 9.2). The payload carries only `res` (with session_id
// and generation in `res.meta`), never a pointer to Worker or to a controller.
// Ownership of `res` transfers to `on_result`, which must call `free_result(res)` once.
dispatch_to_main_queue :: proc(res: ^Result, on_result: Result_Proc, sink_ctx: rawptr) {
	if res == nil {
		return
	}
	res._on_result = on_result
	res._sink_ctx = sink_ctx
	dispatch_main_async(rawptr(res), dispatch_trampoline)
}

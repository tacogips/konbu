#+build darwin
package imk

import "base:intrinsics"
import "base:runtime"
import "core:c"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import native_menu "gekko:native_menu"
import kq "konbu:core/keyqueue"
import "konbu:engine"
import "konbu:panel"
import "konbu:worker"

foreign import objc_lib "system:objc"
foreign import system_lib "system:System.framework"
foreign import appkit_lib "system:AppKit.framework"
foreign import carbon_lib "system:Carbon.framework"
foreign import imk_lib "system:InputMethodKit.framework"

@(private = "file", default_calling_convention = "c")
foreign objc_lib {
	class_addIvar :: proc(cls: NS.Class, name: cstring, size: uint, alignment: u8, types: cstring) -> bool ---
	class_getInstanceVariable :: proc(cls: NS.Class, name: cstring) -> rawptr ---
	class_getInstanceSize :: proc(cls: NS.Class) -> uint ---
	class_getInstanceMethod :: proc(cls: NS.Class, sel: NS.SEL) -> rawptr ---
	class_getSuperclass :: proc(cls: NS.Class) -> NS.Class ---
	class_respondsToSelector :: proc(cls: NS.Class, sel: NS.SEL) -> bool ---
	method_getTypeEncoding :: proc(m: rawptr) -> cstring ---
	ivar_getOffset :: proc(iv: rawptr) -> int ---
	object_getClass :: proc(obj: rawptr) -> NS.Class ---
	objc_initWeak :: proc(location: ^rawptr, val: rawptr) -> rawptr ---
	objc_destroyWeak :: proc(location: ^rawptr) ---
	objc_loadWeakRetained :: proc(location: ^rawptr) -> rawptr ---
	objc_release :: proc(val: rawptr) ---
}

@(private = "file", default_calling_convention = "c")
foreign system_lib {
	pthread_main_np :: proc() -> i32 ---
	_NSGetExecutablePath :: proc(buf: [^]u8, bufsize: ^u32) -> c.int ---
	realpath :: proc(file_name: cstring, resolved_name: [^]u8) -> cstring ---
}

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_privacy_timer_create :: proc(handler: proc "c" (rawptr), ctx: rawptr) -> rawptr ---
	konbu_privacy_timer_arm :: proc(timer: rawptr, delay_ns: i64, leeway_ns: u64) ---
	konbu_privacy_timer_disarm :: proc(timer: rawptr) ---
	konbu_privacy_timer_destroy :: proc(timer: rawptr) ---
}

@(private = "file", default_calling_convention = "c")
foreign appkit_lib {
	NSApplicationMain :: proc(argc: i32, argv: [^]cstring) -> i32 ---
}

@(private = "file", default_calling_convention = "c")
foreign carbon_lib {
	IsSecureEventInputEnabled :: proc() -> bool ---
}

@(private = "file", default_calling_convention = "c")
foreign imk_lib {
	IMKControllerClass: rawptr
	kIMKCommandMenuItemName: rawptr
	kIMKCommandClientName: rawptr
}

@(private = "file")
Id :: ^NS.Object

// InputMethodKit runtime class name and single ivar (design 12).
CONTROLLER_CLASS_NAME :: cstring("KonbuInputController")
SESSION_ID_IVAR       :: cstring("konbu_session_id")

// Carbon kTextServiceInputModePropertyTag ('imim'). Checked at compile time in client_call.m.
TEXT_SERVICE_INPUT_MODE_TAG :: c.long(0x696D696D)

// Selector + canonical Objective-C type encoding spec (design 12).
Selector_Spec :: struct {
	name:     cstring,
	encoding: string,
}

EXPECTED_SELECTORS := [12]Selector_Spec{
	{name = "initWithServer:delegate:client:", encoding = "@@:@@@"},
	{name = "handleEvent:client:", encoding = "B@:@@"},
	{name = "recognizedEvents:", encoding = "Q@:@"},
	{name = "activateServer:", encoding = "v@:@"},
	{name = "deactivateServer:", encoding = "v@:@"},
	{name = "commitComposition:", encoding = "v@:@"},
	{name = "setValue:forTag:client:", encoding = "v@:@q@"},
	{name = "menu", encoding = "@@:"},
	{name = "menuAction:", encoding = "v@:@"},
	{name = "hidePalettes", encoding = "v@:"},
	{name = "inputControllerWillClose", encoding = "v@:"},
	{name = "dealloc", encoding = "v@:"},
}

@(private = "file")
g_controller_class: NS.Class
@(private = "file")
g_imk_super_class: NS.Class
@(private = "file")
g_session_ivar_offset: int = -1

// Process-wide main-thread session table backing KonbuInputController callbacks.
@(private = "file")
g_session_table: Session_Table

// Process-wide main-queue libdispatch timer for 60 s privacy expiry (design 13, LL5).
@(private = "file")
g_privacy_timer: rawptr

// Process-wide main-queue libdispatch timer for calm live conversion pause/fallback (design 7.2).
@(private = "file")
g_calm_timer: rawptr

// Monotonic table incarnation epoch for safe off-main-thread dealloc dispatch (LL3).
@(private = "file")
g_table_epoch: u16

#assert(size_of(uintptr) == 8)

@(private = "file")
pack_session_remove :: proc "contextless" (epoch: u16, id: Session_ID) -> rawptr {
	return rawptr(uintptr((u64(epoch) << 48) | (u64(id) & 0x0000_FFFF_FFFF_FFFF)))
}

@(private = "file")
unpack_session_remove :: proc "contextless" (ctx: rawptr) -> (epoch: u16, id: Session_ID) {
	v := u64(uintptr(ctx))
	return u16(v >> 48), Session_ID(v & 0x0000_FFFF_FFFF_FFFF)
}

@(private = "file")
advance_table_epoch :: proc() -> u16 {
	cur := intrinsics.atomic_load_explicit(&g_table_epoch, .Acquire)
	next := cur + 1
	if next == 0 {
		next = 1
	}
	intrinsics.atomic_store_explicit(&g_table_epoch, next, .Release)
	return next
}

@(private = "file")
darwin_init_controller_weak :: proc(slot: ^rawptr, ctrl: rawptr) {
	_ = objc_initWeak(slot, ctrl)
}

@(private = "file")
darwin_destroy_controller_weak :: proc(slot: ^rawptr) {
	objc_destroyWeak(slot)
}

@(private = "file")
darwin_remove_session_cb :: proc "c" (ctx: rawptr) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	epoch, id := unpack_session_remove(ctx)
	cur_epoch := intrinsics.atomic_load_explicit(&g_table_epoch, .Acquire)
	if epoch == 0 || epoch != cur_epoch || !g_session_table.initialized {
		return
	}
	_ = session_table_remove(&g_session_table, id)
}

@(private = "file")
darwin_arm_privacy_timer :: proc(st: ^Session_Table, next_delay_ns: i64, has_pending: bool) {
	if !on_main() || st != &g_session_table || !st.initialized {
		return
	}
	if !has_pending {
		st.last_privacy_delay_ns = 0
		if g_privacy_timer != nil {
			konbu_privacy_timer_disarm(g_privacy_timer)
		}
		return
	}
	st.last_privacy_delay_ns = next_delay_ns
	if g_privacy_timer == nil {
		g_privacy_timer = konbu_privacy_timer_create(darwin_privacy_timer_cb, rawptr(&g_session_table))
		if g_privacy_timer == nil {
			return
		}
	}
	delay := next_delay_ns
	if st.privacy_timer_ns > 0 && st.privacy_timer_ns < delay {
		delay = st.privacy_timer_ns
	} else if st.now_mono_ns != nil && delay > 10_000_000 {
		// Synthetic test clock injected: poll on a short timer so pumping the run loop after advancing
		// the test clock fires the real main-queue timer without waiting 60 wall-clock seconds.
		delay = 10_000_000
	}
	if delay < 1_000_000 {
		delay = 1_000_000
	}
	leeway := u64(min(delay / 4, i64(100_000_000)))
	konbu_privacy_timer_arm(g_privacy_timer, delay, leeway)
}

@(private = "package")
darwin_privacy_timer_cb :: proc "c" (ctx: rawptr) {
	_ = ctx
	if !on_main() {
		return
	}
	context = runtime.default_context()
	if !g_session_table.initialized {
		return
	}
	next_delay, has_pending := session_privacy_timer_tick(&g_session_table)
	darwin_arm_privacy_timer(&g_session_table, next_delay, has_pending)
}

@(private = "file")
darwin_schedule_privacy_timer :: proc(st: ^Session_Table, id: Session_ID, gen: u64, delay_ns: i64) {
	_ = id
	_ = gen
	_ = delay_ns
	if !on_main() || st != &g_session_table || !st.initialized {
		return
	}
	next_delay, has_pending := session_expire_all_privacy(st)
	darwin_arm_privacy_timer(st, next_delay, has_pending)
}

@(private = "file")
darwin_disarm_privacy_timer :: proc(st: ^Session_Table) {
	if !on_main() || st != &g_session_table {
		return
	}
	if g_privacy_timer != nil {
		konbu_privacy_timer_destroy(g_privacy_timer)
		g_privacy_timer = nil
	}
}

@(private = "file")
darwin_calm_timer_cb :: proc "c" (ctx: rawptr) {
	_ = ctx
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	if !g_session_table.initialized {
		return
	}
	session_calm_timer_poll(&g_session_table)
}

@(private = "file")
darwin_schedule_calm_timer :: proc(st: ^Session_Table, delay_ns: i64) {
	if !on_main() || st != &g_session_table || !st.initialized {
		return
	}
	if delay_ns <= 0 {
		if g_calm_timer != nil {
			konbu_privacy_timer_disarm(g_calm_timer)
		}
		return
	}
	if g_calm_timer == nil {
		g_calm_timer = konbu_privacy_timer_create(darwin_calm_timer_cb, rawptr(&g_session_table))
		if g_calm_timer == nil {
			return
		}
	}
	delay := delay_ns
	if st.now_mono_ns != nil && delay > 5_000_000 {
		// Synthetic test clock injected: poll briefly when a timer is pending so pumping
		// the run loop fires after advancing the test clock.
		delay = 5_000_000
	}
	if delay < 1_000_000 {
		delay = 1_000_000
	}
	leeway := u64(min(delay / 8, i64(5_000_000)))
	konbu_privacy_timer_arm(g_calm_timer, delay, leeway)
}

@(private = "file")
darwin_disarm_calm_timer :: proc(st: ^Session_Table) {
	if !on_main() || st != &g_session_table {
		return
	}
	if g_calm_timer != nil {
		konbu_privacy_timer_destroy(g_calm_timer)
		g_calm_timer = nil
	}
}

@(private = "file")
on_main :: proc "contextless" () -> bool {
	return pthread_main_np() == 1
}

@(private = "file")
anchor_frameworks :: proc() {
	_ = IMKControllerClass
	_ = kIMKCommandMenuItemName
	_ = kIMKCommandClientName
	_ = NSApplicationMain
}

// Default secure-input check using Carbon IsSecureEventInputEnabled (main thread only, design 13).
system_is_secure_input :: proc() -> bool {
	if !on_main() {
		return true
	}
	return IsSecureEventInputEnabled()
}

// Default current keyboard input source lookup using Carbon TIS (main thread only).
// Only wired when `use_system_secure_input` is true (live IMK server), so tests never read
// or depend on the real system input source unless injected explicitly.
system_current_input_source :: proc(buf: []u8) -> (id: string, ok: bool) {
	if !on_main() {
		return "", false
	}
	return darwin_current_input_source_id(buf)
}

// Initialize the main-thread IMK runtime session table.
// `use_system_secure_input` should be true for the live IMK server and false for deterministic self-tests.
// `panel_unattended` keeps the native overlay panel ordered out during automated tests / --self-test.
runtime_init :: proc(
	eng: ^engine.Engine,
	live_default := true,
	dict_error := false,
	use_system_secure_input := true,
	allocator := context.allocator,
	panel_unattended := false,
) -> bool {
	if !on_main() {
		return false
	}
	if g_session_table.initialized {
		session_table_destroy(&g_session_table)
	}
	_ = advance_table_epoch()
	if !session_table_init(&g_session_table, eng, live_default, dict_error, allocator, panel_unattended) {
		return false
	}
	g_session_table.resolve_client = lookup_session_client
	g_session_table.on_schedule_privacy = darwin_schedule_privacy_timer
	g_session_table.on_disarm_privacy = darwin_disarm_privacy_timer
	g_session_table.on_schedule_calm = darwin_schedule_calm_timer
	g_session_table.on_disarm_calm = darwin_disarm_calm_timer
	g_session_table.on_init_controller_ref = darwin_init_controller_weak
	g_session_table.on_destroy_controller_ref = darwin_destroy_controller_weak
	if use_system_secure_input {
		g_session_table.is_secure_input = system_is_secure_input
		g_session_table.current_input_source = system_current_input_source
	}
	return true
}

// Destroy the main-thread runtime session table and free all remaining sessions and the panel.
runtime_destroy :: proc() {
	if !on_main() {
		return
	}
	_ = advance_table_epoch()
	session_table_destroy(&g_session_table)
}

// Expose kIMKCommandMenuItemName within package imk for controller menu tests.
@(private = "package")
command_menu_item_key :: proc() -> rawptr {
	return kIMKCommandMenuItemName
}

// Access the main-thread Session_Table (for configuration and tests).
runtime_table :: proc() -> ^Session_Table {
	return &g_session_table
}

// Access the shared candidate panel owned by the runtime session table (for self-test & tests).
runtime_panel :: proc() -> ^panel.Panel {
	return &g_session_table.cand_panel
}

// Sentinel stored in the controller ivar once inputControllerWillClose / dealloc runs,
// distinguishing a closed controller from one that has not yet been registered (0).
@(private = "file")
SESSION_ID_CLOSED :: u64(0xFFFF_FFFF_FFFF_FFFF)

@(private = "file")
raw_controller_session_id :: proc "contextless" (ctrl: rawptr) -> u64 {
	if ctrl == nil || g_controller_class == nil || g_session_ivar_offset < 0 {
		return 0
	}
	if object_getClass(ctrl) != g_controller_class {
		return 0
	}
	slot := (^u64)(rawptr(uintptr(ctrl) + uintptr(g_session_ivar_offset)))
	return slot^
}

// Read the single session-id ivar stored on a KonbuInputController instance.
controller_session_id :: proc "contextless" (ctrl: rawptr) -> Session_ID {
	raw := raw_controller_session_id(ctrl)
	if raw == 0 || raw == SESSION_ID_CLOSED {
		return 0
	}
	return Session_ID(raw)
}

@(private = "file")
set_controller_session_id_raw :: proc "contextless" (ctrl: rawptr, raw: u64) {
	if ctrl == nil || g_controller_class == nil || g_session_ivar_offset < 0 {
		return
	}
	if object_getClass(ctrl) != g_controller_class {
		return
	}
	slot := (^u64)(rawptr(uintptr(ctrl) + uintptr(g_session_ivar_offset)))
	slot^ = raw
}

@(private = "file")
set_controller_session_id :: proc "contextless" (ctrl: rawptr, id: Session_ID) {
	set_controller_session_id_raw(ctrl, u64(id))
}

// Resolve a transient Client table for an active callback. Never retains or stores `client_obj`.
@(private = "file")
resolve_callback_client :: proc(entry: ^Session_Entry, client_obj: rawptr, out: ^Client) -> ^Client {
	if entry != nil && entry.client_override != nil {
		return entry.client_override
	}
	if g_session_table.default_client_override != nil {
		return g_session_table.default_client_override
	}
	if client_obj != nil {
		out^ = objc_client(client_obj)
		return out
	}
	return nil
}

// Main-queue callback lookup (design 12, LL3):
// Looks up `id` in the live session table; if active, atomically loads the Objective-C weak
// controller reference via objc_loadWeakRetained (returning false immediately if released on
// another thread) and asks `[controller client]` at that moment. Never returns a freed controller.
lookup_session_client :: proc(id: Session_ID) -> (client: Client, ok: bool) {
	if !on_main() || !g_session_table.initialized {
		return Client{}, false
	}
	entry, found := session_table_lookup(&g_session_table, id)
	if !found || !entry.active {
		return Client{}, false
	}
	ctrl_retained: rawptr = nil
	if entry.has_controller {
		if entry.weak_registered {
			ctrl_retained = objc_loadWeakRetained(&entry.controller)
			if ctrl_retained == nil {
				return Client{}, false
			}
		} else {
			ctrl_retained = entry.controller
		}
	}
	defer if entry.weak_registered && ctrl_retained != nil {
		objc_release(ctrl_retained)
	}
	if entry.client_override != nil {
		return entry.client_override^, true
	}
	if g_session_table.default_client_override != nil {
		return g_session_table.default_client_override^, true
	}
	if ctrl_retained == nil {
		return Client{}, false
	}
	c_obj := intrinsics.objc_send(rawptr, Id(ctrl_retained), "client")
	if c_obj == nil {
		return Client{}, false
	}
	return objc_client(c_obj), true
}

// Enqueue a C callback on the libdispatch main queue (design 9.2, 12).
dispatch_main_async :: proc(ctx: rawptr, fn: proc "c" (rawptr)) {
	worker.dispatch_main_async(ctx, fn)
}

// Pump the main run loop briefly to drain queued dispatch_main_async callbacks in tests.
pump_main_runloop :: proc(seconds: f64 = 0.01) {
	if !on_main() {
		return
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rl_cls := Id(ObjC.objc_lookUpClass("NSRunLoop"))
	date_cls := Id(ObjC.objc_lookUpClass("NSDate"))
	if rl_cls == nil || date_cls == nil {
		return
	}
	rl := intrinsics.objc_send(Id, rl_cls, "mainRunLoop")
	until := intrinsics.objc_send(Id, date_cls, "dateWithTimeIntervalSinceNow:", seconds)
	if rl != nil && until != nil {
		intrinsics.objc_send(nil, rl, "runUntilDate:", until)
	}
}

// ---- KonbuInputController Objective-C method implementations --------------------------

@(private = "file")
imp_init_with_server :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	server: rawptr,
	delegate: rawptr,
	client: rawptr,
) -> rawptr {
	context = runtime.default_context()
	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL, _: rawptr, _: rawptr, _: rawptr) -> rawptr)ObjC.objc_msgSendSuper
	inited := send(&sup, _cmd, server, delegate, client)
	if inited == nil {
		return nil
	}
	if !on_main() {
		return inited
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	if g_session_table.initialized {
		if id, ok := session_table_create(&g_session_table, inited); ok {
			set_controller_session_id(inited, id)
		}
	}
	return inited
}

@(private = "file")
imp_handle_event :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	event: rawptr,
	client_obj: rawptr,
) -> bool {
	if !on_main() {
		return false
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id == 0 {
		if g_session_table.initialized {
			g_session_table.unknown_controller_events += 1
		}
		return false
	}
	raw, is_kd := capture_nsevent(event)
	if !is_kd {
		return false
	}
	entry, found := session_table_lookup(&g_session_table, id)
	if !found {
		return false
	}
	objc_c: Client
	client := resolve_callback_client(entry, client_obj, &objc_c)
	return session_handle_raw_key(&g_session_table, id, client, &raw)
}

@(private = "file")
imp_recognized_events :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	sender: rawptr,
) -> NS.UInteger {
	_ = self
	_ = _cmd
	_ = sender
	return NSEVENT_MASK_KEY_DOWN
}

@(private = "file")
imp_activate_server :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	sender: rawptr,
) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	raw_id := raw_controller_session_id(self)
	if raw_id == 0 && g_session_table.initialized {
		// Controller was allocated without an entry (e.g. before runtime_init): register lazily.
		if new_id, ok := session_table_create(&g_session_table, self); ok {
			set_controller_session_id(self, new_id)
			raw_id = u64(new_id)
		}
	}
	id := Session_ID(raw_id) if (raw_id != 0 && raw_id != SESSION_ID_CLOSED) else 0

	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL, _: rawptr))ObjC.objc_msgSendSuper

	if id == 0 {
		send(&sup, _cmd, sender)
		return
	}

	entry, found := session_table_lookup(&g_session_table, id)
	if !found {
		send(&sup, _cmd, sender)
		return
	}
	s := entry_kq_state(entry)
	res := kq.event_arrive(&s, .Activate)
	switch res.decision {
	case .Ignore:
		send(&sup, _cmd, sender)
		return
	case .Enqueue, .Full:
		if res.decision == .Enqueue {
			deferred_queue_store_push(&entry.deferred, Deferred_Event{kind = .Activate})
		}
		entry_apply_kq_state(entry, s)
		if res.resume_drain {
			// Earlier drain stopped at MAX_DEFERRED_DRAIN_OPS: guard `[super activateServer:]`
			// and resume draining (including Activate at tail) when super returns.
			begin_entry_callback(entry)
			send(&sup, _cmd, sender)

			objc_c: Client
			client: ^Client = nil
			if !entry.closed {
				client = resolve_callback_client(entry, sender, &objc_c)
			}
			gc_buf: Client
			gc := guarded_client(entry, client, &gc_buf)
			finish_entry_callback(&g_session_table, entry, gc)
			return
		}
		send(&sup, _cmd, sender)
		return
	case .Work_Now:
		// Guard `[super activateServer:]` as well as `session_activate_inner` so a key arriving
		// re-entrantly inside `super` is queued and processed strictly after activation completes.
		entry_reset_callback_cache(entry)
		entry_apply_kq_state(entry, s)
		send(&sup, _cmd, sender)

		objc_c: Client
		client: ^Client = nil
		if !entry.closed {
			client = resolve_callback_client(entry, sender, &objc_c)
		}
		gc_buf: Client
		gc := guarded_client(entry, client, &gc_buf)
		if !entry.closed {
			session_activate_inner(&g_session_table, entry, gc)
		}
		finish_entry_callback(&g_session_table, entry, gc)
	}
}

@(private = "file")
imp_deactivate_server :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	sender: rawptr,
) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id != 0 {
		if entry, found := session_table_lookup(&g_session_table, id); found {
			objc_c: Client
			client := resolve_callback_client(entry, sender, &objc_c)
			session_deactivate(&g_session_table, id, client)
		}
	}

	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL, _: rawptr))ObjC.objc_msgSendSuper
	send(&sup, _cmd, sender)
}

@(private = "file")
imp_commit_composition :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	sender: rawptr,
) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id == 0 {
		return
	}
	entry, found := session_table_lookup(&g_session_table, id)
	if !found {
		return
	}
	objc_c: Client
	client := resolve_callback_client(entry, sender, &objc_c)
	session_commit(&g_session_table, id, client)
}

@(private = "file")
imp_set_value_for_tag :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	value: rawptr,
	tag: c.long,
	sender: rawptr,
) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id != 0 {
		if entry, found := session_table_lookup(&g_session_table, id); found {
			mode_handled := false
			if tag == TEXT_SERVICE_INPUT_MODE_TAG && value != nil {
				str_cls := ObjC.objc_lookUpClass("NSString")
				if str_cls != nil && intrinsics.objc_send(bool, Id(value), "isKindOfClass:", str_cls) {
					mode_buf: [128]u8
					if mode_str, ok := copy_nsstring_utf8(value, mode_buf[:]); ok {
						objc_c: Client
						client: ^Client = nil
						if entry.in_flight == 0 && !entry.activating {
							client = resolve_callback_client(entry, sender, &objc_c)
						}
						session_set_mode(&g_session_table, id, mode_str, client)
						mode_handled = true
					}
				}
			}
			if !mode_handled {
				objc_c: Client
				client: ^Client = nil
				if entry.in_flight == 0 && !entry.activating {
					client = resolve_callback_client(entry, sender, &objc_c)
				}
				_ = enter_secure_if_needed(&g_session_table, id, client)
			}
		}
	}

	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL, _: rawptr, _: c.long, _: rawptr))ObjC.objc_msgSendSuper
	send(&sup, _cmd, value, tag, sender)
}

@(private = "file")
imp_menu :: proc "c" (self: rawptr, _cmd: NS.SEL) -> rawptr {
	if !on_main() {
		return nil
	}
	context = runtime.default_context()

	live_on := g_session_table.live_default && !g_session_table.dict_error
	mode := Input_Mode.Romaji
	is_composing := false
	id := controller_session_id(self)
	if entry, found := session_table_lookup(&g_session_table, id); found {
		if entry.in_flight == 0 && !entry.activating {
			client_obj := intrinsics.objc_send(rawptr, Id(self), "client")
			objc_c: Client
			client := resolve_callback_client(entry, client_obj, &objc_c)
			_ = enter_secure_if_needed(&g_session_table, id, client)
			// Re-lookup after enter_secure_if_needed: inputControllerWillClose may have fired
			// during a secure-input insert_text and freed `entry` (LL2).
			entry2, still_found := session_table_lookup(&g_session_table, id)
			if !still_found {
				return nil
			}
			entry = entry2
		} else {
			_ = enter_secure_if_needed(&g_session_table, id, nil)
		}
		mode = entry.input_mode
		if entry.has_sess {
			live_on = entry.sess.comp.live
			is_composing = entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0
		}
	}

	sync_model_status_from_worker(&g_session_table)
	auto_download_refresh_menu_state(&g_session_table)
	model_buf: [256]u8
	model_label := format_model_status_label(&g_session_table, model_buf[:])

	rows: [24]native_menu.Row
	n := 0
	if g_session_table.dict_error {
		rows[n] = native_menu.Row{
			title   = TEXT_MENU_DICT_UNAVAILABLE,
			tag     = int(Menu_Tag.Dict_Status),
			enabled = false,
		}
		n += 1
		rows[n] = native_menu.Row{separator = true}
		n += 1
	}
	if g_session_table.settings_broken {
		rows[n] = native_menu.Row{
			title   = TEXT_MENU_SETTINGS_BROKEN,
			tag     = int(Menu_Tag.Settings_Broken),
			enabled = false,
		}
		n += 1
		rows[n] = native_menu.Row{separator = true}
		n += 1
	} else {
		if g_session_table.settings_invalid_context_range {
			rows[n] = native_menu.Row{
				title   = TEXT_MENU_SETTINGS_BAD_CTX_RNG,
				tag     = int(Menu_Tag.Settings_Broken),
				enabled = false,
			}
			n += 1
			rows[n] = native_menu.Row{separator = true}
			n += 1
		}
		if g_session_table.settings_invalid_keys {
			rows[n] = native_menu.Row{
				title   = TEXT_MENU_SETTINGS_BAD_KEYS,
				tag     = int(Menu_Tag.Settings_Broken),
				enabled = false,
			}
			n += 1
			rows[n] = native_menu.Row{separator = true}
			n += 1
		}
	}
	ud_note_buf: [128]u8
	ud_note := engine.format_user_dict_file_note(g_session_table.user_dict_file_status, ud_note_buf[:])
	if len(ud_note) > 0 {
		rows[n] = native_menu.Row{
			title   = ud_note,
			tag     = int(Menu_Tag.User_Dict_Note),
			enabled = false,
		}
		n += 1
		rows[n] = native_menu.Row{separator = true}
		n += 1
	}
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_MODE_ROMAJI,
		tag     = int(Menu_Tag.Mode_Japanese),
		enabled = true,
		checked = mode == .Romaji,
	}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_MODE_KANA,
		tag     = int(Menu_Tag.Mode_Kana),
		enabled = true,
		checked = mode == .Kana,
	}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_MODE_ROMAN,
		tag     = int(Menu_Tag.Mode_Roman),
		enabled = true,
		checked = mode == .Roman,
	}
	n += 1
	rows[n] = native_menu.Row{separator = true}
	n += 1
	rows[n] = native_menu.Row{
		title   = model_label,
		tag     = int(Menu_Tag.Model_Status),
		enabled = false,
	}
	n += 1
	rows[n] = native_menu.Row{separator = true}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_LIVE_CONVERSION,
		tag     = int(Menu_Tag.Toggle_Live),
		enabled = !g_session_table.dict_error,
		checked = live_on,
	}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_COMMIT_COMPOSITION,
		tag     = int(Menu_Tag.Commit_Composition),
		enabled = is_composing,
	}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_CHECK_SELECTION,
		tag     = int(Menu_Tag.Check_Selection),
		enabled = !g_session_table.dict_error && !is_composing,
	}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_OPEN_CHECK,
		tag     = int(Menu_Tag.Open_Check),
		enabled = g_session_table.on_open_check != nil || ui_launcher_ready(g_session_table.ui_launcher),
	}
	n += 1
	rows[n] = native_menu.Row{
		title   = TEXT_MENU_OPEN_SETTINGS,
		tag     = int(Menu_Tag.Open_Settings),
		enabled = g_session_table.on_open_settings != nil || ui_launcher_ready(g_session_table.ui_launcher),
	}
	n += 1

	m, merr := native_menu.build(rows[:n], self, "menuAction:", TEXT_MENU_TITLE)
	if merr != .None {
		return nil
	}
	return native_menu.autorelease(&m)
}

@(private = "file")
imp_menu_action :: proc "c" (self: rawptr, _cmd: NS.SEL, sender: rawptr) {
	if !on_main() || sender == nil {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id == 0 {
		return
	}
	entry, found := session_table_lookup(&g_session_table, id)
	if !found {
		return
	}
	item_obj := sender
	dict_client_obj: rawptr = nil
	dict_cls := ObjC.objc_lookUpClass("NSDictionary")
	if dict_cls != nil && intrinsics.objc_send(bool, Id(sender), "isKindOfClass:", dict_cls) {
		if kIMKCommandMenuItemName != nil {
			item_obj = intrinsics.objc_send(rawptr, Id(sender), "objectForKey:", Id(kIMKCommandMenuItemName))
		}
		if kIMKCommandClientName != nil {
			dict_client_obj = intrinsics.objc_send(rawptr, Id(sender), "objectForKey:", Id(kIMKCommandClientName))
		}
	}

	client: ^Client = nil
	objc_c: Client
	is_secure: bool
	if entry.in_flight == 0 && !entry.activating {
		client_obj := intrinsics.objc_send(rawptr, Id(self), "client")
		if client_obj == nil {
			client_obj = dict_client_obj
		}
		client = resolve_callback_client(entry, client_obj, &objc_c)
		is_secure = enter_secure_if_needed(&g_session_table, id, client)
		if _, still_found := session_table_lookup(&g_session_table, id); !still_found {
			return
		}
	} else {
		is_secure = enter_secure_if_needed(&g_session_table, id, nil)
	}

	if item_obj == nil {
		return
	}
	item_cls := ObjC.objc_lookUpClass("NSMenuItem")
	if item_cls == nil || !intrinsics.objc_send(bool, Id(item_obj), "isKindOfClass:", item_cls) {
		return
	}
	if !intrinsics.objc_send(bool, Id(item_obj), "isEnabled") {
		return
	}
	tag := Menu_Tag(intrinsics.objc_send(NS.Integer, Id(item_obj), "tag"))
	switch tag {
	case .Toggle_Live:
		session_toggle_live(&g_session_table, id, client)
	case .Mode_Japanese:
		session_select_mode(&g_session_table, id, input_mode_id_for_table(&g_session_table, .Romaji), client)
	case .Mode_Kana:
		session_select_mode(&g_session_table, id, input_mode_id_for_table(&g_session_table, .Kana), client)
	case .Mode_Roman:
		session_select_mode(&g_session_table, id, input_mode_id_for_table(&g_session_table, .Roman), client)
	case .Commit_Composition:
		if !is_secure {
			session_commit(&g_session_table, id, client)
		}
	case .Check_Selection:
		if !is_secure {
			_ = session_start_check(&g_session_table, id, client)
		}
	case .Open_Settings:
		if g_session_table.on_open_settings != nil {
			g_session_table.on_open_settings(g_session_table.on_open_settings_user, id)
		} else if ui_launcher_ready(g_session_table.ui_launcher) {
			_ = ui_launcher_open(g_session_table.ui_launcher, .Settings)
		}
	case .Open_Check:
		if g_session_table.on_open_check != nil {
			g_session_table.on_open_check(g_session_table.on_open_check_user, id)
		} else if ui_launcher_ready(g_session_table.ui_launcher) {
			_ = ui_launcher_open(g_session_table.ui_launcher, .Check)
		}
	case .None, .Dict_Status, .Model_Status, .Settings_Broken, .User_Dict_Note:
	}
}

@(private = "file")
imp_hide_palettes :: proc "c" (self: rawptr, _cmd: NS.SEL) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id != 0 {
		if entry, ok := session_table_lookup(&g_session_table, id); ok && entry != nil && !entry.closed {
			dismiss_entry_prediction(&g_session_table, entry, hide_panel = true)
		}
		session_hide_panel(&g_session_table, id)
	}

	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL))ObjC.objc_msgSendSuper
	send(&sup, _cmd)
}

@(private = "file")
imp_will_close :: proc "c" (self: rawptr, _cmd: NS.SEL) {
	if !on_main() {
		return
	}
	context = runtime.default_context()
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	id := controller_session_id(self)
	if id != 0 {
		if entry, ok := session_table_lookup(&g_session_table, id); ok && !entry.closed {
			// Mark closing before committing so any key arriving during willClose's commit
			// cannot replace active marked text or enqueue new work into a closing controller.
			if entry.in_flight == 0 && entry.has_sess && !entry.sess.comp.secure &&
			   (entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0 ||
			    entry.sess.comp.pending_insert > 0 || entry.undo_indeterminate) {
				clear_entry_queue_for_close(&g_session_table, entry, mark_closed = false)
				client_obj := intrinsics.objc_send(rawptr, Id(self), "client")
				objc_c: Client
				client := resolve_callback_client(entry, client_obj, &objc_c)
				if client != nil {
					session_commit(&g_session_table, id, client)
				}
			}
		}
		set_controller_session_id_raw(self, SESSION_ID_CLOSED)
		_ = session_table_remove(&g_session_table, id)
	}

	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL))ObjC.objc_msgSendSuper
	send(&sup, _cmd)
}

@(private = "file")
imp_dealloc :: proc "c" (self: rawptr, _cmd: NS.SEL) {
	context = runtime.default_context()
	id := controller_session_id(self)
	if id != 0 {
		set_controller_session_id_raw(self, SESSION_ID_CLOSED)
		if on_main() {
			_ = session_table_remove(&g_session_table, id)
		} else {
			epoch := intrinsics.atomic_load_explicit(&g_table_epoch, .Acquire)
			packed := pack_session_remove(epoch, id)
			worker.dispatch_main_async(packed, darwin_remove_session_cb)
		}
	}

	sup := ObjC.objc_super{
		receiver    = cast(ObjC.id)self,
		super_class = g_imk_super_class,
	}
	send := cast(proc "c" (_: ^ObjC.objc_super, _: ObjC.SEL))ObjC.objc_msgSendSuper
	send(&sup, _cmd)
}

// Register KonbuInputController as a runtime subclass of IMKInputController (design 12).
register_controller_class :: proc() -> (NS.Class, bool) {
	anchor_frameworks()
	if g_controller_class != nil {
		return g_controller_class, true
	}
	super := ObjC.objc_lookUpClass("IMKInputController")
	if super == nil {
		return nil, false
	}
	g_imk_super_class = super

	if existing := ObjC.objc_lookUpClass(CONTROLLER_CLASS_NAME); existing != nil {
		iv := class_getInstanceVariable(existing, SESSION_ID_IVAR)
		if iv == nil {
			return nil, false
		}
		g_session_ivar_offset = ivar_getOffset(iv)
		g_controller_class = existing
		return existing, true
	}

	cls := ObjC.objc_allocateClassPair(super, CONTROLLER_CLASS_NAME, 0)
	if cls == nil {
		return nil, false
	}

	ok := class_addIvar(cls, SESSION_ID_IVAR, size_of(u64), 3, "Q")
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("initWithServer:delegate:client:"), auto_cast imp_init_with_server, "@@:@@@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("handleEvent:client:"), auto_cast imp_handle_event, "B@:@@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("recognizedEvents:"), auto_cast imp_recognized_events, "Q@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("activateServer:"), auto_cast imp_activate_server, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("deactivateServer:"), auto_cast imp_deactivate_server, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("commitComposition:"), auto_cast imp_commit_composition, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("setValue:forTag:client:"), auto_cast imp_set_value_for_tag, "v@:@q@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("menu"), auto_cast imp_menu, "@@:")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("menuAction:"), auto_cast imp_menu_action, "v@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("hidePalettes"), auto_cast imp_hide_palettes, "v@:")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("inputControllerWillClose"), auto_cast imp_will_close, "v@:")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("dealloc"), auto_cast imp_dealloc, "v@:")) && ok

	if !ok || class_getSuperclass(cls) != super || class_getInstanceVariable(cls, SESSION_ID_IVAR) == nil {
		ObjC.objc_disposeClassPair(cls)
		return nil, false
	}

	ObjC.objc_registerClassPair(cls)
	iv := class_getInstanceVariable(cls, SESSION_ID_IVAR)
	if iv == nil {
		return nil, false
	}
	off := ivar_getOffset(iv)
	if off < 0 || uint(off) + size_of(u64) > class_getInstanceSize(cls) {
		return nil, false
	}
	g_session_ivar_offset = off
	g_controller_class = cls
	return cls, true
}

@(private = "file")
encoding_matches :: proc(raw_enc: cstring, expected: string) -> bool {
	if raw_enc == nil {
		return false
	}
	raw := string(raw_enc)
	// Strip numeric stack-frame offset annotations that Objective-C runtime may include (e.g. "@40@0:8@16").
	norm: [64]u8
	n := 0
	for i in 0 ..< len(raw) {
		ch := raw[i]
		if ch >= '0' && ch <= '9' {
			continue
		}
		if n >= len(norm) {
			return false
		}
		norm[n] = ch
		n += 1
	}
	return string(norm[:n]) == expected
}

// Verify KonbuInputController answers every selector of design 12 with the exact expected encoding.
verify_controller_selectors :: proc() -> (ok: bool, failed_selector: string) {
	cls, reg_ok := register_controller_class()
	if !reg_ok || cls == nil {
		return false, "register_controller_class"
	}
	if class_getSuperclass(cls) != g_imk_super_class {
		return false, "superclass"
	}
	if class_getInstanceVariable(cls, SESSION_ID_IVAR) == nil {
		return false, "ivar:konbu_session_id"
	}
	for spec in EXPECTED_SELECTORS {
		sel := ObjC.sel_registerName(spec.name)
		if !class_respondsToSelector(cls, sel) {
			return false, string(spec.name)
		}
		m := class_getInstanceMethod(cls, sel)
		if m == nil {
			return false, string(spec.name)
		}
		enc := method_getTypeEncoding(m)
		if !encoding_matches(enc, spec.encoding) {
			return false, string(spec.name)
		}
	}
	return true, ""
}

// Instantiate a real KonbuInputController with server and client nil (design 1 & 12 self-test seam).
create_controller_for_test :: proc() -> rawptr {
	cls, ok := register_controller_class()
	if !ok || cls == nil {
		return nil
	}
	raw := intrinsics.objc_send(Id, Id(cls), "alloc")
	if raw == nil {
		return nil
	}
	ctrl := intrinsics.objc_send(Id, raw, "initWithServer:delegate:client:", rawptr(nil), rawptr(nil), rawptr(nil))
	return rawptr(ctrl)
}

// Release a controller instance created by create_controller_for_test.
release_controller :: proc(ctrl: rawptr) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "release")
}

// Dispatch Objective-C messages directly to a real KonbuInputController instance (used by self-test & tests).
controller_send_key_event :: proc(ctrl: rawptr, event: rawptr, client_obj: rawptr = nil) -> bool {
	if ctrl == nil {
		return false
	}
	return intrinsics.objc_send(bool, Id(ctrl), "handleEvent:client:", event, client_obj)
}

controller_recognized_events :: proc(ctrl: rawptr, client_obj: rawptr = nil) -> NS.UInteger {
	if ctrl == nil {
		return 0
	}
	return intrinsics.objc_send(NS.UInteger, Id(ctrl), "recognizedEvents:", client_obj)
}

controller_activate :: proc(ctrl: rawptr, client_obj: rawptr = nil) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "activateServer:", client_obj)
}

controller_deactivate :: proc(ctrl: rawptr, client_obj: rawptr = nil) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "deactivateServer:", client_obj)
}

controller_commit :: proc(ctrl: rawptr, client_obj: rawptr = nil) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "commitComposition:", client_obj)
}

controller_set_mode :: proc(ctrl: rawptr, mode_id: string, client_obj: rawptr = nil) {
	if ctrl == nil {
		return
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ns_mode := nsstring_autoreleased(mode_id)
	intrinsics.objc_send(nil, Id(ctrl), "setValue:forTag:client:", ns_mode, TEXT_SERVICE_INPUT_MODE_TAG, client_obj)
}

controller_hide_palettes :: proc(ctrl: rawptr) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "hidePalettes")
}

controller_will_close :: proc(ctrl: rawptr) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "inputControllerWillClose")
}

controller_menu :: proc(ctrl: rawptr) -> rawptr {
	if ctrl == nil {
		return nil
	}
	return intrinsics.objc_send(rawptr, Id(ctrl), "menu")
}

controller_menu_action :: proc(ctrl: rawptr, sender: rawptr) {
	if ctrl == nil {
		return
	}
	intrinsics.objc_send(nil, Id(ctrl), "menuAction:", sender)
}

// Route a panel-local logical point click into the controller's open candidate panel
// through the same hit-test and callback path as overlay mouseDown: (used by --self-test & tests).
controller_click_panel :: proc(ctrl: rawptr, x, y: f64) -> bool {
	if !on_main() || ctrl == nil || !g_session_table.panel_initialized {
		return false
	}
	id := controller_session_id(ctrl)
	if id == 0 || g_session_table.panel_owner != id {
		return false
	}
	return panel.click_at(&g_session_table.cand_panel, x, y)
}

// Route a panel-local logical point hover into the controller's open candidate panel
// through the same hit-test and callback path as overlay mouseMoved: (used by --self-test & tests).
controller_hover_panel :: proc(ctrl: rawptr, x, y: f64) -> bool {
	if !on_main() || ctrl == nil || !g_session_table.panel_initialized {
		return false
	}
	id := controller_session_id(ctrl)
	if id == 0 || g_session_table.panel_owner != id {
		return false
	}
	return panel.hover_at(&g_session_table.cand_panel, x, y)
}

@(private = "file")
resolve_bundle_from_real_executable :: proc(bundle_cls: Id) -> Id {
	raw_buf: [4096]u8
	buf_size := u32(len(raw_buf))
	if _NSGetExecutablePath(&raw_buf[0], &buf_size) != 0 {
		return nil
	}
	resolved_buf: [4096]u8
	res_c := realpath(cstring(&raw_buf[0]), &resolved_buf[0])
	if res_c == nil {
		return nil
	}
	p := string(res_c)
	for len(p) > 1 && p[len(p) - 1] == '/' {
		p = p[:len(p) - 1]
	}
	// Strip /Contents/MacOS/<exe> to locate the enclosing *.app bundle root.
	last_slash :: proc "contextless" (s: string) -> int {
		for i := len(s) - 1; i >= 0; i -= 1 {
			if s[i] == '/' {
				return i
			}
		}
		return -1
	}
	idx1 := last_slash(p)
	if idx1 <= 0 {
		return nil
	}
	macos_dir := p[:idx1]
	idx2 := last_slash(macos_dir)
	if idx2 <= 0 || macos_dir[idx2 + 1:] != "MacOS" {
		return nil
	}
	contents_dir := macos_dir[:idx2]
	idx3 := last_slash(contents_dir)
	if idx3 <= 0 || contents_dir[idx3 + 1:] != "Contents" {
		return nil
	}
	root := contents_dir[:idx3]
	if len(root) <= 4 || root[len(root) - 4:] != ".app" {
		return nil
	}
	ns_root := Id(nsstring_autoreleased(root))
	if ns_root == nil {
		return nil
	}
	return intrinsics.objc_send(Id, bundle_cls, "bundleWithPath:", ns_root)
}

// Start the production IMKServer and run [NSApp run] (never called during --self-test).
// With start_only the server is created and released again without entering the event loop.
run_imk_server :: proc(connection_name: string, start_only := false, bundle_id_override := "") -> bool {
	if !on_main() {
		return false
	}
	cls, ok := register_controller_class()
	if !ok || cls == nil {
		return false
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	app_cls := Id(ObjC.objc_lookUpClass("NSApplication"))
	srv_cls := Id(ObjC.objc_lookUpClass("IMKServer"))
	if app_cls == nil || srv_cls == nil {
		return false
	}
	app := intrinsics.objc_send(Id, app_cls, "sharedApplication")
	if app == nil {
		return false
	}
	// The controllerClass:delegateClass: initializer crashes inside InputMethodKit when
	// the delegate class is nil. This one finds the class registered above through
	// InputMethodServerControllerClass in Info.plist.
	bundle_cls := Id(ObjC.objc_lookUpClass("NSBundle"))
	if bundle_cls == nil {
		return false
	}
	// Resolve the physical bundle when invoked through a symlink (e.g. Homebrew bin/konbu)
	// so NSBundle loads the real Konbu.app Info.plist and bundleIdentifier.
	resolved_bundle := resolve_bundle_from_real_executable(bundle_cls)
	bundle_id: Id = nil
	if len(bundle_id_override) > 0 {
		bundle_id = Id(nsstring_autoreleased(bundle_id_override))
	} else {
		if resolved_bundle != nil {
			bundle_id = intrinsics.objc_send(Id, resolved_bundle, "bundleIdentifier")
		}
		if bundle_id == nil {
			main_bundle := intrinsics.objc_send(Id, bundle_cls, "mainBundle")
			if main_bundle != nil {
				bundle_id = intrinsics.objc_send(Id, main_bundle, "bundleIdentifier")
			}
		}
	}
	if bundle_id == nil {
		return false
	}
	ns_conn := Id(nsstring_autoreleased(connection_name))
	raw_srv := intrinsics.objc_send(Id, srv_cls, "alloc")
	if raw_srv == nil {
		return false
	}
	srv := intrinsics.objc_send(
		Id,
		raw_srv,
		"initWithName:bundleIdentifier:",
		ns_conn,
		bundle_id,
	)
	if srv == nil {
		return false
	}
	defer intrinsics.objc_send(nil, srv, "release")

	if start_only {
		return true
	}
	intrinsics.objc_send(nil, app, "run")
	return true
}

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <Carbon/Carbon.h>
#import <Network/Network.h>

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/statvfs.h>
#include <sys/wait.h>
#include <unistd.h>

_Static_assert((uint64_t)NSNotFound == 0x7FFFFFFFFFFFFFFFULL, "NSNotFound must match imk.NOT_FOUND");
_Static_assert((uint32_t)kTextServiceInputModePropertyTag == 0x696D696DU, "kTextServiceInputModePropertyTag must match imk.TEXT_SERVICE_INPUT_MODE_TAG");
_Static_assert((uint32_t)kTSMDocumentSupportDocumentAccessPropertyTag == 0x64617079U, "kTSMDocumentSupportDocumentAccessPropertyTag must match imk.TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS");
_Static_assert((uint64_t)DISPATCH_PROC_EXIT == (uint64_t)NOTE_EXIT, "DISPATCH_PROC_EXIT must equal NOTE_EXIT");

long konbu_sdk_input_mode_property_tag(void) {
	return (long)kTextServiceInputModePropertyTag;
}

bool konbu_client_supports_property(void *client, uint32_t prop, bool *out_supported) {
	if (!client || !out_supported) {
		return false;
	}
	*out_supported = false;
	@autoreleasepool {
		@try {
			BOOL supported = [(__bridge id<IMKTextInput>)client supportsProperty:(TSMDocumentPropertyTag)prop];
			*out_supported = (supported != NO);
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_bundle_identifier(void *client, char **out_utf8, size_t *out_len) {
	if (!client || !out_utf8 || !out_len) {
		return false;
	}
	*out_utf8 = NULL;
	*out_len = 0;
	@autoreleasepool {
		char *buf = NULL;
		@try {
			NSString *bid = [(__bridge id<IMKTextInput>)client bundleIdentifier];
			if (!bid || [bid length] == 0) {
				return true;
			}
			NSUInteger n = [bid lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
			if (n == 0) {
				return false;
			}
			buf = (char *)malloc((size_t)n);
			if (!buf) {
				return false;
			}
			NSUInteger used = 0;
			BOOL ok = [bid getBytes:buf
				maxLength:n
				usedLength:&used
				encoding:NSUTF8StringEncoding
				options:0
				range:NSMakeRange(0, [bid length])
				remainingRange:NULL];
			if (!ok) {
				free(buf);
				return false;
			}
			*out_utf8 = buf;
			*out_len = (size_t)used;
			return true;
		} @catch (id e) {
			(void)e;
			free(buf);
			return false;
		}
	}
}

bool konbu_client_selected_range(void *client, uint64_t *out_loc, uint64_t *out_len) {
	if (!client || !out_loc || !out_len) {
		return false;
	}
	*out_loc = (uint64_t)NSNotFound;
	*out_len = (uint64_t)NSNotFound;
	@autoreleasepool {
		@try {
			NSRange r = [(__bridge id<IMKTextInput>)client selectedRange];
			*out_loc = (uint64_t)r.location;
			*out_len = (uint64_t)r.length;
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_marked_range(void *client, uint64_t *out_loc, uint64_t *out_len) {
	if (!client || !out_loc || !out_len) {
		return false;
	}
	*out_loc = (uint64_t)NSNotFound;
	*out_len = (uint64_t)NSNotFound;
	@autoreleasepool {
		@try {
			NSRange r = [(__bridge id<IMKTextInput>)client markedRange];
			*out_loc = (uint64_t)r.location;
			*out_len = (uint64_t)r.length;
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_length(void *client, uint64_t *out_len) {
	if (!client || !out_len) {
		return false;
	}
	*out_len = (uint64_t)NSNotFound;
	@autoreleasepool {
		@try {
			NSInteger n = [(__bridge id<IMKTextInput>)client length];
			if (n < 0 || (uint64_t)n >= (uint64_t)NSNotFound) {
				*out_len = (uint64_t)NSNotFound;
			} else {
				*out_len = (uint64_t)n;
			}
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_string_from_range(
	void *client,
	uint64_t loc,
	uint64_t len,
	uint64_t *out_actual_loc,
	uint64_t *out_actual_len,
	uint16_t **out_units,
	size_t *out_unit_len
) {
	if (!client || !out_actual_loc || !out_actual_len || !out_units || !out_unit_len) {
		return false;
	}
	*out_actual_loc = (uint64_t)NSNotFound;
	*out_actual_len = (uint64_t)NSNotFound;
	*out_units = NULL;
	*out_unit_len = 0;
	@autoreleasepool {
		uint16_t *buf = NULL;
		@try {
			NSRange actual = NSMakeRange(NSNotFound, NSNotFound);
			NSString *s = [(__bridge id<IMKTextInput>)client
				stringFromRange:NSMakeRange((NSUInteger)loc, (NSUInteger)len)
				actualRange:&actual];
			*out_actual_loc = (uint64_t)actual.location;
			*out_actual_len = (uint64_t)actual.length;
			if (!s) {
				return false;
			}
			NSUInteger n = [s length];
			if (n > 0) {
				buf = (uint16_t *)malloc((size_t)n * sizeof(uint16_t));
				if (!buf) {
					return false;
				}
				[s getCharacters:buf range:NSMakeRange(0, n)];
				*out_units = buf;
				*out_unit_len = (size_t)n;
			}
			return true;
		} @catch (id e) {
			(void)e;
			free(buf);
			return false;
		}
	}
}

bool konbu_client_insert_text(
	void *client,
	const char *utf8,
	size_t utf8_len,
	uint64_t rep_loc,
	uint64_t rep_len
) {
	if (!client || (utf8_len > 0 && !utf8)) {
		return false;
	}
	@autoreleasepool {
		@try {
			NSString *s = utf8_len == 0
				? @""
				: [[NSString alloc] initWithBytes:utf8 length:(NSUInteger)utf8_len encoding:NSUTF8StringEncoding];
			if (!s) {
				return false;
			}
			[(__bridge id<IMKTextInput>)client
				insertText:s
				replacementRange:NSMakeRange((NSUInteger)rep_loc, (NSUInteger)rep_len)];
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_set_marked_text(
	void *client,
	const char *utf8,
	size_t utf8_len,
	uint64_t sel_loc,
	uint64_t sel_len,
	uint64_t rep_loc,
	uint64_t rep_len
) {
	if (!client || (utf8_len > 0 && !utf8)) {
		return false;
	}
	@autoreleasepool {
		@try {
			NSString *s = utf8_len == 0
				? @""
				: [[NSString alloc] initWithBytes:utf8 length:(NSUInteger)utf8_len encoding:NSUTF8StringEncoding];
			if (!s) {
				return false;
			}
			id mark = s;
			if (sel_len && sel_loc <= s.length && sel_len <= s.length - sel_loc) {
				NSMutableAttributedString *styled = [[NSMutableAttributedString alloc]
					initWithString:s attributes:@{NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)}];
				NSRange focus = NSMakeRange(sel_loc, sel_len);
				[styled addAttributes:@{NSUnderlineStyleAttributeName: @(NSUnderlineStyleThick),
					NSUnderlineColorAttributeName: NSColor.controlAccentColor} range:focus];
				mark = styled;
			}
			[(__bridge id<IMKTextInput>)client
				setMarkedText:mark
				selectionRange:NSMakeRange((NSUInteger)sel_loc, (NSUInteger)sel_len)
				replacementRange:NSMakeRange((NSUInteger)rep_loc, (NSUInteger)rep_len)];
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_set_marked_text_ghost(
	void *client,
	const char *utf8,
	size_t utf8_len,
	uint64_t sel_loc,
	uint64_t sel_len,
	uint64_t rep_loc,
	uint64_t rep_len,
	uint64_t ghost_loc,
	uint64_t ghost_len
) {
	if (!client || (utf8_len > 0 && !utf8)) {
		return false;
	}
	@autoreleasepool {
		@try {
			NSString *s = utf8_len == 0
				? @""
				: [[NSString alloc] initWithBytes:utf8 length:(NSUInteger)utf8_len encoding:NSUTF8StringEncoding];
			if (!s) {
				return false;
			}
			id mark = s;
			if (ghost_len > 0 && ghost_loc <= s.length && ghost_len <= s.length - ghost_loc) {
				NSMutableAttributedString *styled = [[NSMutableAttributedString alloc] initWithString:s];
				if (ghost_loc > 0) {
					[styled addAttributes:@{
						NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
					} range:NSMakeRange(0, (NSUInteger)ghost_loc)];
				}
				[styled addAttributes:@{
					NSForegroundColorAttributeName: NSColor.placeholderTextColor,
					NSUnderlineStyleAttributeName: @(NSUnderlineStyleNone),
				} range:NSMakeRange((NSUInteger)ghost_loc, (NSUInteger)ghost_len)];
				mark = styled;
			}
			[(__bridge id<IMKTextInput>)client
				setMarkedText:mark
				selectionRange:NSMakeRange((NSUInteger)sel_loc, (NSUInteger)sel_len)
				replacementRange:NSMakeRange((NSUInteger)rep_loc, (NSUInteger)rep_len)];
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_select_input_mode(
	void *client,
	const char *utf8,
	size_t utf8_len
) {
	if (!client || !utf8 || utf8_len == 0) {
		return false;
	}
	@autoreleasepool {
		@try {
			NSString *s = [[NSString alloc] initWithBytes:utf8 length:(NSUInteger)utf8_len encoding:NSUTF8StringEncoding];
			if (!s) {
				return false;
			}
			[(__bridge id<IMKTextInput>)client selectInputMode:s];
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_current_input_source_id(char *out_utf8, size_t cap, size_t *out_len) {
	if (!out_utf8 || cap == 0 || !out_len) {
		return false;
	}
	*out_len = 0;
	@autoreleasepool {
		TISInputSourceRef src = NULL;
		@try {
			src = TISCopyCurrentKeyboardInputSource();
			if (!src) {
				return false;
			}
			bool ok = false;
			CFStringRef sid = (CFStringRef)TISGetInputSourceProperty(src, kTISPropertyInputSourceID);
			if (sid && CFGetTypeID(sid) == CFStringGetTypeID()) {
				NSString *ns = (__bridge NSString *)sid;
				NSUInteger n = [ns lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
				if (n > 0 && n <= (NSUInteger)cap) {
					NSUInteger used = 0;
					if ([ns getBytes:out_utf8
						maxLength:(NSUInteger)cap
						usedLength:&used
						encoding:NSUTF8StringEncoding
						options:0
						range:NSMakeRange(0, [ns length])
						remainingRange:NULL]) {
						*out_len = (size_t)used;
						ok = true;
					}
				}
			}
			return ok;
		} @catch (id e) {
			(void)e;
			return false;
		} @finally {
			if (src) {
				CFRelease(src);
			}
		}
	}
}

bool konbu_client_window_level(void *client, int32_t *out_level) {
	if (!client || !out_level) {
		return false;
	}
	*out_level = 0;
	@autoreleasepool {
		@try {
			CGWindowLevel lvl = [(__bridge id<IMKTextInput>)client windowLevel];
			*out_level = (int32_t)lvl;
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

bool konbu_client_first_rect(
	void *client,
	uint64_t loc,
	uint64_t len,
	int64_t marked_offset,
	uint64_t *out_actual_loc,
	uint64_t *out_actual_len,
	double *out_x,
	double *out_y,
	double *out_w,
	double *out_h
) {
	if (!client || !out_actual_loc || !out_actual_len || !out_x || !out_y || !out_w || !out_h) {
		return false;
	}
	*out_actual_loc = (uint64_t)NSNotFound;
	*out_actual_len = (uint64_t)NSNotFound;
	*out_x = 0;
	*out_y = 0;
	*out_w = 0;
	*out_h = 0;
	@autoreleasepool {
		@try {
			NSRange actual = NSMakeRange(NSNotFound, NSNotFound);
			id<IMKTextInput> input = (__bridge id<IMKTextInput>)client;
			// IMK's candidate anchor uses a UTF-16 index relative to the
			// inline session. Document selections still use absolute ranges.
			// Adjust raw IMK markedRange by marked_offset (raw - real) so
			// post-undo anchors resolve the true segment index.
			if (len > 0) {
				@try {
					NSRange marked = [input markedRange];
					if (marked.location != NSNotFound) {
						bool valid_real = true;
						uint64_t real_marked_loc = (uint64_t)marked.location;
						if (marked_offset > 0) {
							uint64_t off = (uint64_t)marked_offset;
							if (real_marked_loc < off) {
								valid_real = false;
							} else {
								real_marked_loc -= off;
							}
						} else if (marked_offset < 0) {
							uint64_t off = (uint64_t)(-(marked_offset + 1)) + 1ULL;
							if (real_marked_loc > (uint64_t)NSNotFound - 1ULL - off) {
								valid_real = false;
							} else {
								real_marked_loc += off;
							}
						}
						if (valid_real && loc >= real_marked_loc &&
						    loc - real_marked_loc < (uint64_t)marked.length) {
							NSRect line = NSZeroRect;
							[input attributesForCharacterIndex:(NSUInteger)(loc - real_marked_loc) lineHeightRectangle:&line];
							if (line.size.height > 0 && line.size.width >= 0) {
								*out_actual_loc = loc;
								*out_actual_len = 0;
								*out_x = line.origin.x;
								*out_y = line.origin.y;
								*out_w = line.size.width;
								*out_h = line.size.height;
								return true;
							}
						}
					}
				} @catch (id exception) {
					// Some clients only support firstRectForCharacterRange.
				}
			}
			NSRect r = [input
				firstRectForCharacterRange:NSMakeRange((NSUInteger)loc, (NSUInteger)len)
				actualRange:&actual];
			*out_actual_loc = (uint64_t)actual.location;
			*out_actual_len = (uint64_t)actual.length;
			*out_x = (double)r.origin.x;
			// InputMethodKit hands over the client's rectangle raised by its own height: measured on
			// macOS 27 with NSTextView at line heights of 23, 35 and 61 points (y + height arrives as
			// y, the height is right). attributesForCharacterIndex: above is not affected.
			*out_y = (double)(r.origin.y - r.size.height);
			*out_w = (double)r.size.width;
			*out_h = (double)r.size.height;
			return true;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

void konbu_client_free(void *ptr) {
	free(ptr);
}

void *konbu_privacy_timer_create(void (*handler)(void *), void *ctx) {
	if (!handler) {
		return NULL;
	}
	dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
	if (!src) {
		return NULL;
	}
	dispatch_set_context(src, ctx);
	dispatch_source_set_event_handler_f(src, handler);
	dispatch_source_set_timer(src, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
	dispatch_resume(src);
	return (void *)CFBridgingRetain(src);
}

void konbu_privacy_timer_arm(void *timer, int64_t delay_ns, uint64_t leeway_ns) {
	if (!timer) {
		return;
	}
	dispatch_source_t src = (__bridge dispatch_source_t)timer;
	dispatch_source_set_timer(src, dispatch_time(DISPATCH_TIME_NOW, delay_ns), DISPATCH_TIME_FOREVER, leeway_ns);
}

void konbu_privacy_timer_disarm(void *timer) {
	if (!timer) {
		return;
	}
	dispatch_source_t src = (__bridge dispatch_source_t)timer;
	dispatch_source_set_timer(src, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
}

void konbu_privacy_timer_destroy(void *timer) {
	if (!timer) {
		return;
	}
	dispatch_source_t src = (dispatch_source_t)CFBridgingRelease(timer);
	dispatch_source_cancel(src);
}

typedef struct {
	dispatch_source_t src;
	void (*handler)(int32_t pid, void *ctx);
	void *ctx;
	int32_t pid;
} konbu_proc_watch_t;

static void konbu_proc_watch_event(void *raw) {
	konbu_proc_watch_t *w = (konbu_proc_watch_t *)raw;
	if (!w || !w->src || dispatch_source_testcancel(w->src) != 0) {
		return;
	}
	if (w->handler) {
		w->handler(w->pid, w->ctx);
	}
}

static void konbu_proc_watch_cancel(void *raw) {
	konbu_proc_watch_t *w = (konbu_proc_watch_t *)raw;
	if (!w) {
		return;
	}
	w->src = NULL;
	free(w);
}

void *konbu_proc_watch_create(int32_t pid, void (*handler)(int32_t pid, void *ctx), void *ctx) {
	if (pid <= 0 || !handler) {
		return NULL;
	}
	konbu_proc_watch_t *w = (konbu_proc_watch_t *)calloc(1, sizeof(konbu_proc_watch_t));
	if (!w) {
		return NULL;
	}
	dispatch_source_t src = dispatch_source_create(
		DISPATCH_SOURCE_TYPE_PROC,
		(uintptr_t)(pid_t)pid,
		NOTE_EXIT,
		dispatch_get_main_queue()
	);
	if (!src) {
		free(w);
		return NULL;
	}
	w->src = src;
	w->handler = handler;
	w->ctx = ctx;
	w->pid = pid;
	dispatch_set_context(src, w);
	dispatch_source_set_event_handler_f(src, konbu_proc_watch_event);
	dispatch_source_set_cancel_handler_f(src, konbu_proc_watch_cancel);
	dispatch_resume(src);
	return (void *)CFBridgingRetain(src);
}

void konbu_proc_watch_destroy(void *watch) {
	if (!watch) {
		return;
	}
	dispatch_source_t src = (dispatch_source_t)CFBridgingRelease(watch);
	dispatch_source_cancel(src);
}

typedef struct {
	void *src_ref;
	pid_t pid;
	bool done;
} konbu_reaper_t;

static dispatch_queue_t konbu_reaper_queue(void) {
	static dispatch_queue_t q = NULL;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		q = dispatch_queue_create("dev.tacogips.konbu.reaper", DISPATCH_QUEUE_SERIAL);
	});
	return q;
}

static void konbu_reaper_try_reap(konbu_reaper_t *rp) {
	if (!rp || rp->done) {
		return;
	}
	int st = 0;
	pid_t w;
	do {
		w = waitpid(rp->pid, &st, WNOHANG);
	} while (w < 0 && errno == EINTR);
	if (w == rp->pid || (w < 0 && errno == ECHILD)) {
		rp->done = true;
		if (rp->src_ref) {
			dispatch_source_t src = (__bridge dispatch_source_t)rp->src_ref;
			dispatch_source_cancel(src);
		}
	}
}

static void konbu_reaper_event(void *raw) {
	konbu_reaper_t *rp = (konbu_reaper_t *)raw;
	if (!rp || rp->done || !rp->src_ref) {
		return;
	}
	dispatch_source_t src = (__bridge dispatch_source_t)rp->src_ref;
	if (dispatch_source_testcancel(src) != 0) {
		return;
	}
	konbu_reaper_try_reap(rp);
	if (!rp->done) {
		// On macOS/XNU, NOTE_EXIT can fire inside exit1() microseconds before
		// p_stat becomes SZOMB, making waitpid(WNOHANG) return 0 while NOTE_EXIT
		// will not fire again. Finish reaping off the main/reaper queue.
		pid_t pid = rp->pid;
		rp->done = true;
		dispatch_source_cancel(src);
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			int st = 0;
			pid_t w;
			do {
				w = waitpid(pid, &st, 0);
			} while (w < 0 && errno == EINTR);
		});
	}
}

static void konbu_reaper_cancel(void *raw) {
	konbu_reaper_t *rp = (konbu_reaper_t *)raw;
	if (!rp) {
		return;
	}
	if (rp->src_ref) {
		(void)CFBridgingRelease(rp->src_ref);
		rp->src_ref = NULL;
	}
	free(rp);
}

static void konbu_reaper_start(void *raw) {
	konbu_reaper_t *rp = (konbu_reaper_t *)raw;
	if (!rp) {
		return;
	}
	int st = 0;
	pid_t w;
	do {
		w = waitpid(rp->pid, &st, WNOHANG);
	} while (w < 0 && errno == EINTR);
	if (w == rp->pid || (w < 0 && errno == ECHILD)) {
		free(rp);
		return;
	}
	dispatch_source_t src = dispatch_source_create(
		DISPATCH_SOURCE_TYPE_PROC,
		(uintptr_t)rp->pid,
		NOTE_EXIT,
		konbu_reaper_queue()
	);
	if (!src) {
		free(rp);
		return;
	}
	rp->src_ref = (void *)CFBridgingRetain(src);
	dispatch_set_context(src, rp);
	dispatch_source_set_event_handler_f(src, konbu_reaper_event);
	dispatch_source_set_cancel_handler_f(src, konbu_reaper_cancel);
	dispatch_resume(src);
	konbu_reaper_try_reap(rp);
}

// Detached NOTE_EXIT reaper owning only `pid` (no pointer to Auto_Download_Host),
// so stopped children are always reaped without leaking zombies or risking UAF.
void konbu_reap_pid_async(int32_t pid) {
	if (pid <= 0) {
		return;
	}
	int st = 0;
	pid_t w;
	do {
		w = waitpid((pid_t)pid, &st, WNOHANG);
	} while (w < 0 && errno == EINTR);
	if (w == (pid_t)pid || (w < 0 && errno == ECHILD)) {
		return;
	}
	konbu_reaper_t *rp = (konbu_reaper_t *)calloc(1, sizeof(konbu_reaper_t));
	if (!rp) {
		return;
	}
	rp->pid = (pid_t)pid;
	dispatch_async_f(konbu_reaper_queue(), rp, konbu_reaper_start);
}

typedef struct {
	dispatch_source_t src;
	void (*handler)(int32_t fd, void *ctx);
	void *ctx;
	int32_t fd;
	bool cancelled;
} konbu_fd_watch_t;

static void konbu_fd_watch_event(void *raw) {
	konbu_fd_watch_t *w = (konbu_fd_watch_t *)raw;
	if (!w || w->cancelled || !w->src || dispatch_source_testcancel(w->src) != 0) {
		return;
	}
	if (w->handler) {
		w->handler(w->fd, w->ctx);
	}
}

static void konbu_fd_watch_cancel(void *raw) {
	konbu_fd_watch_t *w = (konbu_fd_watch_t *)raw;
	if (!w) {
		return;
	}
	if (w->fd >= 0) {
		close((int)w->fd);
		w->fd = -1;
	}
	w->src = NULL;
	free(w);
}

void *konbu_fd_read_watch_create(int32_t fd, void (*handler)(int32_t fd, void *ctx), void *ctx) {
	if (fd < 0 || !handler) {
		return NULL;
	}
	konbu_fd_watch_t *w = (konbu_fd_watch_t *)calloc(1, sizeof(konbu_fd_watch_t));
	if (!w) {
		return NULL;
	}
	dispatch_source_t src = dispatch_source_create(
		DISPATCH_SOURCE_TYPE_READ,
		(uintptr_t)fd,
		0,
		dispatch_get_main_queue()
	);
	if (!src) {
		free(w);
		return NULL;
	}
	w->src = src;
	w->handler = handler;
	w->ctx = ctx;
	w->fd = fd;
	dispatch_set_context(src, w);
	dispatch_source_set_event_handler_f(src, konbu_fd_watch_event);
	dispatch_source_set_cancel_handler_f(src, konbu_fd_watch_cancel);
	dispatch_resume(src);
	return (void *)CFBridgingRetain(src);
}

void konbu_fd_read_watch_destroy(void *watch) {
	if (!watch) {
		return;
	}
	dispatch_source_t src = (dispatch_source_t)CFBridgingRelease(watch);
	konbu_fd_watch_t *w = (konbu_fd_watch_t *)dispatch_get_context(src);
	if (w) {
		w->cancelled = true;
	}
	dispatch_source_cancel(src);
}

typedef struct {
	void *monitor;
	void (*handler)(int32_t status, void *ctx);
	void *ctx;
	bool cancelled;
} konbu_net_mon_t;

void *konbu_net_monitor_create(void (*handler)(int32_t status, void *ctx), void *ctx) {
	if (!handler) {
		return NULL;
	}
	konbu_net_mon_t *m = (konbu_net_mon_t *)calloc(1, sizeof(konbu_net_mon_t));
	if (!m) {
		return NULL;
	}
	nw_path_monitor_t mon = nw_path_monitor_create();
	if (!mon) {
		free(m);
		return NULL;
	}
	m->monitor = (void *)CFBridgingRetain(mon);
	m->handler = handler;
	m->ctx = ctx;
	m->cancelled = false;
	nw_path_monitor_set_queue(mon, dispatch_get_main_queue());
	nw_path_monitor_set_update_handler(mon, ^(nw_path_t path) {
		if (m->cancelled) {
			return;
		}
		nw_path_status_t st = nw_path_get_status(path);
		int32_t code = 1; // Offline
		if (st == nw_path_status_satisfied) {
			if (nw_path_is_expensive(path)) {
				code = 2; // Expensive
			} else if (nw_path_is_constrained(path)) {
				code = 3; // Constrained
			} else {
				code = 0; // Ok
			}
		}
		if (m->handler) {
			m->handler(code, m->ctx);
		}
	});
	nw_path_monitor_set_cancel_handler(mon, ^{
		if (m->monitor) {
			(void)CFBridgingRelease(m->monitor);
			m->monitor = NULL;
		}
		free(m);
	});
	nw_path_monitor_start(mon);
	return (void *)m;
}

void konbu_net_monitor_destroy(void *handle) {
	if (!handle) {
		return;
	}
	konbu_net_mon_t *m = (konbu_net_mon_t *)handle;
	m->cancelled = true;
	if (m->monitor) {
		nw_path_monitor_t mon = (__bridge nw_path_monitor_t)m->monitor;
		nw_path_monitor_cancel(mon);
	}
}

bool konbu_free_disk_bytes(const char *path, uint64_t *out_bytes) {
	if (!path || !out_bytes) {
		return false;
	}
	*out_bytes = 0;
	struct statvfs sv;
	if (statvfs(path, &sv) != 0) {
		return false;
	}
	uint64_t frsize = (uint64_t)(sv.f_frsize > 0 ? sv.f_frsize : sv.f_bsize);
	uint64_t avail = (uint64_t)sv.f_bavail;
	if (frsize > 0 && avail > UINT64_MAX / frsize) {
		*out_bytes = UINT64_MAX;
	} else {
		*out_bytes = avail * frsize;
	}
	return true;
}

bool konbu_activate_pid(int32_t pid) {
	if (pid <= 0) {
		return false;
	}
	@autoreleasepool {
		@try {
			NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid];
			if (!app || [app isTerminated]) {
				return false;
			}
			return [app activateWithOptions:0] != NO;
		} @catch (id e) {
			(void)e;
			return false;
		}
	}
}

// Read only the system word list. Never send typed text to a spell checker
// or retain a lookup key. Fall back to the small built-in list if unavailable.
bool konbu_english_word(const uint8_t *word, size_t n) {
	static NSData *words;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		words = [NSData dataWithContentsOfFile:@"/usr/share/dict/words"
		                              options:NSDataReadingMappedIfSafe error:NULL];
	});
	const char *bytes = words.bytes;
	size_t lo = 0, hi = words.length;
	if (!bytes || !word || !n) return false;
	while (lo < hi) {
		size_t start = lo + (hi - lo) / 2;
		while (start > lo && bytes[start - 1] != '\n') --start;
		size_t end = start;
		while (end < hi && bytes[end] != '\n') ++end;
		size_t len = end - start;
		int cmp = strncasecmp(bytes + start, (const char *)word, MIN(n, len));
		if (!cmp && len == n) return true;
		if (cmp < 0 || (!cmp && len < n)) lo = end + 1;
		else hi = start;
	}
	return false;
}

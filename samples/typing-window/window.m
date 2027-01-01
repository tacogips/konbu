// A window with one text view which types a list of steps into itself through the
// real input method. Key events go only to this view, never to another app.
//
//   window STEPS LOG MOVIE|- MAXWAIT
//
// Stops as soon as the user touches the keyboard or mouse, or another app comes to
// the front, and puts the input source back. Steps: see README.md.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <IOKit/IOKitLib.h>

static NSTextView *view;
static NSTextField *title, *caps;
static NSArray<NSString *> *steps;
static NSMutableArray<NSString *> *pressed;
static NSUInteger at;
static FILE *out;
static NSString *sourceBefore;
static NSTask *recorder;
static double pace = 0.11;

static double number(const char *name, double standard) {
	const char *s = getenv(name);
	return s ? atof(s) : standard;
}

// Seconds since the last real input. Events made by this program do not count.
static double idle(void) {
	io_service_t service = IOServiceGetMatchingService(0, IOServiceMatching("IOHIDSystem"));
	int64_t value = 0;
	CFNumberRef n = IORegistryEntryCreateCFProperty(service, CFSTR("HIDIdleTime"), 0, 0);
	if (n) {
		CFNumberGetValue(n, kCFNumberSInt64Type, &value);
		CFRelease(n);
	}
	IOObjectRelease(service);
	return value / 1e9;
}

static NSString *currentSource(void) {
	TISInputSourceRef s = TISCopyCurrentKeyboardInputSource();
	NSString *name = [(__bridge NSString *)TISGetInputSourceProperty(s, kTISPropertyInputSourceID) copy];
	CFRelease(s);
	return name;
}

static BOOL selectSource(NSString *name) {
	NSDictionary *filter = @{(__bridge id)kTISPropertyInputSourceID : name};
	NSArray *found = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, false));
	return found.count && TISSelectInputSource((__bridge TISInputSourceRef)found[0]) == noErr;
}

static const char *shown(NSString *s) {
	return [s stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"].UTF8String;
}

static CGFloat mainHeight(void) { return NSScreen.screens.firstObject.frame.size.height; }

// "x,y,w,h" with the origin at the top left, as screencapture wants it.
static NSString *captureRect(NSRect r) {
	return [NSString stringWithFormat:@"-R%.0f,%.0f,%.0f,%.0f", r.origin.x, mainHeight() - NSMaxY(r), r.size.width, r.size.height];
}

@interface KeyWindow : NSWindow
@end
@implementation KeyWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface TypingView : NSTextView
@end
@implementation TypingView
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
	NSRect r = [super firstRectForCharacterRange:range actualRange:actual];
	if (getenv("ASK")) fprintf(out, "  asked %s -> %s\n", NSStringFromRange(range).UTF8String, NSStringFromRect(r).UTF8String);
	return r;
}
@end

static void finish(NSString *why) {
	fprintf(out, "END %s at %lu/%lu text=[%s]\n", why.UTF8String, (unsigned long)at, (unsigned long)steps.count, shown(view.string));
	fclose(out);
	if (recorder.isRunning) {
		[recorder interrupt];
		[recorder waitUntilExit];
	}
	selectSource(sourceBefore);
	exit([why isEqual:@"done"] ? 0 : 3);
}

static void logState(NSString *name) {
	fprintf(out, "%s: [%s] marked=%s sel=%s\n", name.UTF8String, shown(view.string), NSStringFromRange(view.markedRange).UTF8String, NSStringFromRange(view.selectedRange).UTF8String);
	NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
	for (NSDictionary *w in windows) {
		if (![w[(id)kCGWindowOwnerName] isEqual:@"Konbu"]) continue;
		CGRect b;
		CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &b);
		CGFloat top = mainHeight() - b.origin.y;
		fprintf(out, "  konbu window top=%.1f bottom=%.1f x=%.1f w=%.1f h=%.1f\n", top, top - b.size.height, b.origin.x, b.size.width, b.size.height);
	}
	fflush(out);
}

static void pressKey(CGKeyCode code, CGEventFlags flags) {
	for (int down = 1; down >= 0; down--) {
		CGEventRef e = CGEventCreateKeyboardEvent(NULL, code, down);
		CGEventSetFlags(e, flags);
		NSEvent *event = [NSEvent eventWithCGEvent:e];
		if (down) [view keyDown:event];
		else [view keyUp:event];
		CFRelease(e);
	}
}

static void showPressed(NSString *name) {
	if (!name.length) return;
	[pressed addObject:name];
	while (pressed.count > 12) [pressed removeObjectAtIndex:0];
	NSMutableAttributedString *line = [NSMutableAttributedString new];
	for (NSUInteger i = 0; i < pressed.count; i++) {
		BOOL last = i + 1 == pressed.count;
		NSDictionary *look = @{
			NSFontAttributeName : [NSFont systemFontOfSize:34 weight:last ? NSFontWeightSemibold : NSFontWeightRegular],
			NSForegroundColorAttributeName : [NSColor colorWithWhite:0.25 alpha:last ? 1 : 0.35],
		};
		[line appendAttributedString:[[NSAttributedString alloc] initWithString:[pressed[i] stringByAppendingString:@"  "] attributes:look]];
	}
	caps.attributedStringValue = line;
}

static void clickCharacter(NSUInteger index) {
	NSRect r = [view firstRectForCharacterRange:NSMakeRange(index, 1) actualRange:NULL];
	NSPoint p = [view.window convertPointFromScreen:NSMakePoint(r.origin.x + 2, NSMidY(r))];
	NSEvent * (^mouse)(NSEventType) = ^(NSEventType type) {
		return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
	};
	// The view waits for "up" inside "down", so "up" has to be in the queue first.
	[NSApp postEvent:mouse(NSEventTypeLeftMouseUp) atStart:NO];
	[view.window sendEvent:mouse(NSEventTypeLeftMouseDown)];
}

static void leaveView(void) {
	static NSTextView *other;
	if (!other) {
		other = [[NSTextView alloc] initWithFrame:NSMakeRect(5, 5, 60, 20)];
		[view.window.contentView addSubview:other];
	}
	[view.window makeFirstResponder:other];
}

static void next(void) {
	if (at >= steps.count) finish(@"done");
	if (idle() < 1.2) finish(@"user-active");
	if (!NSApp.isActive) finish(@"not-active");
	NSArray<NSString *> *p = [steps[at++] componentsSeparatedByString:@"\t"];
	NSString *op = p[0], *arg = p.count > 1 ? p[1] : @"";
	double wait = pace;
	if ([op isEqual:@"k"] && p.count > 2) {
		pressKey(arg.intValue, strtoull(p[2].UTF8String, 0, 16));
		if (p.count > 3) showPressed(p[3]);
		wait = p.count > 4 ? p[4].doubleValue : pace * (0.75 + 0.5 * drand48());
	} else if ([op isEqual:@"w"]) {
		wait = arg.doubleValue;
	} else if ([op isEqual:@"s"]) {
		logState(arg);
		wait = 0.01;
	} else if ([op isEqual:@"i"]) {
		BOOL ok = selectSource(arg);
		fprintf(out, "select %s %d now %s\n", arg.UTF8String, ok, currentSource().UTF8String);
		wait = 1.2;
	} else if ([op isEqual:@"t"]) {
		title.stringValue = arg;
		wait = 0.05;
	} else if ([op isEqual:@"set"]) {
		// Replacing the text under an open composition raises an exception in AppKit.
		if (view.hasMarkedText) {
			[view.inputContext discardMarkedText];
			[view unmarkText];
		}
		[view setString:arg];
		[view setSelectedRange:NSMakeRange(view.string.length, 0)];
		wait = 0.4;
	} else if ([op isEqual:@"all"]) {
		[view setSelectedRange:NSMakeRange(0, view.string.length)];
		wait = 0.8;
	} else if ([op isEqual:@"click"]) {
		clickCharacter(arg.intValue);
		wait = 0.7;
	} else if ([op isEqual:@"blur"]) {
		leaveView();
		wait = 0.7;
	} else if ([op isEqual:@"focus"]) {
		[view.window makeFirstResponder:view];
		[view setSelectedRange:NSMakeRange(view.string.length, 0)];
		wait = 0.7;
	} else if ([op isEqual:@"shot"]) {
		NSTask *t = [NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[ @"-x", captureRect(view.window.frame), arg ]];
		[t waitUntilExit];
		wait = 0.1;
	} else if ([op isEqual:@"clearkeys"]) {
		[pressed removeAllObjects];
		caps.stringValue = @"";
		wait = 0.01;
	} else if ([op isEqual:@"pace"]) {
		pace = arg.doubleValue;
		wait = 0.01;
	} else if (op.length && ![op hasPrefix:@"#"]) {
		fprintf(out, "unknown step: %s\n", op.UTF8String);
		finish(@"bad-step");
	}
	dispatch_after(dispatch_time(0, wait * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ next(); });
}

// 16:9, at most 1600 points wide, in the middle of the widest screen.
static NSRect windowRect(void) {
	NSScreen *screen = NSScreen.screens.firstObject;
	for (NSScreen *s in NSScreen.screens)
		if (s.frame.size.width > screen.frame.size.width) screen = s;
	NSRect f = screen.frame;
	CGFloat w = MIN(1600, f.size.width), h = w * 9 / 16;
	if (h > f.size.height - 60) {
		h = f.size.height - 60;
		w = h * 16 / 9;
	}
	return NSMakeRect(f.origin.x + (f.size.width - w) / 2, f.origin.y + (f.size.height - h) / 2 - 10 + number("DY", 0), w, h);
}

static void buildWindow(NSRect r) {
	BOOL dark = getenv("DARK") != NULL;
	CGFloat w = r.size.width, h = r.size.height;
	KeyWindow *window = [[KeyWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
	window.releasedWhenClosed = NO;
	window.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
	NSView *root = window.contentView;
	root.wantsLayer = YES;
	root.layer.backgroundColor = (dark ? [NSColor colorWithWhite:0.10 alpha:1] : [NSColor colorWithSRGBRed:.957 green:.945 blue:.91 alpha:1]).CGColor;

	NSView *card = [[NSView alloc] initWithFrame:NSMakeRect(w * .08, h * .20, w * .84, h * .60)];
	card.wantsLayer = YES;
	card.layer.backgroundColor = [NSColor colorWithWhite:dark ? 0.16 : 1 alpha:1].CGColor;
	card.layer.cornerRadius = 24;
	[root addSubview:card];

	title = [NSTextField labelWithString:@""];
	title.frame = NSMakeRect(w * .08, h * .85, w * .84, 50);
	title.font = [NSFont systemFontOfSize:30 weight:NSFontWeightSemibold];
	title.textColor = [NSColor colorWithSRGBRed:.30 green:.42 blue:.22 alpha:1];
	[root addSubview:title];
	caps = [NSTextField labelWithString:@""];
	caps.frame = NSMakeRect(w * .08, h * .07, w * .84, 60);
	[root addSubview:caps];

	NSMutableParagraphStyle *lines = [NSMutableParagraphStyle new];
	lines.lineSpacing = number("LS", 14);
	view = [[TypingView alloc] initWithFrame:NSInsetRect(card.bounds, 48, 40)];
	view.defaultParagraphStyle = lines;
	view.font = [NSFont systemFontOfSize:number("FS", 52)];
	view.typingAttributes = @{
		NSFontAttributeName : view.font,
		NSParagraphStyleAttributeName : lines,
		NSForegroundColorAttributeName : dark ? NSColor.whiteColor : NSColor.blackColor,
	};
	view.insertionPointColor = dark ? NSColor.whiteColor : NSColor.blackColor;
	view.richText = NO;
	view.allowsUndo = YES;
	view.drawsBackground = NO;
	view.automaticSpellingCorrectionEnabled = NO;
	view.continuousSpellCheckingEnabled = NO;
	[card addSubview:view];
	[window makeKeyAndOrderFront:nil];
	[window makeFirstResponder:view];
}

int main(int argc, char **argv) {
	@autoreleasepool {
		if (argc != 5) {
			fprintf(stderr, "usage: window STEPS LOG MOVIE|- MAXWAIT\n");
			return 2;
		}
		NSString *text = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil];
		out = fopen(argv[2], "w");
		if (!text || !out) {
			fprintf(stderr, "cannot open the steps or the log\n");
			return 2;
		}
		steps = [[text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"];
		pressed = [NSMutableArray new];
		NSString *movie = @(argv[3]);

		double end = CFAbsoluteTimeGetCurrent() + atof(argv[4]);
		while (idle() < 8) {
			if (CFAbsoluteTimeGetCurrent() > end) {
				fprintf(out, "END user busy\n");
				return 4;
			}
			[NSThread sleepForTimeInterval:1];
		}
		sourceBefore = currentSource();
		[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
		NSRect r = windowRect();
		buildWindow(r);
		[NSApp activateIgnoringOtherApps:YES];
		dispatch_after(dispatch_time(0, 1.0 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
			if (![movie isEqual:@"-"]) {
				recorder = [NSTask new];
				recorder.launchPath = @"/usr/sbin/screencapture";
				recorder.arguments = @[ @"-v", @"-x", captureRect(r), movie ];
				recorder.standardInput = [NSPipe pipe];
				[recorder launch];
			}
			dispatch_after(dispatch_time(0, 2.0 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ next(); });
		});
		[NSApp run];
	}
}

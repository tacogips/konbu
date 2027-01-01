// Two fields in a WebKit view, typed into through the real input method: mode switch,
// change of field by script, Tab and click, and a switch to ABC while composing.
// Prints the text of both fields after each case. Keys go only to this process.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <WebKit/WebKit.h>

static WKWebView *web;
static NSWindow *window;
static double when = 0;
static NSString *const ROMAJI = @"dev.tacogips.inputmethod.konbu.Japanese";
static NSString *const KANA = @"dev.tacogips.inputmethod.konbu.Kana";
static NSString *const ABC = @"com.apple.keylayout.ABC";
static const int DENSHA[] = {2, 14, 45, 1, 4, 0}; // d e n s h a

@interface KeyWindow : NSWindow
@end
@implementation KeyWindow
- (BOOL)canBecomeKeyWindow { return YES; }
@end

static double idle(void) { return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType); }

static NSString *currentSource(void) {
	TISInputSourceRef s = TISCopyCurrentKeyboardInputSource();
	NSString *name = [(__bridge NSString *)TISGetInputSourceProperty(s, kTISPropertyInputSourceID) copy];
	CFRelease(s);
	return name;
}

static void selectSource(NSString *name) {
	NSDictionary *filter = @{(__bridge id)kTISPropertyInputSourceID : name};
	NSArray *found = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, false));
	if (found.count) TISSelectInputSource((__bridge TISInputSourceRef)found[0]);
}

// Runs `block` `delay` seconds after the step before it.
static void then(double delay, dispatch_block_t block) {
	when += delay;
	dispatch_after(dispatch_time(0, when * NSEC_PER_SEC), dispatch_get_main_queue(), block);
}

static void pressKey(int code) {
	if (!NSApp.isActive || !window.isKeyWindow) return;
	for (int down = 1; down >= 0; down--) {
		CGEventRef e = CGEventCreateKeyboardEvent(NULL, code, down);
		CGEventSetFlags(e, 0);
		CGEventPostToPid(getpid(), e);
		CFRelease(e);
		usleep(30000);
	}
}

static void script(NSString *code) { [web evaluateJavaScript:code completionHandler:nil]; }

static void print(NSString *name) {
	[web evaluateJavaScript:@"JSON.stringify([a.value,b.value,document.activeElement.id])"
		completionHandler:^(id value, NSError *error) {
			printf("%s: %s\n", name.UTF8String, [[value description] UTF8String]);
			fflush(stdout);
		}];
}

static void typeWord(void) {
	for (size_t i = 0; i < sizeof DENSHA / sizeof *DENSHA; i++) {
		int code = DENSHA[i];
		then(0.12, ^{ pressKey(code); });
	}
	then(1, ^{});
}

static void startOver(void) {
	then(0.3, ^{
		selectSource(ROMAJI);
		script(@"a.value='';b.value='';a.focus()");
	});
	then(1.2, ^{});
}

static void clickSecondField(void) {
	for (int up = 0; up < 2; up++) {
		NSEvent *e = [NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown location:NSMakePoint(300, 190) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
		[window sendEvent:e];
	}
}

int main(void) {
	@autoreleasepool {
		double end = CFAbsoluteTimeGetCurrent() + 60;
		while (idle() < 8) {
			if (CFAbsoluteTimeGetCurrent() > end) {
				puts("user busy");
				return 4;
			}
			usleep(300000);
		}
		NSString *before = currentSource();
		[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
		window = [[KeyWindow alloc] initWithContentRect:NSMakeRect(100, 200, 900, 400) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
		web = [[WKWebView alloc] initWithFrame:window.contentView.bounds];
		[window.contentView addSubview:web];
		[web loadHTMLString:@"<style>body{margin:40px}textarea{font:30px -apple-system;width:600px;height:90px}</style><textarea id=a></textarea><br><textarea id=b></textarea>" baseURL:nil];
		[window makeKeyAndOrderFront:nil];
		[window makeFirstResponder:web];
		[NSApp activateIgnoringOtherApps:YES];
		then(1.5, ^{});

		startOver();
		typeWord();
		then(0, ^{ print(@"typed"); });
		then(0.3, ^{ selectSource(KANA); });
		then(1, ^{ print(@"after a switch to Kana"); });

		startOver();
		typeWord();
		then(0, ^{ script(@"b.focus()"); });
		then(1, ^{ print(@"other field by script"); });

		startOver();
		typeWord();
		then(0, ^{ pressKey(48); });
		then(1, ^{ print(@"Tab"); });

		startOver();
		typeWord();
		then(0, ^{ clickSecondField(); });
		then(1, ^{ print(@"click into the other field"); });

		startOver();
		typeWord();
		then(0, ^{ selectSource(ABC); });
		then(1, ^{ print(@"after a switch to ABC"); });

		then(0.6, ^{
			selectSource(before);
			exit(0);
		});
		[NSApp run];
	}
}

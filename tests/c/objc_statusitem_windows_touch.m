#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <string.h>

/* spec: README.md "Objective-C methods" -- -[NSStatusItem button] (10.10), -[NSApplication
   enumerateWindowsWithOptions:usingBlock:] (10.12) and -[NSTouch type] (10.12.2), declared here as the
   appkit-statusitem-v1, appkit-application-v3 and appkit-touch-v1 recipes declare them */
@interface NSStatusItem (RecaulkStatusWindowsTouchTest)
- (id)button;
@end
@interface NSApplication (RecaulkStatusWindowsTouchTest)
- (void)enumerateWindowsWithOptions:(NSInteger)options usingBlock:(void (^)(NSWindow *window, BOOL *stop))block;
@end
@interface NSTouch (RecaulkStatusWindowsTouchTest)
- (NSInteger)type;
@end

static int failures;
#define CHECK(cond, ...) do { if (!(cond)) { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } } while (0)

static int count(void) {
	return (class_getInstanceMethod([NSStatusItem class], @selector(button)) != NULL) +
	       (class_getInstanceMethod([NSApplication class], @selector(enumerateWindowsWithOptions:usingBlock:)) != NULL) +
	       (class_getInstanceMethod([NSTouch class], @selector(type)) != NULL);
}

static void status_item(void) {
	/* platform: a status bar item needs the window server, which a test run from a shell outside the login
	   session cannot reach (CGSWindow error 1000), so the item is a bare instance: the button is the item itself,
	   and what the item then answers is 10.9's own NSStatusItem */
	NSStatusItem *item = class_createInstance([NSStatusItem class], 0);
	id button = [item button];
	CHECK(button == item, "item.button is not the item itself");
	CHECK([button respondsToSelector:@selector(setToolTip:)] && [button respondsToSelector:@selector(setImage:)] &&
	      [button respondsToSelector:@selector(setTitle:)], "the button does not answer the item's setters");
}

/* platform: the window server, which a test run from a shell outside the login session cannot reach, decides which
   windows are onscreen and in what order; these stand in for it. The window server's front-to-back list holds this
   app's panels too, where -orderedWindows leaves them out, so the walk must come from it. */
static NSWindow *stub_windows[2];
static int ordered_windows_calls;
static NSArray *stub_window_numbers(id self, SEL _cmd, NSUInteger options) {
	(void)self;
	(void)_cmd;
	return options == 0 ? @[ @101, @102 ] : @[];
}
static NSWindow *stub_window_with_number(id self, SEL _cmd, NSInteger n) {
	(void)self;
	(void)_cmd;
	return n == 101 ? stub_windows[0] : n == 102 ? stub_windows[1] : nil;
}
static NSArray *stub_ordered_windows(id self, SEL _cmd) {
	(void)self;
	(void)_cmd;
	ordered_windows_calls++;
	return @[ stub_windows[1] ]; /* as AppKit's: no panel */
}

static void windows(void) {
	NSApplication *app = [NSApplication sharedApplication];
	NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 50, 50) styleMask:NSBorderlessWindowMask
	                                              backing:NSBackingStoreBuffered defer:YES];
	NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 50, 50) styleMask:NSBorderlessWindowMask
	                                            backing:NSBackingStoreBuffered defer:YES];
	[panel setReleasedWhenClosed:NO];
	[w setReleasedWhenClosed:NO];
	NSMutableArray *seen = [NSMutableArray array];
	[app enumerateWindowsWithOptions:0 usingBlock:^(NSWindow *x, BOOL *stop) { (void)stop; [seen addObject:x]; }];
	CHECK([seen isEqualToArray:[app windows]], "no option walked %lu windows, not -windows' %lu",
	      (unsigned long)[seen count], (unsigned long)[[app windows] count]);
	__block int calls = 0;
	[app enumerateWindowsWithOptions:0 usingBlock:^(NSWindow *x, BOOL *stop) { (void)x; calls++; *stop = YES; }];
	CHECK(calls == 1, "*stop = YES did not stop the walk (%d calls)", calls);
	[app enumerateWindowsWithOptions:0 usingBlock:nil];

	/* front to back: the panel on top, then the window */
	stub_windows[0] = panel;
	stub_windows[1] = w;
	method_setImplementation(class_getClassMethod([NSWindow class], @selector(windowNumbersWithOptions:)),
	                         (IMP)stub_window_numbers);
	method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(windowWithWindowNumber:)),
	                         (IMP)stub_window_with_number);
	method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(orderedWindows)),
	                         (IMP)stub_ordered_windows);
	[seen removeAllObjects];
	[app enumerateWindowsWithOptions:1 usingBlock:^(NSWindow *x, BOOL *stop) { (void)stop; [seen addObject:x]; }];
	CHECK([seen isEqualToArray:(@[ panel, w ])], "NSWindowListOrderedFrontToBack walked %lu windows, not the panel and "
	      "the window, front to back", (unsigned long)[seen count]);
	CHECK(ordered_windows_calls == 0, "the walk asked -orderedWindows, which leaves panels out");
	calls = 0;
	[app enumerateWindowsWithOptions:1 usingBlock:^(NSWindow *x, BOOL *stop) { (void)x; calls++; *stop = YES; }];
	CHECK(calls == 1, "*stop = YES did not stop the front-to-back walk (%d calls)", calls);
	[panel release];
	[w release];
}

static void touch(void) {
	NSTouch *t = class_createInstance([NSTouch class], 0);
	CHECK([t type] == 1, "a 10.9 touch's type is %ld, not NSTouchTypeIndirect", (long)[t type]);
	[t release];
}

int main(int argc, char **argv) {
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	const char *how = argc > 1 ? argv[1] : "";
	if (strcmp(how, "unrooted") == 0) {
		/* platform: 10.9's AppKit has none of the three */
		CHECK(count() == 0, "an unrooted program has %d of the three", count());
	} else {
		CHECK(count() == 3, "a rooted program has %d of the three", count());
		struct { Class cls; SEL sel; const char *types; } m[] = {
			{ [NSStatusItem class], @selector(button), "@16@0:8" },
			{ [NSApplication class], @selector(enumerateWindowsWithOptions:usingBlock:), "v32@0:8q16@?24" },
			{ [NSTouch class], @selector(type), "q16@0:8" },
		};
		for (size_t i = 0; i < 3; i++) {
			Method mm = class_getInstanceMethod(m[i].cls, m[i].sel);
			const char *types = mm ? method_getTypeEncoding(mm) : NULL;
			CHECK(types && strcmp(types, m[i].types) == 0, "%s's encoding is %s", sel_getName(m[i].sel),
			      types ? types : "(none)");
		}
		if (count() == 3) {
			void (*parts[])(void) = { status_item, windows, touch };
			const char *names[] = { "status_item", "windows", "touch" };
			for (size_t i = 0; i < 3; i++) {
				@try { parts[i](); }
				@catch (NSException *e) { CHECK(0, "%s raised %s: %s", names[i], [[e name] UTF8String], [[e reason] UTF8String]); }
			}
		}
	}
	[pool drain];
	if (failures) return 1;
	printf("objc_statusitem_windows_touch %s: ok\n", how);
	return 0;
}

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

static void windows(void) {
	NSApplication *app = [NSApplication sharedApplication];
	NSWindow *a = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 50, 50) styleMask:NSBorderlessWindowMask
	                                            backing:NSBackingStoreBuffered defer:YES];
	NSWindow *b = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 50, 50) styleMask:NSBorderlessWindowMask
	                                            backing:NSBackingStoreBuffered defer:YES];
	[a setReleasedWhenClosed:NO];
	[b setReleasedWhenClosed:NO];
	NSMutableArray *seen = [NSMutableArray array];
	[app enumerateWindowsWithOptions:0 usingBlock:^(NSWindow *w, BOOL *stop) { (void)stop; [seen addObject:w]; }];
	CHECK([seen isEqualToArray:[app windows]], "no option walked %lu windows, not -windows' %lu",
	      (unsigned long)[seen count], (unsigned long)[[app windows] count]);
	[seen removeAllObjects];
	[app enumerateWindowsWithOptions:1 usingBlock:^(NSWindow *w, BOOL *stop) { (void)stop; [seen addObject:w]; }];
	CHECK([seen isEqualToArray:[app orderedWindows]], "NSWindowListOrderedFrontToBack walked other than -orderedWindows");
	__block int calls = 0;
	[app enumerateWindowsWithOptions:0 usingBlock:^(NSWindow *w, BOOL *stop) { (void)w; calls++; *stop = YES; }];
	CHECK(calls == 1, "*stop = YES did not stop the walk (%d calls)", calls);
	[app enumerateWindowsWithOptions:0 usingBlock:nil];
	[a release];
	[b release];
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

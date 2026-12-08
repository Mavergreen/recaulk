#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <string.h>

/* spec: README.md "Objective-C methods" -- NSView's willOpenMenu:withEvent: and didCloseMenu:withEvent: (10.11),
   declared here as the swift-appkit view declares them */
@interface NSView (RecaulkMenuEventsTest)
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event;
- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event;
@end

#ifdef RECAULK_OWN_WILL_OPEN_MENU
/* A program's own -willOpenMenu:withEvent:: the group finds a member already there, so it adds none of its members. */
static int ownCalls;
@implementation NSView (RecaulkOwnWillOpenMenu)
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event { (void)menu; (void)event; ownCalls++; }
@end
#endif

/* An override that calls super, as Apple's documentation (the default implementation does nothing) leads one to */
static int overrideCalls;
@interface RecaulkMenuView : NSView
@end
@implementation RecaulkMenuView
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event { overrideCalls++; [super willOpenMenu:menu withEvent:event]; }
- (void)didCloseMenu:(NSMenu *)menu withEvent:(NSEvent *)event { overrideCalls++; [super didCloseMenu:menu withEvent:event]; }
@end

static int failures;
#define CHECK(cond, ...) do { if (!(cond)) { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } } while (0)

static int count(void) {
	return (class_getInstanceMethod([NSView class], @selector(willOpenMenu:withEvent:)) != NULL) +
	       (class_getInstanceMethod([NSView class], @selector(didCloseMenu:withEvent:)) != NULL);
}

int main(int argc, char **argv) {
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	const char *how = argc > 1 ? argv[1] : "";
	NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
	if (strcmp(how, "unrooted") == 0) {
		/* platform: 10.9's NSView has neither (10.11) */
		CHECK(count() == 0, "an unrooted program's NSView has %d of the two", count());
	} else if (strcmp(how, "own") == 0) {
#ifdef RECAULK_OWN_WILL_OPEN_MENU
		CHECK(count() == 1, "the group added a member although the program has its own willOpenMenu:withEvent:");
		[[[[NSView alloc] initWithFrame:NSZeroRect] autorelease] willOpenMenu:menu withEvent:nil];
		CHECK(ownCalls == 1, "the program's own willOpenMenu:withEvent: was replaced");
#endif
	} else {
		CHECK(count() == 2, "a rooted program's NSView has %d of the two", count());
		NSView *plain = [[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
		[plain willOpenMenu:menu withEvent:nil];
		[plain didCloseMenu:menu withEvent:nil];
		RecaulkMenuView *view = [[[RecaulkMenuView alloc] initWithFrame:NSZeroRect] autorelease];
		[view willOpenMenu:menu withEvent:nil];
		[view didCloseMenu:menu withEvent:nil];
		CHECK(overrideCalls == 2, "the overrides calling super ran %d times", overrideCalls);
		SEL sels[] = { @selector(willOpenMenu:withEvent:), @selector(didCloseMenu:withEvent:) };
		for (size_t i = 0; i < 2; i++) {
			const char *types = method_getTypeEncoding(class_getInstanceMethod([NSView class], sels[i]));
			CHECK(types && strcmp(types, "v32@0:8@16@24") == 0, "%s's encoding is %s", sel_getName(sels[i]),
			      types ? types : "(none)");
		}
	}
	[pool drain];
	if (failures) return 1;
	printf("objc_view_menu_events %s: ok\n", how);
	return 0;
}

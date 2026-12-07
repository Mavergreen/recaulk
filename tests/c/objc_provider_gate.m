/* spec: README.md "Objective-C methods" -- tests/objc-provider-gate.sh compiles this once per -DCASE_<name>; a
   declaration Recaulk provides is unavailable until its group is opted in, and an opted-in header references the
   group's root, so a missing archive fails at link time. */
#if defined(CASE_two_headers)
/* platform: only the headers the case names (NSColor.h, NSControl.h, NSWindow.h) and Foundation, so a second
   prelude's redefinition cannot hide behind AppKit.h's own imports; NSControl.h and NSWindow.h pull in the rest of
   what they need */
#import <Foundation/Foundation.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSControl.h>
#import <AppKit/NSWindow.h>
#else
#import <AppKit/AppKit.h>
#endif
#include <stdio.h>

#if defined(CASE_include_only)
int main(void) { return 0; }
#elif defined(CASE_two_headers)
/* platform: NSControl.h and NSWindow.h carry the same "main" prelude; both land in one unit, so it must repeat cleanly */
int main(void) {
	NSControl *c = [[NSControl alloc] init];
	NSWindow *w = [[NSWindow alloc] init];
	printf("%d %d %p\n", (int)[c usesSingleLineMode], (int)[w titlebarAppearsTransparent], (void *)[NSColor labelColor]);
	return 0;
}
#elif defined(CASE_timer)
int main(void) {
	NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *timer) { (void)timer; }];
	return t != nil;
}
#elif defined(CASE_unguarded)
int main(void) { return [NSColor secondaryLabelColor] != nil; }
#elif defined(CASE_runtime)
int main(void) {
	NSColor *label = [NSColor labelColor];
	NSColor *text = [NSColor controlTextColor];
	printf("labelColor %s controlTextColor\n", [label isEqual:text] ? "equals" : "differs from");
	return ![label isEqual:text];
}
#else
/* platform: the color group: no_macro_call (no macro), macro_no_archive, macro_archive, per_group, modules, lto, objcxx, swift_macro */
int main(void) {
	NSColor *c = [NSColor labelColor];
	NSColor *l = [NSColor linkColor];
	return c == nil || l == nil;
}
#endif

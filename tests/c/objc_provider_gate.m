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
#elif defined(CASE_viewcontroller)
/* platform: the pattern that reaches the group on 10.9, whose AppKit never sends viewDidLoad: a view controller
   calling it itself after loading its view */
@interface RecaulkGateViewController : NSViewController
@end
@implementation RecaulkGateViewController
- (void)loadView { [super loadView]; [self viewDidLoad]; }
@end
int main(void) { return [RecaulkGateViewController class] == Nil; }
#elif defined(CASE_view_menu)
/* platform: a direct send of willOpenMenu:withEvent:, which 10.9's AppKit never makes: the view_menu group's member */
int main(void) {
	NSView *v = [[NSView alloc] initWithFrame:NSZeroRect];
	[v willOpenMenu:[[NSMenu alloc] initWithTitle:@""] withEvent:nil];
	return 0;
}
#elif defined(CASE_override_only)
/* platform: overrides compile with no opt-in, super sends included: clang does not diagnose an unavailable method's
   super send from an override of that same method. 10.9's AppKit never sends these, so such an override, and its
   super send, runs on 10.9 only when the app sends the method itself, and that send is gated. */
@interface RecaulkGateQuietViewController : NSViewController
@end
@implementation RecaulkGateQuietViewController
- (void)viewDidLayout { [super viewDidLayout]; }
@end
@interface RecaulkGateQuietView : NSView
@end
@implementation RecaulkGateQuietView
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event { [super willOpenMenu:menu withEvent:event]; }
@end
int main(void) { return [RecaulkGateQuietViewController class] == Nil || [RecaulkGateQuietView class] == Nil; }
#elif defined(CASE_line_break)
/* platform: -[NSControl lineBreakMode] (10.10), the main group's member */
int main(void) {
	NSControl *c = [[NSControl alloc] init];
	[c setLineBreakMode:NSLineBreakByClipping];
	return (int)[c lineBreakMode];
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

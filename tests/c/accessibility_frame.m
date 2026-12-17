#import <AppKit/AppKit.h>
#import <AppKit/NSAccessibility.h>
#include <assert.h>
#include <stdio.h>

@interface FlippedView : NSView @end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
@end

/* Intel macOS 15.8.3, Mavergreen/recaulk run 50173950717.
 * clang -fobjc-arc frame.m -framework Cocoa -framework ApplicationServices -o frame
 * ./frame printed the expected rectangles below for a window at (47, 53). */
int main(void) {
    @autoreleasepool {
        NSRect f = NSMakeRect(3, 7, 23, 11);
        assert(NSEqualRects(NSAccessibilityFrameInView(nil, f), f));
        CFDictionaryRef session = CGSessionCopyCurrentDictionary();
        if (!session) { puts("SKIP: no window server session"); return 77; }
        CFRelease(session);
        [NSApplication sharedApplication];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(47, 53, 330, 240)
            styleMask:0 backing:NSBackingStoreBuffered defer:NO];
        NSView *outer = [[NSView alloc] initWithFrame:NSMakeRect(13, 27, 180, 100)];
        NSView *v = [[FlippedView alloc] initWithFrame:NSMakeRect(9, 19, 73, 59)];
        [outer addSubview:v];
        [v setBoundsOrigin:NSMakePoint(2, 5)];
        assert(NSEqualRects(NSAccessibilityFrameInView(v, f), NSMakeRect(23, 92, 23, 11)));
        [[w contentView] addSubview:outer];
        assert(NSEqualRects(NSAccessibilityFrameInView(outer, f), NSMakeRect(63, 87, 23, 11)));
        assert(NSEqualRects(NSAccessibilityFrameInView(v, f), NSMakeRect(70, 145, 23, 11)));
        [w setFrameOrigin:NSMakePoint(79, 98)];
        assert(NSEqualRects(NSAccessibilityFrameInView(v, f), NSMakeRect(102, 190, 23, 11)));
        [v setBoundsSize:NSMakeSize(146, 118)];
        assert(NSEqualRects(NSAccessibilityFrameInView(v, f), NSMakeRect(100.5, 199, 11.5, 5.5)));
    }
    return 0;
}

#import <AppKit/AppKit.h>

/* spec: tests/c/accessibility_frame.m */
NSRect NSAccessibilityFrameInView(NSView *view, NSRect frame) {
    if (!view) return frame;
    NSRect base = [view convertRect:frame toView:nil];
    NSWindow *window = [view window];
    return window ? [window convertRectToScreen:base] : base;
}

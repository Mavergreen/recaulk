#import <AppKit/AppKit.h>
NSRect probe(NSWindow *w) {
    if ([w respondsToSelector:@selector(contentLayoutRect)])
        return w.contentLayoutRect;
    return [w contentRectForFrameRect:w.frame];
}

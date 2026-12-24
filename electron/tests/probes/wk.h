// spec: probe.m -- the WebKit selectors wkprobe sends, declared for the 10.9 SDK, which has no WKWebView;
//       WebKit's classes are looked up at run time. Declare only what a mode sends, each with a comment naming
//       the WebKit header it comes from. selftest sends none.
#import <Cocoa/Cocoa.h>

@interface NSObject (WKProbe)
@end

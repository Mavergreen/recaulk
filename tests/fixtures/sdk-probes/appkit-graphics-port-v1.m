#define RECAULK_OBJC_PROVIDER_graphics_port 1
#import <AppKit/AppKit.h>
CGContextRef probe(NSGraphicsContext *context) { return context.CGContext; }

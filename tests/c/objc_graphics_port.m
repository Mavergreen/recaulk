#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <assert.h>
#include <string.h>

@interface NSGraphicsContext (PortTest)
- (CGContextRef)CGContext;
@end

#ifdef OWN_PORT
@implementation NSGraphicsContext (PortTest)
- (CGContextRef)CGContext { return NULL; }
@end
#endif

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        Class cls = [NSGraphicsContext class];
        Method m = class_getInstanceMethod(cls, @selector(CGContext));
        int constructor = class_getClassMethod(cls, sel_registerName("graphicsContextWithCGContext:flipped:")) != NULL;
        if (!strcmp(argv[1], "constructor")) {
            assert(constructor && !m);
            return 0;
        }
        assert(!constructor && m);
        assert(!strcmp(method_getTypeEncoding(m), "^{CGContext=}16@0:8"));
        NSBitmapImageRep *bmp = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:7 pixelsHigh:9 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:bmp];
        assert([ctx graphicsPort]);
#ifdef OWN_PORT
        assert([ctx CGContext] == NULL);
#else
        assert([ctx CGContext] == [ctx graphicsPort]);
#endif
        [bmp release];
    }
    return 0;
}

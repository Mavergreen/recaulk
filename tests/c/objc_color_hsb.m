#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <assert.h>
#include <math.h>
#include <string.h>

@interface NSColor (HSBTest)
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)space hue:(CGFloat)h saturation:(CGFloat)s
                      brightness:(CGFloat)v alpha:(CGFloat)a;
@end

#ifdef OWN_HSB
@implementation NSColor (HSBTest)
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)space hue:(CGFloat)h saturation:(CGFloat)s
                      brightness:(CGFloat)v alpha:(CGFloat)a {
    return nil;
}
@end
#endif

// xcrun clang -fobjc-arc colors.m -framework Cocoa -o colors && ./colors
// on Intel macOS 15.8.3 (Mavergreen/recaulk run 50286404502).
static void check_color(NSColorSpace *space, CGFloat h, CGFloat s, CGFloat v, CGFloat a,
                  CGFloat red, CGFloat green, CGFloat blue) {
    NSColor *c = [NSColor colorWithColorSpace:space hue:h saturation:s brightness:v alpha:a];
    assert(c && [c colorSpace] == space);
    assert(fabs([c redComponent] - red) < 1e-8);
    assert(fabs([c greenComponent] - green) < 1e-8);
    assert(fabs([c blueComponent] - blue) < 1e-8);
    assert(fabs([c alphaComponent] - a) < 1e-8);
}

static void reject(NSColorSpace *space) {
    @try {
        (void)[NSColor colorWithColorSpace:space hue:0 saturation:1 brightness:1 alpha:1];
        assert(0);
    } @catch (NSException *ex) {
        assert([[ex name] isEqualToString:NSInvalidArgumentException]);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        SEL sel = @selector(colorWithColorSpace:hue:saturation:brightness:alpha:);
        Method m = class_getClassMethod([NSColor class], sel);
        if (!strcmp(argv[1], "absent")) {
            assert(!m);
            return 0;
        }
        assert(m && !strcmp(method_getTypeEncoding(m), "@56@0:8@16d24d32d40d48"));
        if (!strcmp(argv[1], "existing")) {
            assert(![NSColor colorWithColorSpace:[NSColorSpace sRGBColorSpace] hue:0 saturation:1 brightness:1 alpha:1]);
            return 0;
        }
        for (NSColorSpace *space in @[[NSColorSpace sRGBColorSpace], [NSColorSpace genericRGBColorSpace],
                                      [NSColorSpace deviceRGBColorSpace]]) {
            // The same command with boundary.m in run 50287362226.
            check_color(space, -1.0 / 6, .8, .9, .7, 0, 0, 0);
            check_color(space, -.16, .8, .9, .7, .9, -.5112, .18);
            check_color(space, 2.0 / 6, .8, .9, .7, .18, .9, .18);
            check_color(space, 4.0 / 6, .8, .9, .7, .18, .18, .9);
            check_color(space, .5, .8, .9, .7, .18, .9, .9);
            check_color(space, 5.0 / 6, .8, .9, .7, .9, .18, .9);
            check_color(space, 1.000001, 0, .9, .7, 0, 0, 0);
            check_color(space, .1, .8, .9, .7, .9, .612, .18);
            check_color(space, 1, 1, 1, 1, 1, 0, 0);
            check_color(space, .25, .5, .5, .25, .375, .5, .25);
            check_color(space, .8, 0, .5, 1, .5, .5, .5);
            check_color(space, -.1, .5, .6, 1, .6, .12, .3);
            check_color(space, 1.1, 1, 1, .3, 0, 0, 0);
            check_color(space, .6, 2, 1, 1, -1, -.2, 1);
            check_color(space, .6, 1, 2, 1, 0, .8, 2);
            check_color(space, .6, 1, 1, 2, 0, .4, 1);
            check_color(space, .3, -.2, .9, .5, 1.044, .9, 1.08);
            check_color(space, .3, .4, -.5, -.5, -.34, -.5, -.3);
        }
        reject([NSColorSpace genericGrayColorSpace]);
        reject([NSColorSpace genericCMYKColorSpace]);
        reject(nil);
    }
    return 0;
}

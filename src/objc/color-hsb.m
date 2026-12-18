/* spec: README.md "Objective-C methods" -- NSColor HSB factory (10.12). */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

NSColor *__recaulk_objc_color_hsb(Class self, SEL _cmd, NSColorSpace *space, CGFloat hue,
                                  CGFloat saturation, CGFloat value, CGFloat alpha) {
    (void)self;
    (void)_cmd;
    if (!space || [space colorSpaceModel] != NSRGBColorSpaceModel)
        [NSException raise:NSInvalidArgumentException format:@"HSB requires an RGB color space"];

    // xcrun clang -fobjc-arc boundary.m -framework Cocoa -o boundary && ./boundary
    // on Intel 15.8.3 (run 50287362226) gave red at hue 1, black above it and
    // at -1/6, and a negative green component at -0.16. Bound the cast first.
    CGFloat rgb[4] = {0, 0, 0, alpha};
    CGFloat position = hue == 1 ? 0 : hue * 6;
    if (position > -1 && position < 6) {
        int sector = (int)position;
        CGFloat fraction = position - sector;
        CGFloat low = value * (1 - saturation);
        CGFloat rising = value * (1 - saturation * (1 - fraction));
        CGFloat falling = value * (1 - saturation * fraction);
        switch (sector) {
        case 0: rgb[0] = value;   rgb[1] = rising;  rgb[2] = low;     break;
        case 1: rgb[0] = falling; rgb[1] = value;   rgb[2] = low;     break;
        case 2: rgb[0] = low;     rgb[1] = value;   rgb[2] = rising;  break;
        case 3: rgb[0] = low;     rgb[1] = falling; rgb[2] = value;   break;
        case 4: rgb[0] = rising;  rgb[1] = low;     rgb[2] = value;   break;
        case 5: rgb[0] = value;   rgb[1] = low;     rgb[2] = falling; break;
        }
    }
    return [NSColor colorWithColorSpace:space components:rgb count:4];
}

__attribute__((noinline)) void __recaulk_objc_activate_color_hsb(void) {
    Class cls = objc_getClass(RECAULK_COLOR_HSB_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_COLOR_HSB_SELECTOR);
    if (class_getClassMethod(cls, s0)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, s0, (IMP)__recaulk_objc_color_hsb, RECAULK_COLOR_HSB_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_color_hsb();
    __recaulk_objc_pin_if_added();
}

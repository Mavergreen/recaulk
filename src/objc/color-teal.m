/* +[NSColor systemTealColor] (10.12, MacOSX11.3.sdk NSColor.h), as one schema-2 group behind its own root,
 * ___recaulk_objc_activate_color_teal: its documented sRGB value. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 89 173 196 */
NSColor *__recaulk_objc_color_system_teal_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:89 / 255.0 green:173 / 255.0 blue:196 / 255.0 alpha:1.0];
}

__attribute__((noinline)) void __recaulk_objc_activate_color_teal(void) {
    Class cls = objc_getClass(RECAULK_COLOR_SYSTEM_TEAL_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_COLOR_SYSTEM_TEAL_SELECTOR);
    if (class_getClassMethod(cls, s0)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, s0, (IMP)__recaulk_objc_color_system_teal_color, RECAULK_COLOR_SYSTEM_TEAL_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_color_teal();
    __recaulk_objc_pin_if_added();
}
